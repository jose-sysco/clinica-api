module Api
  module Superadmin
    # Estado de la plataforma: colas de trabajos, accesos y actividad sensible.
    class PlatformController < BaseController
      before_action -> { require_backoffice_role!(:owner, :support) }

      def show
        ActsAsTenant.without_tenant do
          failed = SolidQueue::FailedExecution.includes(:job).order(created_at: :desc).limit(20)

          render json: {
            jobs: {
              pending:   SolidQueue::ReadyExecution.count,
              scheduled: SolidQueue::ScheduledExecution.count,
              failed:    SolidQueue::FailedExecution.count,
              recent_failures: failed.map do |f|
                { id: f.id, job_class: f.job&.class_name, queue: f.job&.queue_name, created_at: f.created_at,
                  error: f.error.is_a?(Hash) ? f.error["message"].to_s.truncate(300) : f.error.to_s.truncate(300) }
              end
            },
            security: {
              failed_logins_24h:        LoginEvent.failed.where(created_at: 24.hours.ago..).count,
              failed_logins_by_ip_24h:  LoginEvent.failed.where(created_at: 24.hours.ago..).group(:ip).count
                                                  .sort_by { |_, c| -c }.first(10).to_h,
              backoffice_logins_7d:     AuditLog.where(action: "backoffice.login", created_at: 7.days.ago..).count,
              impersonations_7d:        AuditLog.where(action: "impersonate.start", created_at: 7.days.ago..).count,
              exports_30d:              AuditLog.where(action: "organization.export_backup", created_at: 30.days.ago..).count,
              team_without_mfa:         User.superadmin.where(otp_enabled_at: nil).pluck(:email)
            },
            usage: {
              active_users_24h: User.where(last_seen_at: 24.hours.ago..).count,
              active_users_7d:  User.where(last_seen_at: 7.days.ago..).count,
              logins_24h:       LoginEvent.successful.where(created_at: 24.hours.ago..).count
            },
            versions: { rails: Rails.version, ruby: RUBY_VERSION }
          }
        end
      end
    end
  end
end
