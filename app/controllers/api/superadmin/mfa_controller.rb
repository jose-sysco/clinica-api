module Api
  module Superadmin
    # Configuración de MFA del propio superadmin (Google/Microsoft Authenticator).
    class MfaController < BaseController
      self.allow_without_mfa  = true
      self.skip_generic_audit = true

      before_action :require_recent_mfa!, only: :regenerate_backup_codes

      # GET /api/superadmin/mfa
      def show
        render json: { enabled: current_user.otp_enabled?,
                       backup_codes_remaining: current_user.backup_codes_remaining }
      end

      # POST /api/superadmin/mfa/setup — genera el secreto y el QR (aún no activo)
      def setup
        if current_user.otp_enabled?
          render json: { error: "La verificación en dos pasos ya está activa." }, status: :conflict
          return
        end

        uri = current_user.prepare_otp!
        render json: {
          otpauth_uri: uri,
          secret:      current_user.otp_secret, # para ingresarlo manualmente si no se puede escanear
          qr_svg:      RQRCode::QRCode.new(uri).as_svg(module_size: 4, standalone: true, use_path: true)
        }
      end

      # POST /api/superadmin/mfa/enable  { code }
      def enable
        codes = current_user.enable_otp!(params[:code])
        unless codes
          render json: { error: "Código incorrecto. Revisa la hora de tu teléfono e intenta de nuevo." },
                 status: :unprocessable_entity
          return
        end

        # Cualquier sesión abierta antes de activar MFA queda cerrada.
        RefreshToken.revoke_all_for(current_user)
        AccessToken.revoke(session_payload)
        refresh_expires_at = SESSION_MAX_TTL.from_now
        access      = AccessToken.issue(current_user, ttl: ACCESS_TTL, scope: "superadmin", mfa: true,
                                                      mfa_at: Time.current.to_i)
        raw_refresh, = RefreshToken.generate_for(current_user, expires_at: refresh_expires_at)
        set_auth_cookies(scope: :superadmin, access_token: access, refresh_token: raw_refresh,
                         access_ttl: ACCESS_TTL, refresh_expires_at: refresh_expires_at)

        AuditLog.record!(action: "backoffice.mfa_enabled", actor: current_user, request: request)
        render json: { enabled: true, backup_codes: codes }
      end

      # POST /api/superadmin/mfa/backup_codes — nuevos códigos de respaldo
      def regenerate_backup_codes
        codes = current_user.regenerate_backup_codes!
        AuditLog.record!(action: "backoffice.mfa_backup_codes_regenerated", actor: current_user, request: request)
        render json: { backup_codes: codes }
      end
    end
  end
end
