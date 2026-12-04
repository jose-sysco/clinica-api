require "csv"

module Api
  module Superadmin
    # Exportaciones CSV del backoffice (para Excel / contabilidad). No incluye
    # datos clínicos: para eso está "Exportar datos" en la ficha del cliente.
    #
    # GET /api/superadmin/exports/:kind   kind: customers | payments | users | audit_logs | email_logs
    class ExportsController < BaseController
      KINDS = {
        "customers"  => { roles: %i[owner support sales finance], label: "Clientes" },
        "payments"   => { roles: %i[owner finance],               label: "Pagos" },
        "users"      => { roles: %i[owner support],               label: "Usuarios de clínicas" },
        "audit_logs" => { roles: %i[owner],                       label: "Auditoría" },
        "email_logs" => { roles: %i[owner support],               label: "Correos enviados" }
      }.freeze

      MAX_ROWS = 50_000

      PLAN_ES   = { "trial" => "Prueba", "basic" => "Básico", "professional" => "Profesional", "enterprise" => "Empresarial" }.freeze
      STATUS_ES = { "active" => "Activo", "suspended" => "Suspendido", "inactive" => "Inactivo", "banned" => "Bloqueado" }.freeze
      ROLE_ES   = { "admin" => "Administrador", "doctor" => "Doctor", "receptionist" => "Recepción", "patient" => "Paciente" }.freeze

      before_action :load_kind

      def show
        rows = ActsAsTenant.without_tenant { rows_for(@kind) }
        csv  = build_csv(rows)

        AuditLog.record!(action: "backoffice.export_csv", actor: current_user, request: request,
                         metadata: { kind: @kind, rows: rows.size - 1, filters: filter_params,
                                     summary: "CSV de #{KINDS[@kind][:label].downcase} (#{rows.size - 1} filas)" })

        send_data "﻿#{csv}", type: "text/csv; charset=utf-8",
                                  filename: "agendia_#{@kind}_#{Date.current.iso8601}.csv"
      end

      private

      def load_kind
        @kind = params[:kind].to_s
        return render(json: { error: "Exportación desconocida" }, status: :not_found) unless KINDS.key?(@kind)

        require_backoffice_role!(*KINDS[@kind][:roles])
      end

      def rows_for(kind)
        case kind
        when "customers"  then customers_rows
        when "payments"   then payments_rows
        when "users"      then users_rows
        when "audit_logs" then audit_logs_rows
        when "email_logs" then email_logs_rows
        end
      end

      def filter_params
        params.permit(:event, :organization_id, :actor, :from, :to, :q, :status).to_h.compact_blank
      end

      def date_range(scope, column = :created_at)
        scope = scope.where(column => Date.parse(params[:from]).beginning_of_day..) if params[:from].present?
        scope = scope.where(column => ..Date.parse(params[:to]).end_of_day)         if params[:to].present?
        scope
      rescue Date::Error
        scope
      end

      def customers_rows
        configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
        orgs    = Organization.customers.includes(:salesperson).order(:name)
        users   = User.where(organization_id: orgs.select(:id)).where.not(role: :patient).group(:organization_id).count
        [ %w[ID Nombre Correo Teléfono Ciudad País Plan Estado Precio_mensual Precio_pactado Inicio_cobro
             Fin_prueba Usuarios Vendedor Alta Moneda_cobro Precio_cobro] ] +
          orgs.map do |o|
            [ o.id, o.name, o.email, o.phone, o.city, o.country, PLAN_ES[o.plan], STATUS_ES[o.status],
              o.monthly_price(configs), o.locked_price_monthly&.to_f, o.billing_starts_on&.iso8601,
              o.trial_ends_at&.to_date&.iso8601, users[o.id].to_i, o.salesperson&.name, o.created_at.to_date.iso8601,
              o.billing_currency, o.billing_price(configs) ]
          end
      end

      def payments_rows
        records = date_range(BillingRecord.includes(:organization, :recorded_by).order(period: :desc, id: :desc), :recorded_at)
        records = records.where(organization_id: params[:organization_id]) if params[:organization_id].present?
        [ %w[Cliente Periodo Monto Moneda Notas Registrado_por Registrado_el] ] +
          records.limit(MAX_ROWS).map do |r|
            [ r.organization&.name, r.period.strftime("%Y-%m"), r.amount_paid.to_f, r.currency, r.notes,
              r.recorded_by&.email, r.recorded_at&.iso8601 ]
          end
      end

      def users_rows
        users = User.where.not(role: :superadmin).where.not(organization_id: Organization.where(slug: Organization::PLATFORM_SLUGS).select(:id))
                    .includes(:organization).order(:organization_id, :email)
        users = users.where(organization_id: params[:organization_id]) if params[:organization_id].present?
        users = users.where.not(role: :patient) unless params[:include_patients].to_s == "true"
        [ %w[Clínica Nombre Correo Teléfono Rol Estado Correo_verificado Último_ingreso Alta] ] +
          users.limit(MAX_ROWS).map do |u|
            [ u.organization&.name, u.full_name, u.email, u.phone, ROLE_ES[u.role], STATUS_ES[u.status],
              u.email_verified? ? "Sí" : "No", u.last_login_at&.iso8601, u.created_at.to_date.iso8601 ]
          end
      end

      def audit_logs_rows
        logs = date_range(AuditLog.recent)
        logs = logs.where("action LIKE ?", "#{AuditLog.sanitize_sql_like(params[:event])}%") if params[:event].present?
        logs = logs.where(organization_id: params[:organization_id]) if params[:organization_id].present?
        logs = logs.where("actor_email ILIKE ?", "%#{AuditLog.sanitize_sql_like(params[:actor].to_s)}%") if params[:actor].present?
        orgs = Organization.pluck(:id, :name).to_h
        [ %w[Fecha Evento Quién Cliente Motivo Detalle IP] ] +
          logs.limit(MAX_ROWS).map do |l|
            [ l.created_at.iso8601, l.action, l.actor_email, orgs[l.organization_id], l.reason,
              l.metadata&.dig("summary"), l.ip ]
          end
      end

      def email_logs_rows
        logs = date_range(EmailLog.recent.includes(:organization))
        logs = logs.where(organization_id: params[:organization_id]) if params[:organization_id].present?
        logs = logs.where(status: params[:status]) if EmailLog.statuses.key?(params[:status].to_s)
        logs = logs.where("\"to\" ILIKE ?", "%#{EmailLog.sanitize_sql_like(params[:q].to_s)}%") if params[:q].present?
        [ %w[Fecha Para Asunto Tipo Estado Error Clínica] ] +
          logs.limit(MAX_ROWS).map do |e|
            [ e.created_at.iso8601, e.to, e.subject, e.label, e.sent? ? "Enviado" : "Falló", e.error, e.organization&.name ]
          end
      end

      # Evita inyección de fórmulas al abrir el CSV en Excel/Sheets.
      def build_csv(rows)
        CSV.generate(col_sep: ",") do |csv|
          rows.each { |row| csv << row.map { |v| safe_cell(v) } }
        end
      end

      def safe_cell(value)
        return value unless value.is_a?(String)

        value.match?(/\A[=+\-@\t\r]/) ? "'#{value}" : value
      end
    end
  end
end
