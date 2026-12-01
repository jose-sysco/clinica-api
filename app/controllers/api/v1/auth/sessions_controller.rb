module Api
  module V1
    module Auth
      # Sesiones del portal de clínicas. Los tokens viajan en cookies httpOnly
      # (ver AuthCookies). Mientras dure la transición, los clientes que NO
      # envían "X-Auth-Mode: cookie" siguen recibiendo los tokens en el JSON.
      #
      # Los superadmins inician sesión en el backoffice (Api::Superadmin::AuthController),
      # que exige MFA; aquí se rechazan.
      class SessionsController < ApplicationController
        skip_before_action :authenticate_user!
        skip_before_action :set_tenant
        skip_after_action  :audit_impersonated_write

        # POST /api/v1/auth/sign_in
        def create
          reject_untrusted_browser_origin!
          return if performed?

          organization = Organization.find_by(slug: request.headers["X-Organization-Slug"])
          email        = params.dig(:user, :email).to_s.strip.downcase

          if organization.nil?
            render json: { error: "Organización no encontrada" }, status: :not_found
            return
          end

          user = User.where(organization: organization).find_by(email: email)

          unless user&.valid_password?(params.dig(:user, :password))
            LoginEvent.record!(request: request, success: false, email: email, user: user,
                               organization: organization, failure_reason: "invalid_credentials")
            render json: { error: "Email o contraseña incorrectos" }, status: :unauthorized
            return
          end

          # Mientras el backoffice nuevo no esté publicado, el superadmin sigue
          # entrando por aquí, pero sólo desde la organización de plataforma.
          if user.superadmin? && !organization.platform?
            render json: { error: "Email o contraseña incorrectos" }, status: :unauthorized
            return
          end

          unless user.active?
            LoginEvent.record!(request: request, success: false, email: email, user: user,
                               organization: organization, failure_reason: "inactive_user")
            render json: { error: "Tu usuario está desactivado. Contacta al administrador de tu clínica.",
                           code: "user_inactive" }, status: :forbidden
            return
          end

          unless user.email_verified?
            render json: {
              error: "Debes verificar tu correo antes de iniciar sesión. Revisa tu bandeja de entrada.",
              code:  "email_not_verified"
            }, status: :forbidden
            return
          end

          if organization.suspended?
            render json: {
              error: "Tu licencia está suspendida. Contacta al administrador para reactivar tu suscripción.",
              code:  "license_suspended"
            }, status: :payment_required
            return
          end

          ip = request.headers["CF-Connecting-IP"] || request.remote_ip
          user.update_columns(last_login_ip: ip, last_login_at: Time.current, last_seen_at: Time.current)
          LoginEvent.record!(request: request, success: true, email: email, user: user, organization: organization)

          render json: start_session(user).merge(
            message:      "Sesión iniciada correctamente",
            user:         user_json(user),
            organization: organization_license_json(organization)
          ), status: :ok
        end

        # POST /api/v1/auth/switch_org
        # Cambia a otra organización donde el mismo correo tiene usuario activo.
        def switch_org
          payload = AccessToken.decode(access_token_from_request(:tenant))

          if payload.nil? || payload["scope"] == "superadmin" || payload["imp"].present?
            render json: { error: "Token inválido" }, status: :unauthorized
            return
          end

          verify_trusted_origin!
          return if performed?

          current_org_user = ActsAsTenant.without_tenant { User.find_by(id: payload["sub"]) }
          unless current_org_user&.active?
            render json: { error: "Usuario no encontrado" }, status: :unauthorized
            return
          end

          target_slug = params[:target_slug].to_s.strip
          if target_slug.blank?
            render json: { error: "target_slug es requerido" }, status: :bad_request
            return
          end

          target_org = ActsAsTenant.without_tenant { Organization.find_by(slug: target_slug) }
          unless target_org
            render json: { error: "Organización no encontrada" }, status: :not_found
            return
          end

          target_user = ActsAsTenant.without_tenant do
            User.find_by(email: current_org_user.email, organization_id: target_org.id)
          end

          unless target_user&.active? && target_user.email_verified? && !target_user.superadmin?
            render json: { error: "No tienes acceso a esta organización" }, status: :forbidden
            return
          end

          if target_org.suspended?
            render json: { error: "Esa organización está suspendida", code: "license_suspended" },
                   status: :payment_required
            return
          end

          # La sesión anterior queda cerrada
          AccessToken.revoke(payload)
          raw_refresh, = refresh_token_from_request(:tenant)
          RefreshToken.find_valid(raw_refresh)&.revoke!

          render json: start_session(target_user).merge(
            user:         user_json(target_user),
            organization: organization_license_json(target_org)
          ), status: :ok
        end

        # POST /api/v1/auth/refresh
        def refresh
          raw, source = refresh_token_from_request(:tenant)
          record      = RefreshToken.lookup(raw)

          verify_origin_for_cookie_refresh!(source)
          return if performed?

          # Reutilización de un token ya rotado => probable robo: se cierran
          # todas las sesiones del usuario.
          if record&.revoked?
            RefreshToken.revoke_all_for(record.user)
            Rails.logger.warn("[Auth] Reuso de refresh token detectado user_id=#{record.user_id}")
            clear_auth_cookies(scope: :tenant)
            render json: { error: "Sesión inválida, inicia sesión de nuevo", code: "refresh_expired" },
                   status: :unauthorized
            return
          end

          user = record && !record.expired? ? record.user : nil
          if user.nil? || !user.active? || (user.superadmin? && !user.organization&.platform?)
            clear_auth_cookies(scope: :tenant) if source == :cookie
            render json: { error: "Refresh token inválido o expirado", code: "refresh_expired" },
                   status: :unauthorized
            return
          end

          record.revoke!
          access_token        = AccessToken.issue(user)
          new_raw_refresh, _r = RefreshToken.generate_for(user)
          set_auth_cookies(scope: :tenant, access_token: access_token, refresh_token: new_raw_refresh)

          body = { organization: organization_license_json(user.organization) }
          # Sólo los clientes antiguos (refresh token en el body) reciben tokens en JSON
          body.merge!(token: access_token, refresh_token: new_raw_refresh) if source == :body && !cookie_auth_mode?
          render json: body, status: :ok
        end

        # DELETE /api/v1/auth/sign_out
        def destroy
          token   = access_token_from_request(:tenant)
          payload = AccessToken.decode(token)

          verify_trusted_origin! if payload
          return if performed?

          AccessToken.revoke(payload)

          if payload&.dig("imp").present?
            impersonator = ActsAsTenant.without_tenant { User.find_by(id: payload["imp"]) }
            AuditLog.record!(action: "impersonate.end", actor: impersonator, request: request,
                             organization: Organization.find_by(id: payload["org"]),
                             metadata: { session_log_id: payload["imp_log"] })
          end

          raw_refresh, = refresh_token_from_request(:tenant)
          RefreshToken.find_valid(raw_refresh)&.revoke!

          clear_auth_cookies(scope: :tenant)
          render json: { message: "Sesión cerrada correctamente" }, status: :ok
        end

        private

        # Emite cookies (y tokens en JSON para clientes antiguos).
        def start_session(user)
          access_token     = AccessToken.issue(user)
          raw_refresh, _r  = RefreshToken.generate_for(user)
          set_auth_cookies(scope: :tenant, access_token: access_token, refresh_token: raw_refresh)

          cookie_auth_mode? ? {} : { token: access_token, refresh_token: raw_refresh }
        end

        def verify_origin_for_cookie_refresh!(source)
          return unless source == :cookie
          @auth_via_cookie = true
          verify_trusted_origin!
        end

        def user_json(user)
          {
            id:        user.id,
            email:     user.email,
            full_name: user.full_name,
            role:      user.role,
            status:    user.status
          }
        end

        def organization_license_json(org)
          {
            id:                   org.id,
            name:                 org.name,
            slug:                 org.slug,
            clinic_type:          org.clinic_type,
            status:               org.status,
            plan:                 org.plan,
            trial_ends_at:        org.trial_ends_at,
            trial_days_remaining: org.trial_days_remaining,
            trial_expired:        org.trial_expired?,
            on_trial:             org.trial?,
            features:             org.enabled_features,
            logo_url:             org.logo_file.attached? \
                                    ? rails_blob_url(org.logo_file, host: request.base_url) \
                                    : org.logo,
            primary_color:        org.primary_color
          }.merge(plan_config_for(org))
        end
      end
    end
  end
end
