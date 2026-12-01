module Api
  module Superadmin
    # Equipo interno de Agendia (usuarios del backoffice). Sólo owner, y las
    # escrituras exigen MFA reciente.
    class UsersController < BaseController
      MIN_PASSWORD_LENGTH = 12

      before_action -> { require_backoffice_role!(:owner) }
      before_action :require_recent_mfa!, except: :index
      before_action :load_member, only: %i[update change_password reset_mfa]

      def index
        render json: { data: team_scope.order(created_at: :desc).map { |u| user_json(u) } }
      end

      def create
        password = params.dig(:user, :password).to_s
        return render_weak_password unless strong_password?(password)

        user = ActsAsTenant.without_tenant do
          User.create!(
            user_params.merge(
              organization:          current_user.organization,
              role:                  :superadmin,
              status:                :active,
              email_verified_at:     Time.current,
              password:              password,
              password_confirmation: password
            )
          )
        end
        render json: user_json(user), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      def update
        changes_own_access = @member == current_user &&
          ((update_params.key?(:status) && update_params[:status] != @member.status) ||
           (update_params.key?(:backoffice_role) && update_params[:backoffice_role] != @member.effective_backoffice_role))
        if changes_own_access
          render json: { error: "No puedes cambiar tu propio rol o estado." }, status: :unprocessable_entity
          return
        end

        ActsAsTenant.without_tenant { @member.update!(update_params) }
        RefreshToken.revoke_all_for(@member) unless @member.active?
        render json: user_json(@member)
      rescue ActiveRecord::RecordInvalid, ArgumentError => e
        message = e.respond_to?(:record) ? e.record.errors.full_messages : [ e.message ]
        render json: { errors: message }, status: :unprocessable_entity
      end

      def change_password
        password = params[:password].to_s
        return render_weak_password unless strong_password?(password)

        ActsAsTenant.without_tenant do
          @member.update!(password: password, password_confirmation: password)
        end
        RefreshToken.revoke_all_for(@member)
        render json: { message: "Contraseña actualizada. Se cerraron sus sesiones abiertas." }
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # POST /api/superadmin/users/:id/reset_mfa — para quien perdió su teléfono
      def reset_mfa
        if @member == current_user
          render json: { error: "No puedes reiniciar tu propia verificación en dos pasos." }, status: :unprocessable_entity
          return
        end

        @member.disable_otp!
        RefreshToken.revoke_all_for(@member)
        render json: user_json(@member)
      end

      private

      # Sólo superadmins de organizaciones de plataforma
      def team_scope
        ActsAsTenant.without_tenant do
          User.superadmin.joins(:organization).where(organizations: { slug: Organization::PLATFORM_SLUGS })
        end
      end

      def load_member
        @member = team_scope.find_by(id: params[:id])
        render json: { error: "Usuario no encontrado" }, status: :not_found unless @member
      end

      def user_params
        params.require(:user).permit(:first_name, :last_name, :email, :phone, :backoffice_role)
      end

      def update_params
        params.require(:user).permit(:first_name, :last_name, :phone, :status, :backoffice_role)
      end

      def strong_password?(password)
        password.length >= MIN_PASSWORD_LENGTH && password.match?(/[a-z]/i) && password.match?(/\d/)
      end

      def render_weak_password
        render json: { errors: [ "La contraseña debe tener al menos #{MIN_PASSWORD_LENGTH} caracteres, letras y números." ] },
               status: :unprocessable_entity
      end

      def user_json(user)
        {
          id:              user.id,
          full_name:       user.full_name,
          first_name:      user.first_name,
          last_name:       user.last_name,
          email:           user.email,
          phone:           user.phone,
          status:          user.status,
          backoffice_role: user.effective_backoffice_role,
          mfa_enabled:     user.otp_enabled?,
          last_login_at:   user.last_login_at,
          last_login_ip:   user.last_login_ip,
          created_at:      user.created_at
        }
      end
    end
  end
end
