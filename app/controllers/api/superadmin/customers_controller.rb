module Api
  module Superadmin
    # Clientes con su indicador de salud y la ficha 360° de cada uno.
    class CustomersController < BaseController
      # GET /api/superadmin/customers — todas las clínicas (son pocas: el
      # filtrado y orden se hacen en el backoffice).
      def index
        ActsAsTenant.without_tenant do
          plan_configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
          orgs         = Organization.customers.includes(:salesperson).order(:name).to_a
          health       = CustomerHealth.for(orgs)
          paid_ids     = BillingRecord.where(period: Date.current.beginning_of_month).pluck(:organization_id).to_set
          open_tasks   = CustomerNote.open_tasks.where(organization_id: orgs.map(&:id)).group(:organization_id).count

          render json: {
            data: orgs.map do |o|
              summary_json(o, plan_configs).merge(
                health:             health[o.id],
                paid_current_month: paid_ids.include?(o.id),
                open_tasks:         open_tasks[o.id].to_i
              )
            end
          }
        end
      end

      # GET /api/superadmin/customers/:id — ficha 360°
      def show
        ActsAsTenant.without_tenant do
          org = Organization.customers.find_by(id: params[:id])
          return render(json: { error: "Cliente no encontrado" }, status: :not_found) unless org

          plan_configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
          health       = CustomerHealth.for([ org ])[org.id]

          render json: summary_json(org, plan_configs).merge(
            address:   org.address,
            timezone:  org.timezone,
            features:  org.enabled_features,
            feature_matrix: org.feature_matrix,
            listed:    org.listed,
            health:    health,
            usage:     usage_series(org),
            totals:    totals(org),
            users:     users_json(org),
            logins:    LoginEvent.where(organization_id: org.id).order(created_at: :desc).limit(25)
                                 .map { |e| e.slice(:email, :success, :failure_reason, :ip, :created_at) },
            billing:   billing_json(org, plan_configs),
            notes:     org.customer_notes.includes(:author).order(pinned: :desc, created_at: :desc).limit(100).map { |n| note_json(n) },
            timeline:  timeline(org)
          )
        end
      end

      private

      def summary_json(org, plan_configs)
        {
          id:                   org.id,
          name:                 org.name,
          slug:                 org.slug,
          email:                org.email,
          phone:                org.phone,
          city:                 org.city,
          country:              org.country,
          clinic_type:          org.clinic_type,
          status:               org.status,
          plan:                 org.plan,
          monthly_price:        org.monthly_price(plan_configs),
          billing_currency:     org.billing_currency,
          billing_price:        org.billing_price(plan_configs),
          has_custom_price:     org.locked_price_monthly.present? && org.locked_price_monthly.to_f != plan_configs[org.plan.to_s]&.price_monthly.to_f,
          trial_ends_at:        org.trial_ends_at,
          trial_days_remaining: org.trial_days_remaining,
          suspended_at:         org.suspended_at,
          locked_price_monthly: org.locked_price_monthly&.to_f,
          locked_price_monthly_usd: org.locked_price_monthly_usd&.to_f,
          max_doctors_override: org.max_doctors_override,
          max_patients_override: org.max_patients_override,
          billing_starts_on:    org.billing_starts_on,
          billable_this_month:  org.billable_period?(Date.current.beginning_of_month),
          created_at:           org.created_at,
          salesperson:          org.salesperson && { id: org.salesperson.id, name: org.salesperson.name }
        }
      end

      def usage_series(org)
        months = (0..11).map { |i| i.months.ago.to_date.beginning_of_month }.reverse
        range  = months.first..Time.current
        bucket = Arel.sql("DATE_TRUNC('month', created_at)::date")

        appts   = Appointment.where(organization_id: org.id, created_at: range).group(bucket).count
        records = MedicalRecord.where(organization_id: org.id, created_at: range).group(bucket).count
        pats    = Patient.where(organization_id: org.id, created_at: range).group(bucket).count
        logins  = LoginEvent.successful.where(organization_id: org.id, created_at: range).group(bucket).count

        months.map do |m|
          { month: m.strftime("%Y-%m"), appointments: appts[m].to_i, medical_records: records[m].to_i,
            new_patients: pats[m].to_i, logins: logins[m].to_i }
        end
      end

      def totals(org)
        {
          users:           User.where(organization_id: org.id).where.not(role: :patient).count,
          doctors:         Doctor.where(organization_id: org.id).count,
          patients:        Patient.where(organization_id: org.id).count,
          appointments:    Appointment.where(organization_id: org.id).count,
          medical_records: MedicalRecord.where(organization_id: org.id).count,
          max_doctors:     org.effective_max_doctors,
          max_patients:    org.effective_max_patients
        }
      end

      def users_json(org)
        User.where(organization_id: org.id).where.not(role: :patient).order(:role, :first_name).map do |u|
          { id: u.id, full_name: u.full_name, email: u.email, role: u.role, status: u.status,
            last_seen_at: u.last_seen_at, last_login_at: u.last_login_at, email_verified: u.email_verified? }
        end
      end

      def billing_json(org, plan_configs)
        records = BillingRecord.where(organization_id: org.id).order(period: :desc).limit(24)
        {
          monthly_price: org.monthly_price(plan_configs),
          billing_currency: org.billing_currency,
          billing_price: org.billing_price(plan_configs),
          paid_current_month: records.any? { |r| r.period == Date.current.beginning_of_month },
          # Total pagado en la moneda de cobro del cliente (no mezcla monedas).
          total_paid: BillingRecord.where(organization_id: org.id, currency: org.billing_currency).sum(:amount_paid).to_f,
          total_paid_by_currency: BillingRecord.where(organization_id: org.id).group(:currency).sum(:amount_paid)
                                               .transform_values(&:to_f),
          records: records.map { |r| { id: r.id, period: r.period.strftime("%Y-%m"), amount_paid: r.amount_paid.to_f,
                                        currency: r.currency, notes: r.notes, recorded_at: r.recorded_at } }
        }
      end

      def note_json(note)
        { id: note.id, kind: note.kind, body: note.body, pinned: note.pinned, due_on: note.due_on,
          completed_at: note.completed_at, author: note.author&.full_name, created_at: note.created_at }
      end

      # Línea de tiempo unificada: alta, licencia, pagos, acciones del equipo y notas.
      def timeline(org)
        events = [ { at: org.created_at, type: "signup", title: "Alta del cliente", detail: "Plan #{org.plan}" } ]

        org.license_change_logs.includes(:changed_by).order(created_at: :desc).limit(50).each do |l|
          changes = (l.change_data || {}).map { |k, v| "#{k}: #{v['from'].presence || '—'} → #{v['to'].presence || '—'}" }.join(", ")
          events << { at: l.created_at, type: "license", title: "Cambio de licencia",
                      detail: [ changes.presence, l.notes ].compact.join(" · "), actor: l.changed_by&.full_name }
        end

        BillingRecord.where(organization_id: org.id).order(recorded_at: :desc).limit(24).each do |b|
          events << { at: b.recorded_at, type: "payment", title: "Pago registrado",
                      detail: "#{b.period.strftime('%Y-%m')} · #{b.currency} #{'%.2f' % b.amount_paid}" }
        end

        # Las notas ya aparecen como tales; las escrituras durante soporte se
        # resumen en el inicio/fin de la sesión.
        AuditLog.where(organization_id: org.id)
                .where.not(action: "impersonate.write")
                .where.not("action LIKE 'backoffice.notes.%'")
                .recent.limit(50).each do |a|
          known  = AUDIT_TITLES.key?(a.action)
          detail = [ a.reason.presence, a.metadata&.dig("summary").presence ].compact.join(" · ").presence ||
                   (known ? nil : a.action.delete_prefix("backoffice."))
          events << { at: a.created_at, type: "audit", title: AUDIT_TITLES.fetch(a.action, "Acción del equipo"),
                      detail: detail, actor: a.actor_email }
        end

        org.customer_notes.includes(:author).order(created_at: :desc).limit(50).each do |n|
          events << { at: n.created_at, type: n.kind, title: n.task? ? "Tarea" : "Nota", detail: n.body.truncate(160),
                      actor: n.author&.full_name }
        end

        events.sort_by { |e| e[:at] || Time.at(0) }.reverse.first(150)
      end

      AUDIT_TITLES = {
        "impersonate.start"           => "Entró como cliente",
        "impersonate.end"             => "Salió de la sesión como cliente",
        "organization.export_backup"  => "Exportó respaldo de datos",
        "backoffice.organizations.update_license" => "Actualizó la licencia",
        "backoffice.billing.create"   => "Registró un pago",
        "backoffice.billing.destroy"  => "Eliminó un pago",
        "backoffice.organizations.create" => "Creó el cliente",
        "backoffice.organizations.update" => "Editó datos de la clínica",
        "backoffice.organizations.update_features" => "Cambió funciones del cliente",
        "backoffice.support_users.update" => "Editó un usuario",
        "backoffice.support_users.resend_verification" => "Reenvió verificación de correo",
        "backoffice.support_users.verify_email" => "Marcó un correo como verificado",
        "backoffice.support_users.send_password_reset" => "Envió enlace de contraseña",
        "backoffice.support_users.unlock" => "Desbloqueó el login de un usuario",
        "backoffice.support_users.sign_out_all" => "Cerró las sesiones de un usuario"
      }.freeze
    end
  end
end
