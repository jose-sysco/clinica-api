module Api
  module Superadmin
    # Estado de la plataforma para no tener que entrar a la base de datos ni a
    # Render: servicios, trabajos en segundo plano (con reintento/descartar),
    # seguridad, uso y volumen de datos.
    class PlatformController < BaseController
      before_action -> { require_backoffice_role!(:owner, :support) }
      before_action :load_failed_execution, only: %i[retry_job discard_job]

      BOOTED_AT = Time.current

      def show
        ActsAsTenant.without_tenant do
          render json: {
            generated_at: Time.current,
            services:     services,
            jobs:         jobs,
            security:     security,
            usage:        usage,
            data:         data_volume,
            deploy:       deploy_info
          }
        end
      end

      # POST /api/superadmin/platform/jobs/:id/retry
      def retry_job
        audit_summary!(failed_job_summary)
        @failed.retry
        render json: { ok: true }
      end

      # DELETE /api/superadmin/platform/jobs/:id
      def discard_job
        audit_summary!(failed_job_summary)
        @failed.discard
        render json: { ok: true }
      end

      private

      def heartbeat_ago(time)
        return "desconocido" unless time

        seconds = (Time.current - time).to_i
        seconds < 60 ? "hace #{[ seconds, 1 ].max} s" : "hace #{seconds / 60} min"
      end

      def failed_job_summary
        error = @failed.error.is_a?(Hash) ? @failed.error["exception_class"] : nil
        [ @failed.job&.class_name || "Trabajo ##{@failed.job_id}", error ].compact.join(" · ")
      end

      def load_failed_execution
        @failed = SolidQueue::FailedExecution.includes(:job).find_by(id: params[:id])
        render json: { error: "Trabajo no encontrado" }, status: :not_found unless @failed
      end

      # ── Servicios ──────────────────────────────────────────────────────────

      def services
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        ActiveRecord::Base.connection.select_value("SELECT 1")
        db_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(1)
        processes = SolidQueue::Process.all.to_a
        last_beat = processes.map(&:last_heartbeat_at).compact.max
        workers_ok = processes.any? { |p| p.kind == "Worker" && p.last_heartbeat_at && p.last_heartbeat_at > 5.minutes.ago }

        mail_provider = if ENV["RESEND_API_KEY"].present? then "Resend"
        elsif ENV["SMTP_HOST"].present? then "SMTP"
        end

        [
          { key: "database", name: "Base de datos", status: db_ms < 200 ? "ok" : "warn",
            detail: "Responde en #{db_ms} ms · #{ActiveRecord::Base.connection.select_value("SELECT pg_size_pretty(pg_database_size(current_database()))")}" },
          { key: "jobs", name: "Trabajos en segundo plano", status: workers_ok ? "ok" : "down",
            detail: workers_ok ? "#{processes.size} procesos activos · último latido #{heartbeat_ago(last_beat)}" : "Sin procesos activos: no se envían correos ni recordatorios" },
          { key: "mail", name: "Correo", status: mail_provider ? "ok" : (Rails.env.production? ? "down" : "warn"),
            detail: mail_provider ? "Proveedor: #{mail_provider}" : "Sin proveedor configurado (RESEND_API_KEY o SMTP_HOST)" },
          storage_status
        ]
      end

      STORAGE_NAMES = { "supabase" => "Supabase Storage", "amazon" => "Amazon S3", "local" => "Disco local" }.freeze

      # Prueba real del almacenamiento: escribe, lee y borra un objeto pequeño.
      def storage_status
        name = Rails.application.config.active_storage.service.to_s
        label = STORAGE_NAMES.fetch(name, name)
        if name == "local"
          return { key: "storage", name: "Archivos", status: Rails.env.production? ? "down" : "ok",
                   detail: Rails.env.production? ? "#{label}: se borra en cada deploy. Subidas bloqueadas hasta configurar STORAGE_*" : label }
        end

        service = ActiveStorage::Blob.service
        key     = "healthcheck/#{SecureRandom.hex(8)}"
        t0      = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        Timeout.timeout(8) do
          service.upload(key, StringIO.new("ok"), checksum: OpenSSL::Digest::MD5.base64digest("ok"))
          raise "lectura no coincide" unless service.download(key) == "ok"
          service.delete(key)
        end
        ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round
        bucket = service.respond_to?(:bucket) ? service.bucket.name : nil
        { key: "storage", name: "Archivos", status: "ok", detail: "#{label}#{bucket && " · bucket #{bucket}"} · prueba de escritura OK (#{ms} ms)" }
      rescue StandardError, Timeout::Error => e
        Rails.logger.error("[Storage] healthcheck falló: #{e.class}: #{e.message}")
        { key: "storage", name: "Archivos", status: "down", detail: "#{label}: no se pudo escribir (#{e.class.name.demodulize}: #{e.message.to_s.first(120)})" }
      end

      # ── Trabajos ───────────────────────────────────────────────────────────

      def jobs
        failed = SolidQueue::FailedExecution.includes(:job).order(created_at: :desc).limit(25)
        {
          pending:   SolidQueue::ReadyExecution.count,
          scheduled: SolidQueue::ScheduledExecution.count,
          failed:    SolidQueue::FailedExecution.count,
          finished_24h: SolidQueue::Job.where(finished_at: 24.hours.ago..).count,
          by_class_24h: SolidQueue::Job.where(created_at: 24.hours.ago..).group(:class_name).count.sort_by { |_, c| -c }.first(8).to_h,
          recent_failures: failed.map do |f|
            { id: f.id, job_class: f.job&.class_name, queue: f.job&.queue_name, created_at: f.created_at,
              exception: f.exception_class, error: f.message.to_s.truncate(400) }
          end
        }
      end

      # ── Seguridad ──────────────────────────────────────────────────────────

      def security
        failed_24h = LoginEvent.failed.where(created_at: 24.hours.ago..)
        {
          failed_logins_24h:  failed_24h.count,
          failed_by_ip_24h:   failed_24h.group(:ip).count.sort_by { |_, c| -c }.first(8).to_h,
          failed_by_email_24h: failed_24h.group(:email).count.sort_by { |_, c| -c }.first(8).to_h,
          logins_7d:          daily(LoginEvent.successful),
          failed_logins_7d:   daily(LoginEvent.failed),
          team_without_mfa:   User.superadmin.where(otp_enabled_at: nil).pluck(:email),
          recent_impersonations: AuditLog.where(action: "impersonate.start").recent.limit(8)
                                         .map { |a| audit_brief(a) },
          recent_exports:     AuditLog.where(action: "organization.export_backup").recent.limit(8)
                                      .map { |a| audit_brief(a) },
          recent_backoffice_logins: AuditLog.where(action: %w[backoffice.login backoffice.login_failed]).recent.limit(10)
                                            .map { |a| audit_brief(a) }
        }
      end

      # ── Uso ────────────────────────────────────────────────────────────────

      def usage
        {
          active_users_24h: User.where(last_seen_at: 24.hours.ago..).count,
          active_users_7d:  User.where(last_seen_at: 7.days.ago..).count,
          active_users_30d: User.where(last_seen_at: 30.days.ago..).count,
          active_clinics_7d: User.where(last_seen_at: 7.days.ago..).distinct.count(:organization_id),
          appointments_7d:  daily(Appointment),
          signups_30d:      Organization.customers.where(created_at: 30.days.ago..).count
        }
      end

      def data_volume
        {
          organizations:   Organization.customers.count,
          users:           User.count,
          patients:        Patient.count,
          appointments:    Appointment.count,
          medical_records: MedicalRecord.count,
          files:           ActiveStorage::Blob.count,
          files_bytes:     ActiveStorage::Blob.sum(:byte_size)
        }
      end

      def deploy_info
        {
          rails: Rails.version, ruby: RUBY_VERSION, env: Rails.env,
          commit: ENV["RENDER_GIT_COMMIT"].to_s.first(7).presence,
          branch: ENV["RENDER_GIT_BRANCH"].presence,
          booted_at: BOOTED_AT
        }
      end

      # Conteo diario de los últimos 7 días (en la zona horaria de la app).
      def daily(scope)
        days   = (0..6).map { |i| i.days.ago.to_date }.reverse
        counts = scope.where(created_at: days.first.beginning_of_day..)
                      .group(Arel.sql("DATE(created_at AT TIME ZONE 'UTC' AT TIME ZONE '#{Time.zone.tzinfo.name}')")).count
        days.map { |d| { day: d.to_s, count: counts[d].to_i } }
      end

      def audit_brief(a)
        { at: a.created_at, actor: a.actor_email, action: a.action, reason: a.reason,
          organization: a.organization_id && Organization.find_by(id: a.organization_id)&.name, ip: a.ip }
      end
    end
  end
end
