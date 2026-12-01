module Api
  module Superadmin
    # Bitácora de auditoría (sólo owner).
    class AuditLogsController < BaseController
      before_action -> { require_backoffice_role!(:owner) }

      # GET /api/superadmin/audit_logs?action=&organization_id=&actor_id=&from=&to=&page=
      def index
        ActsAsTenant.without_tenant do
          logs = AuditLog.recent
          logs = logs.where("action LIKE ?", "#{AuditLog.sanitize_sql_like(params[:event])}%") if params[:event].present?
          logs = logs.where(organization_id: params[:organization_id]) if params[:organization_id].present?
          logs = logs.where(actor_id: params[:actor_id])               if params[:actor_id].present?
          logs = logs.where("actor_email ILIKE ?", "%#{AuditLog.sanitize_sql_like(params[:actor].to_s)}%") if params[:actor].present?
          logs = logs.where(created_at: Date.parse(params[:from]).beginning_of_day..) if params[:from].present?
          logs = logs.where(created_at: ..Date.parse(params[:to]).end_of_day)         if params[:to].present?

          per_page = [ 25, 50, 100 ].include?(params[:per_page].to_i) ? params[:per_page].to_i : 50
          pagy, page = pagy(logs, limit: per_page)
          orgs = Organization.where(id: page.map(&:organization_id).compact.uniq).pluck(:id, :name).to_h

          render json: {
            data: page.map do |l|
              { id: l.id, action: l.action, actor_email: l.actor_email, organization_id: l.organization_id,
                organization_name: orgs[l.organization_id], reason: l.reason, ip: l.ip, user_agent: l.user_agent,
                metadata: l.metadata, created_at: l.created_at }
            end,
            pagination: pagy_metadata(pagy)
          }
        end
      rescue Date::Error
        render json: { error: "Fecha inválida" }, status: :unprocessable_entity
      end
    end
  end
end
