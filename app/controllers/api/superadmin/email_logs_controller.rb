module Api
  module Superadmin
    # Historial de correos enviados por el sistema (soporte: "no me llegó").
    class EmailLogsController < BaseController
      before_action -> { require_backoffice_role!(:owner, :support) }

      # GET /api/superadmin/email_logs?q=&organization_id=&status=&from=&to=&page=&per_page=
      def index
        ActsAsTenant.without_tenant do
          logs = EmailLog.recent.includes(:organization)
          logs = logs.where(organization_id: params[:organization_id]) if params[:organization_id].present?
          logs = logs.where(status: params[:status]) if EmailLog.statuses.key?(params[:status].to_s)
          logs = logs.where("\"to\" ILIKE ?", "%#{EmailLog.sanitize_sql_like(params[:q].to_s.strip)}%") if params[:q].present?
          logs = logs.where(created_at: Date.parse(params[:from]).beginning_of_day..) if params[:from].present?
          logs = logs.where(created_at: ..Date.parse(params[:to]).end_of_day)         if params[:to].present?

          per_page = [ 25, 50, 100 ].include?(params[:per_page].to_i) ? params[:per_page].to_i : 50
          pagy, page = pagy(logs, limit: per_page)

          render json: {
            data: page.map do |e|
              { id: e.id, to: e.to, subject: e.subject, label: e.label, status: e.status, error: e.error,
                organization: e.organization && { id: e.organization.id, name: e.organization.name },
                user_id: e.user_id, created_at: e.created_at }
            end,
            summary: {
              sent_24h:   EmailLog.sent.where(created_at: 24.hours.ago..).count,
              failed_24h: EmailLog.failed.where(created_at: 24.hours.ago..).count,
              failed_7d:  EmailLog.failed.where(created_at: 7.days.ago..).count
            },
            pagination: pagy_metadata(pagy)
          }
        end
      rescue Date::Error
        render json: { error: "Fecha inválida" }, status: :unprocessable_entity
      end
    end
  end
end
