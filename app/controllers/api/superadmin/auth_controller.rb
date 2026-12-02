module Api
  module Superadmin
    # Login del backoffice: correo + contraseña y luego código MFA (TOTP o
    # código de respaldo). Tokens sólo en cookies httpOnly.
    class AuthController < BaseController
      skip_before_action :authenticate_superadmin!, only: %i[sign_in verify_mfa refresh sign_out]
      self.allow_without_mfa  = true
      self.skip_generic_audit = true

      MFA_TOKEN_TTL = 5.minutes

      # POST /api/superadmin/auth/sign_in  { email, password }
      def sign_in
        reject_untrusted_browser_origin!
        return if performed?

        email = params[:email].to_s.strip.downcase
        user  = find_platform_superadmin(email)

        unless user&.valid_password?(params[:password].to_s) && user.active?
          LoginEvent.record!(request: request, success: false, email: email, user: user,
                             failure_reason: user ? "invalid_credentials" : "unknown_user")
          AuditLog.record!(action: "backoffice.login_failed", actor: user, request: request,
                           metadata: { email: email })
          render json: { error: "Correo o contraseña incorrectos" }, status: :unauthorized
          return
        end

        if user.otp_enabled?
          render json: { mfa_required: true, mfa_token: mfa_verifier.generate(user.id, expires_in: MFA_TOKEN_TTL) },
                 status: :ok
          return
        end

        # Sin MFA configurado: sesión limitada a configurarlo.
        complete_login(user, mfa: false)
        render json: { mfa_setup_required: true, user: user_json(user) }, status: :ok
      end

      # POST /api/superadmin/auth/mfa  { mfa_token, code }
      def verify_mfa
        reject_untrusted_browser_origin!
        return if performed?

        user_id = mfa_verifier.verified(params[:mfa_token].to_s)
        user    = user_id && find_platform_superadmin_by_id(user_id)

        unless user&.active? && user.otp_enabled?
          render json: { error: "La verificación expiró, inicia sesión de nuevo.", code: "mfa_expired" },
                 status: :unauthorized
          return
        end

        method = user.verify_second_factor(params[:code])
        unless method
          LoginEvent.record!(request: request, success: false, email: user.email, user: user,
                             failure_reason: "invalid_mfa")
          AuditLog.record!(action: "backoffice.mfa_failed", actor: user, request: request)
          render json: { error: "Código incorrecto" }, status: :unauthorized
          return
        end

        complete_login(user, mfa: true)
        AuditLog.record!(action: "backoffice.mfa_backup_code_used", actor: user, request: request,
                         metadata: { remaining: user.backup_codes_remaining }) if method == :backup_code

        render json: { user: user_json(user), backup_code_used: method == :backup_code,
                       backup_codes_remaining: user.backup_codes_remaining }, status: :ok
      end

      # POST /api/superadmin/auth/refresh  (refresh token en cookie)
      def refresh
        @auth_via_cookie = true
        verify_trusted_origin!
        return if performed?

        raw, = refresh_token_from_request(:superadmin)
        record = RefreshToken.lookup(raw)

        if record&.revoked?
          RefreshToken.revoke_all_for(record.user)
          AuditLog.record!(action: "backoffice.refresh_reuse_detected", actor: record.user, request: request)
          clear_auth_cookies(scope: :superadmin)
          render json: { error: "Sesión inválida", code: "unauthenticated" }, status: :unauthorized
          return
        end

        user = record && !record.expired? ? find_platform_superadmin_by_id(record.user_id) : nil
        unless user&.active?
          clear_auth_cookies(scope: :superadmin)
          render json: { error: "Sesión expirada", code: "unauthenticated" }, status: :unauthorized
          return
        end

        record.revoke!
        # La sesión no se extiende: el nuevo refresh conserva el vencimiento original (máx. 12 h).
        issue_session(user, mfa: user.otp_enabled?, refresh_expires_at: record.expires_at)
        render json: { user: user_json(user) }, status: :ok
      end

      # POST /api/superadmin/auth/step_up  { code }  — reconfirmar MFA (5 min)
      def step_up
        method = current_user.verify_second_factor(params[:code])
        unless method
          AuditLog.record!(action: "backoffice.step_up_failed", actor: current_user, request: request)
          render json: { error: "Código incorrecto" }, status: :unauthorized
          return
        end

        access = AccessToken.issue(current_user, ttl: ACCESS_TTL, scope: "superadmin", mfa: true,
                                                 mfa_at: Time.current.to_i)
        set_auth_cookies(scope: :superadmin, access_token: access, access_ttl: ACCESS_TTL)
        AccessToken.revoke(session_payload)
        render json: { ok: true, valid_until: STEP_UP_WINDOW.from_now }, status: :ok
      end

      # DELETE /api/superadmin/auth/sign_out
      def sign_out
        @auth_via_cookie = true
        verify_trusted_origin!
        return if performed?

        payload = AccessToken.decode(access_token_from_request(:superadmin))
        AccessToken.revoke(payload)
        raw, = refresh_token_from_request(:superadmin)
        RefreshToken.find_valid(raw)&.revoke!
        clear_auth_cookies(scope: :superadmin)

        render json: { message: "Sesión cerrada" }, status: :ok
      end

      # GET /api/superadmin/me
      def me
        render json: user_json(current_user).merge(
          mfa_session:   session_payload["mfa"] == true,
          step_up_until: session_payload["mfa_at"] ? Time.at(session_payload["mfa_at"].to_i) + STEP_UP_WINDOW : nil
        )
      end

      private

      def complete_login(user, mfa:)
        ip = request.headers["CF-Connecting-IP"] || request.remote_ip
        user.update_columns(last_login_ip: ip, last_login_at: Time.current)
        LoginEvent.record!(request: request, success: true, email: user.email, user: user)
        AuditLog.record!(action: "backoffice.login", actor: user, request: request, metadata: { mfa: mfa })
        issue_session(user, mfa: mfa, mfa_at: mfa ? Time.current.to_i : nil,
                            refresh_expires_at: SESSION_MAX_TTL.from_now)
      end

      def issue_session(user, mfa:, refresh_expires_at:, mfa_at: nil)
        access      = AccessToken.issue(user, ttl: ACCESS_TTL, scope: "superadmin", mfa: mfa, mfa_at: mfa_at)
        raw_refresh, = RefreshToken.generate_for(user, expires_at: refresh_expires_at)
        set_auth_cookies(scope: :superadmin, access_token: access, refresh_token: raw_refresh,
                         access_ttl: ACCESS_TTL, refresh_expires_at: refresh_expires_at)
      end

      def find_platform_superadmin(email)
        return nil if email.blank?
        ActsAsTenant.without_tenant do
          User.superadmin.joins(:organization)
              .where(organizations: { slug: Organization::PLATFORM_SLUGS })
              .find_by(email: email)
        end
      end

      def find_platform_superadmin_by_id(id)
        ActsAsTenant.without_tenant do
          User.superadmin.joins(:organization)
              .where(organizations: { slug: Organization::PLATFORM_SLUGS })
              .find_by(id: id)
        end
      end

      def mfa_verifier
        Rails.application.message_verifier("agendia/superadmin_mfa_login")
      end

      def user_json(user)
        {
          id:             user.id,
          email:          user.email,
          full_name:      user.full_name,
          backoffice_role: user.effective_backoffice_role,
          mfa_enabled:    user.otp_enabled?
        }
      end
    end
  end
end
