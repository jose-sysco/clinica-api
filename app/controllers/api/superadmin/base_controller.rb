module Api
  module Superadmin
    # Base de la API del backoffice (equipo Agendia).
    #
    # Controles:
    # - Sesión propia (cookies agendia_sa_*, ver AuthCookies) separada de la
    #   del portal de clínicas, con vida corta (15 min / 12 h máx).
    # - Sólo superadmins activos de una organización de plataforma.
    # - MFA obligatorio: sin segundo factor sólo se permite configurarlo.
    # - Acciones sensibles exigen MFA reciente (require_recent_mfa!).
    # - Roles internos (owner / support / sales / finance).
    # - Lista opcional de IPs permitidas (SUPERADMIN_ALLOWED_IPS).
    # - Toda escritura queda en AuditLog.
    class BaseController < ActionController::API
      include Pagy::Backend
      include AuthCookies
      include OriginVerification

      ACCESS_TTL      = 15.minutes
      SESSION_MAX_TTL = 12.hours
      STEP_UP_WINDOW  = 5.minutes

      before_action :verify_allowed_ip!
      before_action :authenticate_superadmin!
      after_action  :audit_write_action

      rescue_from StandardError, with: :internal_server_error

      # Controladores que deben funcionar antes de configurar MFA.
      class_attribute :allow_without_mfa, default: false
      # Las clases hijas pueden desactivar la auditoría genérica cuando ya
      # registran un evento más específico.
      class_attribute :skip_generic_audit, default: false

      private

      def authenticate_superadmin!
        payload = AccessToken.decode(access_token_from_request(:superadmin))

        if payload.nil?
          render json: { error: "Sesión inválida o expirada", code: "unauthenticated" }, status: :unauthorized
          return
        end

        unless payload["scope"] == "superadmin"
          render json: { error: "Acceso denegado. Se requiere sesión del backoffice." }, status: :forbidden
          return
        end

        verify_trusted_origin!
        return if performed?

        @current_user = ActsAsTenant.without_tenant { User.includes(:organization).find_by(id: payload["sub"]) }

        unless @current_user&.superadmin? && @current_user.active? && @current_user.organization&.platform?
          render json: { error: "Acceso denegado. Se requiere rol superadmin." }, status: :forbidden
          return
        end

        if AccessToken.revoked_for?(payload, @current_user)
          render json: { error: "Tu sesión fue cerrada. Inicia sesión de nuevo.", code: "unauthenticated" }, status: :unauthorized
          return
        end

        @session_payload = payload

        if !payload["mfa"] && !allow_without_mfa
          render json: { error: "Debes configurar la verificación en dos pasos para continuar.",
                         code: "mfa_setup_required" }, status: :forbidden
        end
      end

      def current_user
        @current_user
      end

      def session_payload
        @session_payload
      end

      # Para acciones sensibles: exige haber confirmado el código MFA en los
      # últimos 5 minutos (POST /api/superadmin/auth/step_up).
      def require_recent_mfa!
        mfa_at = session_payload&.dig("mfa_at").to_i
        return if mfa_at.positive? && Time.at(mfa_at) > STEP_UP_WINDOW.ago

        render json: { error: "Confirma tu código de verificación para continuar.",
                       code: "step_up_required" }, status: :forbidden
      end

      # require_backoffice_role!(:owner, :support)
      def require_backoffice_role!(*roles)
        return if roles.map(&:to_s).include?(current_user.effective_backoffice_role)

        render json: { error: "Tu rol no tiene acceso a esta sección." }, status: :forbidden
      end

      def require_reason!
        reason = params[:reason].to_s.strip
        if reason.length < 10
          render json: { error: "Indica el motivo (mínimo 10 caracteres).", code: "reason_required" },
                 status: :unprocessable_entity
          return
        end
        @reason = reason
      end

      def verify_allowed_ip!
        allowed = ENV["SUPERADMIN_ALLOWED_IPS"].to_s.split(",").map(&:strip).reject(&:empty?)
        return if allowed.empty?

        ip = request.headers["CF-Connecting-IP"] || request.remote_ip
        return if allowed.any? { |range| IPAddr.new(range).include?(ip) rescue range == ip }

        Rails.logger.warn("[Backoffice] IP no permitida: #{ip}")
        render json: { error: "Acceso no permitido desde esta red." }, status: :forbidden
      end

      def audit_write_action
        return if skip_generic_audit || @skip_generic_audit
        return if OriginVerification::SAFE_METHODS.include?(request.request_method)
        return unless current_user
        return unless response.successful?

        AuditLog.record!(
          action:       "backoffice.#{controller_name}.#{action_name}",
          actor:        current_user,
          request:      request,
          organization: audit_organization,
          reason:       @reason,
          metadata:     { method: request.request_method, path: request.path, params: audit_params,
                          summary: @audit_summary.presence }.compact
        )
      end

      # Resumen legible de qué cambió, para la bitácora ("Plan Profesional:
      # +Inventario"). Lo fijan las acciones antes de responder.
      def audit_summary!(text)
        @audit_summary = text.to_s.squish.first(500)
      end

      MONTHS_ES = %w[ene feb mar abr may jun jul ago sep oct nov dic].freeze

      def audit_month(date)
        date = Date.parse(date.to_s) unless date.is_a?(Date)
        "#{MONTHS_ES[date.month - 1]} #{date.year}"
      rescue Date::Error, TypeError
        date.to_s
      end

      def audit_money(amount, currency = "GTQ")
        symbol = currency.to_s.upcase == "USD" ? "$" : "Q"
        "#{symbol}#{ActiveSupport::NumberHelper.number_to_delimited(amount.to_f.round(2).to_s.sub(/\.0\z/, ''))}"
      end

      # Organización afectada (las clases hijas pueden fijar @organization o
      # @audit_organization_id antes de responder).
      def audit_organization
        return @organization if @organization.is_a?(Organization)

        id = @audit_organization_id || params[:organization_id] || params[:customer_id]
        id && ActsAsTenant.without_tenant { Organization.find_by(id: id) }
      end

      def audit_params
        request.filtered_parameters.except("controller", "action", "format").to_h
      end

      def internal_server_error(error)
        Rails.logger.error error.message
        Rails.logger.error error.backtrace.join("\n")
        render json: { error: "Error interno del servidor" }, status: :internal_server_error
      end
    end
  end
end
