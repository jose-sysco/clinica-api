module Api
  module Superadmin
    # Soporte de usuarios de las clínicas sin entrar a la base de datos:
    # buscar en todas las clínicas, ver su estado y resolver lo más común
    # (no le llegó la verificación, olvidó la contraseña, quedó bloqueado,
    # cambiar rol/estado). Toda acción queda en la auditoría.
    class SupportUsersController < BaseController
      before_action -> { require_backoffice_role!(:owner, :support) }
      before_action :load_user, except: :index
      before_action :require_reason!, only: %i[send_password_reset unlock sign_out_all verify_email]

      ROLE_LABELS   = { "admin" => "Administrador", "doctor" => "Doctor", "receptionist" => "Recepción",
                        "patient" => "Paciente" }.freeze
      STATUS_LABELS = { "active" => "activo", "inactive" => "inactivo", "banned" => "bloqueado" }.freeze

      # GET /api/superadmin/support_users?q=&organization_id=
      def index
        q = params[:q].to_s.strip
        if q.length < 2 && params[:organization_id].blank?
          return render json: { data: [], hint: "Escribe al menos 2 caracteres" }
        end

        users = ActsAsTenant.without_tenant do
          scope = clinic_users.includes(:organization).references(:organization)
          scope = scope.where(organization_id: params[:organization_id]) if params[:organization_id].present?
          if q.present?
            like = "%#{User.sanitize_sql_like(q)}%"
            scope = scope.where("users.email ILIKE :q OR users.first_name ILIKE :q OR users.last_name ILIKE :q OR " \
                                "CONCAT(users.first_name, ' ', users.last_name) ILIKE :q OR users.phone ILIKE :q OR " \
                                "organizations.name ILIKE :q", q: like)
          end
          scope.order("users.email").limit(50).to_a
        end

        render json: { data: users.map { |u| user_json(u) } }
      end

      # GET /api/superadmin/support_users/:id
      def show
        ActsAsTenant.without_tenant do
          render json: user_json(@user).merge(
            phone:          @user.phone,
            first_name:     @user.first_name,
            last_name:      @user.last_name,
            created_at:     @user.created_at,
            reset_password_sent_at: @user.reset_password_sent_at,
            login_attempts_last_hour: LoginThrottle.attempts(@user.email),
            login_attempts_limit: LoginThrottle::LIMIT,
            active_sessions: RefreshToken.where(user_id: @user.id, revoked_at: nil).where("expires_at > ?", Time.current).count,
            logins: LoginEvent.where("user_id = :id OR LOWER(email) = :email", id: @user.id, email: @user.email.downcase)
                              .order(created_at: :desc).limit(20)
                              .map { |e| e.slice(:success, :failure_reason, :ip, :user_agent, :created_at) },
            emails: EmailLog.where(to: @user.email).or(EmailLog.where(user_id: @user.id)).recent.limit(20)
                            .map { |e| email_json(e) }
          )
        end
      end

      # PATCH /api/superadmin/support_users/:id  { first_name, last_name, phone, role, status, reason }
      def update
        attrs = params.permit(:first_name, :last_name, :phone, :role, :status).to_h.transform_values { |v| v.to_s.strip.presence }
        if attrs.key?("role") && !User::CLINIC_ASSIGNABLE_ROLES.include?(attrs["role"])
          return render json: { error: "Rol no permitido" }, status: :unprocessable_entity
        end
        if attrs.key?("role") && @user.patient?
          return render json: { error: "No se puede cambiar el rol de un paciente" }, status: :unprocessable_entity
        end
        if attrs.key?("status") && !User.statuses.key?(attrs["status"])
          return render json: { error: "Estado no válido" }, status: :unprocessable_entity
        end

        status_changes = attrs.key?("status") && attrs["status"] != @user.status
        if status_changes
          require_reason!
          return if performed?
        end

        if removes_last_admin?(attrs)
          return render json: { error: "Es el único administrador activo de la clínica. Asigna otro antes de cambiarlo." },
                        status: :unprocessable_entity
        end

        before = @user.slice(:first_name, :last_name, :phone, :role, :status)
        ActsAsTenant.without_tenant { @user.update!(attrs) }
        RefreshToken.revoke_all_for(@user) unless @user.active?
        audit_summary!(change_summary(before))
        show
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # POST /api/superadmin/support_users/:id/resend_verification
      def resend_verification
        if @user.email_verified?
          return render json: { error: "El correo ya está verificado" }, status: :unprocessable_entity
        end

        ActsAsTenant.without_tenant { @user.update!(email_verification_token: SecureRandom.urlsafe_base64(32)) }
        EmailVerificationJob.perform_later(@user.id)
        audit_summary!("Reenvío de verificación a #{@user.email}")
        render json: { message: "Se envió un nuevo enlace de verificación a #{@user.email}" }
      end

      # POST /api/superadmin/support_users/:id/verify_email  { reason }
      def verify_email
        if @user.email_verified?
          return render json: { error: "El correo ya está verificado" }, status: :unprocessable_entity
        end

        ActsAsTenant.without_tenant { @user.update!(email_verified_at: Time.current, email_verification_token: nil) }
        audit_summary!("Correo de #{@user.email} marcado como verificado")
        render json: { message: "Correo marcado como verificado" }
      end

      # POST /api/superadmin/support_users/:id/send_password_reset  { reason }
      # El equipo nunca ve ni define la contraseña: se envía el enlace al usuario.
      def send_password_reset
        raw_token, hashed_token = Devise.token_generator.generate(User, :reset_password_token)
        ActsAsTenant.without_tenant do
          @user.update!(reset_password_token: hashed_token, reset_password_sent_at: Time.now.utc)
        end
        ActsAsTenant.with_tenant(@user.organization) do
          PasswordMailer.reset_password(@user, raw_token, @user.organization).deliver_now
        end
        audit_summary!("Enlace para restablecer contraseña enviado a #{@user.email}")
        render json: { message: "Se envió el enlace para restablecer la contraseña a #{@user.email}" }
      rescue StandardError => e
        Rails.logger.error("[SupportUsers] reset de contraseña falló: #{e.class}: #{e.message}")
        render json: { error: "No se pudo enviar el correo. Revisa el historial de correos." }, status: :bad_gateway
      end

      # POST /api/superadmin/support_users/:id/unlock  { reason }
      def unlock
        attempts = LoginThrottle.attempts(@user.email)
        LoginThrottle.reset!(@user.email)
        audit_summary!("Desbloqueo de login de #{@user.email} (#{attempts} intentos en la última hora)")
        render json: { message: "Listo: #{@user.email} puede volver a intentar iniciar sesión" }
      end

      # POST /api/superadmin/support_users/:id/sign_out_all  { reason }
      def sign_out_all
        count = RefreshToken.revoke_all_for(@user)
        audit_summary!("Cierre de #{count} sesión(es) de #{@user.email}")
        render json: { message: "Se cerraron #{count} sesión(es) abiertas" }
      end

      private

      # Usuarios de clínicas (nunca del equipo Agendia: esos se gestionan en Equipo).
      def clinic_users
        User.where.not(role: :superadmin).where.not(organization_id: Organization.where(slug: Organization::PLATFORM_SLUGS).select(:id))
      end

      def load_user
        @user = ActsAsTenant.without_tenant { clinic_users.includes(:organization).find_by(id: params[:id]) }
        return render json: { error: "Usuario no encontrado" }, status: :not_found unless @user

        @audit_organization_id = @user.organization_id
      end

      def removes_last_admin?(attrs)
        return false unless @user.admin? && @user.active?
        return false unless (attrs.key?("role") && attrs["role"] != "admin") ||
                            (attrs.key?("status") && attrs["status"] != "active")

        ActsAsTenant.without_tenant do
          !User.where(organization_id: @user.organization_id, role: :admin, status: :active).where.not(id: @user.id).exists?
        end
      end

      def change_summary(before)
        parts = []
        parts << "rol #{ROLE_LABELS[before['role']]} → #{ROLE_LABELS[@user.role]}" if before["role"] != @user.role
        parts << "estado #{STATUS_LABELS[before['status']]} → #{STATUS_LABELS[@user.status]}" if before["status"] != @user.status
        if before.values_at("first_name", "last_name") != [ @user.first_name, @user.last_name ]
          parts << "nombre #{before['first_name']} #{before['last_name']} → #{@user.full_name}"
        end
        parts << "teléfono actualizado" if before["phone"] != @user.phone
        "#{@user.email}: #{parts.any? ? parts.join(', ') : 'sin cambios'}"
      end

      def user_json(user)
        {
          id:               user.id,
          full_name:        user.full_name,
          email:            user.email,
          role:             user.role,
          status:           user.status,
          email_verified:   user.email_verified?,
          last_login_at:    user.last_login_at,
          last_seen_at:     user.last_seen_at,
          login_locked:     LoginThrottle.locked?(user.email),
          organization:     { id: user.organization.id, name: user.organization.name, status: user.organization.status,
                              plan: user.organization.plan }
        }
      end

      def email_json(log)
        { id: log.id, to: log.to, subject: log.subject, label: log.label, status: log.status, error: log.error,
          created_at: log.created_at }
      end
    end
  end
end
