module Api
  module Superadmin
    class OrganizationsController < BaseController
      IMPERSONATION_TTL = 30.minutes

      before_action -> { require_backoffice_role!(:owner, :sales) },           only: :create
      before_action -> { require_backoffice_role!(:owner, :finance, :sales) }, only: :update_license
      before_action -> { require_backoffice_role!(:owner, :support) },         only: :impersonate
      before_action -> { require_backoffice_role!(:owner) },                   only: :export_backup
      before_action -> { require_backoffice_role!(:owner, :support) },         only: :update
      before_action -> { require_backoffice_role!(:owner, :sales) },           only: :update_features
      before_action :require_recent_mfa!, only: %i[impersonate export_backup]
      before_action :require_reason!,     only: %i[impersonate export_backup]
      before_action :load_organization,   only: %i[update update_features update_license impersonate export_backup]

      def index
        ActsAsTenant.without_tenant do
          orgs = Organization.order(created_at: :desc)
          orgs = orgs.where(status: params[:status]) if params[:status].present?
          orgs = orgs.where(plan: params[:plan])     if params[:plan].present?

          if params[:q].present?
            q = "%#{params[:q].downcase}%"
            orgs = orgs.where("LOWER(name) LIKE ? OR LOWER(email) LIKE ? OR slug LIKE ?", q, q, q)
          end

          pagy, orgs = pagy(orgs, limit: 15)

          render json: {
            data:       orgs.map { |o| org_summary_json(o) },
            pagination: pagy_metadata(pagy)
          }
        end
      end

      def show
        ActsAsTenant.without_tenant do
          org = Organization.find(params[:id])
          render json: org_detail_json(org)
        end
      end

      def create
        ActsAsTenant.without_tenant do
          org = nil
          ActiveRecord::Base.transaction do
            org = Organization.new(org_create_params)
            org.save!

            admin_email = params.dig(:admin, :email).presence || org.email
            admin = User.new(
              first_name:            params.dig(:admin, :first_name),
              last_name:             params.dig(:admin, :last_name),
              email:                 admin_email,
              password:              params.dig(:admin, :password),
              password_confirmation: params.dig(:admin, :password),
              organization:          org,
              role:                  :admin,
              status:                :active,
              email_verified_at:     Time.current
            )
            admin.save!
          end
          @audit_organization_id = org.id
          audit_summary!("Cliente nuevo: #{org.name} · plan #{LICENSE_VALUES.dig(:plan, org.plan) || org.plan}")
          render json: org_detail_json(org), status: :created
        end
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # GET|POST /api/superadmin/organizations/:id/export_backup?reason=...
      # Exporta datos clínicos (PHI): sólo owner, con motivo y MFA reciente.
      def export_backup
        require "zip"
        require "csv"

        org = @organization
        tz  = org.timezone
        counts = {}

        zip_data = ActsAsTenant.with_tenant(org) do
          counts = { patients: Patient.count, appointments: Appointment.count, medical_records: MedicalRecord.count }
          buffer = Zip::OutputStream.write_buffer do |zip|
            zip.put_next_entry("pacientes.csv")
            zip.write(patients_csv(tz))

            zip.put_next_entry("citas.csv")
            zip.write(appointments_csv(tz))

            zip.put_next_entry("expedientes.csv")
            zip.write(medical_records_csv(tz))
          end
          buffer.string
        end

        AuditLog.record!(action: "organization.export_backup", actor: current_user, request: request,
                         organization: org, auditable: org, reason: @reason, metadata: counts)

        filename = "backup_#{org.slug}_#{Date.today.strftime('%Y%m%d')}.zip"
        send_data zip_data, filename: filename, type: "application/zip", disposition: "attachment"
      end

      # POST /api/superadmin/organizations/:id/impersonate  { reason }
      # Abre una sesión de 30 min en el portal como el administrador de la
      # clínica. La sesión lleva la marca del superadmin (claim imp), todo lo
      # que modifique queda auditado y no se emite refresh token.
      def impersonate
        org   = @organization
        admin = ActsAsTenant.without_tenant { org.users.find_by(role: :admin, status: :active) }

        unless admin
          render json: { error: "No hay un administrador activo en esta organización" }, status: :unprocessable_entity
          return
        end

        log = AuditLog.record!(action: "impersonate.start", actor: current_user, request: request,
                               organization: org, auditable: admin, reason: @reason,
                               metadata: { as_user_id: admin.id, as_email: admin.email })

        @skip_generic_audit = true # ya quedó registrado como impersonate.start
        token = AccessToken.issue(admin, ttl: IMPERSONATION_TTL, imp: current_user.id, imp_log: log.id)
        set_auth_cookies(scope: :tenant, access_token: token, access_ttl: IMPERSONATION_TTL)

        render json: {
          organization_slug: org.slug,
          organization_name: org.name,
          organization_id:   org.id,
          expires_at:        IMPERSONATION_TTL.from_now,
          user: { id: admin.id, full_name: admin.full_name, email: admin.email, role: admin.role }
        }
      end

      EDITABLE_FIELDS = {
        "name" => "Nombre", "phone" => "Teléfono", "address" => "Dirección", "city" => "Ciudad",
        "country" => "País", "timezone" => "Zona horaria", "clinic_type" => "Tipo de clínica",
        "listed" => "Aparece en el directorio público"
      }.freeze

      # PATCH /api/superadmin/organizations/:id — datos de la clínica.
      # El correo de la organización es inmutable (identidad de la cuenta).
      def update
        org   = @organization
        attrs = params.permit(*EDITABLE_FIELDS.keys).to_h.transform_values { |v| v.is_a?(String) ? v.strip.presence : v }
        if attrs.key?("timezone") && ActiveSupport::TimeZone[attrs["timezone"].to_s].nil?
          return render json: { errors: [ "Zona horaria no válida" ] }, status: :unprocessable_entity
        end
        if attrs.key?("clinic_type") && !Organization.clinic_types.key?(attrs["clinic_type"])
          return render json: { errors: [ "Tipo de clínica no válido" ] }, status: :unprocessable_entity
        end

        ActsAsTenant.without_tenant { org.update!(attrs) }
        changed = org.saved_changes.keys & EDITABLE_FIELDS.keys
        audit_summary!(changed.any? ? changed.map { |f| org_field_change(f, org.saved_changes[f]) }.join("; ") : "Sin cambios")
        render json: org_detail_json(org)
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/superadmin/organizations/:id/update_features
      #   { feature: "inventory", enabled: true|false|null, until: "2027-01-31", note: "..." }
      # enabled null = quitar la excepción y volver a lo que dice el plan.
      def update_features
        org = @organization
        key = params[:feature].to_s
        unless PlanConfiguration::FEATURES.key?(key)
          return render json: { errors: [ "Función desconocida" ] }, status: :unprocessable_entity
        end
        if PlanConfiguration::ALWAYS_ON.include?(key)
          return render json: { errors: [ "Las funciones base siempre están incluidas" ] }, status: :unprocessable_entity
        end

        overrides = (org.feature_overrides || {}).deep_dup
        label     = PlanConfiguration::FEATURES[key][:label]

        if params[:enabled].nil? || params[:enabled].to_s == ""
          overrides.delete(key)
          summary = "#{label}: vuelve a lo que incluye el plan"
        else
          enabled = ActiveModel::Type::Boolean.new.cast(params[:enabled])
          until_date = params[:until].presence && Date.parse(params[:until].to_s)
          if until_date && until_date < Date.current
            return render json: { errors: [ "La fecha de vencimiento ya pasó" ] }, status: :unprocessable_entity
          end

          overrides[key] = { "enabled" => enabled, "until" => until_date&.iso8601, "note" => params[:note].to_s.strip.first(200).presence,
                             "by" => current_user.email, "at" => Time.current.iso8601 }.compact
          summary = "#{label}: #{enabled ? 'activada' : 'quitada'} para este cliente" \
                    "#{until_date ? " hasta #{until_date.strftime('%d/%m/%Y')}" : ''}" \
                    "#{overrides[key]['note'] ? " (#{overrides[key]['note']})" : ''}"
        end

        ActsAsTenant.without_tenant { org.update!(feature_overrides: overrides) }
        audit_summary!(summary)
        render json: { features: org.feature_matrix }
      rescue Date::Error
        render json: { errors: [ "Fecha no válida" ] }, status: :unprocessable_entity
      end

      def update_license
        ActsAsTenant.without_tenant do
          org = @organization

          # Snapshot of fields before the update for the audit log
          tracked_fields = %i[plan status trial_ends_at suspended_at billing_currency locked_price_monthly locked_price_monthly_usd max_doctors_override max_patients_override salesperson_id billing_starts_on]
          before_snapshot = tracked_fields.index_with { |f| org.public_send(f).to_s }

          updates = {}
          updates[:plan]          = params[:plan]          if params[:plan].present?
          updates[:status]        = params[:status]        if params[:status].present?
          updates[:trial_ends_at] = params[:trial_ends_at] if params[:trial_ends_at].present?

          if params[:status] == "suspended"
            updates[:suspended_at] = Time.current
          elsif params[:status] == "active"
            updates[:suspended_at] = nil
          end

          # Precio personalizado explícito (descuento, acuerdo especial)
          if params[:locked_price_monthly].present?
            updates[:locked_price_monthly] = params[:locked_price_monthly]
          end
          if params[:locked_price_monthly_usd].present?
            updates[:locked_price_monthly_usd] = params[:locked_price_monthly_usd]
          end

          # Moneda de cobro (GTQ | USD)
          updates[:billing_currency] = params[:billing_currency].to_s.upcase if params[:billing_currency].present?

          # Límites de capacidad personalizados (null = limpiar override, usa plan)
          if params.key?(:max_doctors_override)
            updates[:max_doctors_override] = params[:max_doctors_override].presence
          end
          if params.key?(:max_patients_override)
            updates[:max_patients_override] = params[:max_patients_override].presence
          end

          # Vendedor asignado
          if params.key?(:salesperson_id)
            updates[:salesperson_id] = params[:salesperson_id].presence
          end

          # Si cambia de plan, cada precio que no se especificó toma el
          # precio vigente del nuevo plan.
          if params[:plan].present?
            plan_config = PlanConfiguration.find_by(plan: params[:plan])
            if plan_config
              updates[:locked_price_monthly]     = plan_config.price_monthly     if params[:locked_price_monthly].blank?
              updates[:locked_price_monthly_usd] = plan_config.price_monthly_usd if params[:locked_price_monthly_usd].blank?
            end
          end

          # Inicio de cobro: explícito (YYYY-MM) o, al pasar de prueba a pago,
          # el mes de la conversión.
          if params[:billing_starts_on].present?
            year, month = params[:billing_starts_on].to_s.split("-").map(&:to_i)
            updates[:billing_starts_on] = Date.new(year, month, 1)
          elsif org.trial? && params[:plan].present? && params[:plan] != "trial" && org.billing_starts_on.nil?
            updates[:billing_starts_on] = Date.current.beginning_of_month
          end

          org.update!(updates)

          # Build diff for audit log
          after_snapshot = tracked_fields.index_with { |f| org.public_send(f).to_s }
          diff = tracked_fields.each_with_object({}) do |field, h|
            next if before_snapshot[field] == after_snapshot[field]

            h[field] = { from: before_snapshot[field], to: after_snapshot[field] }
          end

          audit_summary!(license_change_summary(diff, params[:notes]))

          if diff.any? || params[:notes].present?
            LicenseChangeLog.create!(
              organization: org,
              changed_by:   current_user,
              change_data:  diff,
              notes:        params[:notes].presence
            )
          end

          render json: org_detail_json(org)
        end
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      rescue Date::Error
        render json: { errors: [ "Fecha de inicio de cobro inválida (usa AAAA-MM)" ] }, status: :unprocessable_entity
      end

      def license_logs
        ActsAsTenant.without_tenant do
          org  = Organization.find(params[:id])
          logs = org.license_change_logs.order(created_at: :desc).limit(50)
          render json: logs.map { |l| license_log_json(l) }
        end
      end

      def billing_history
        ActsAsTenant.without_tenant do
          org     = Organization.find(params[:id])
          records = BillingRecord.where(organization: org).order(period: :desc)
          plan_configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
          expected     = org.billing_price(plan_configs, include_trial: true)

          render json: records.map { |r| billing_history_json(r, expected, org.billing_currency) }
        end
      end

      private

      LICENSE_FIELDS = {
        plan: "Plan", status: "Estado", trial_ends_at: "Fin de la prueba", suspended_at: "Suspendido",
        billing_currency: "Moneda de cobro",
        locked_price_monthly: "Precio pactado", locked_price_monthly_usd: "Precio pactado USD",
        max_doctors_override: "Máx. doctores", max_patients_override: "Máx. pacientes",
        salesperson_id: "Vendedor", billing_starts_on: "Inicio de cobro"
      }.freeze

      LICENSE_VALUES = {
        plan:   { "trial" => "Trial", "basic" => "Básico", "professional" => "Profesional", "enterprise" => "Empresarial" },
        status: { "active" => "activo", "suspended" => "suspendido", "inactive" => "inactivo" }
      }.freeze

      def license_change_summary(diff, notes)
        parts = diff.map do |field, change|
          from, to = [ change[:from], change[:to] ].map { |v| license_value(field, v) }
          "#{LICENSE_FIELDS.fetch(field, field.to_s)}: #{from} → #{to}"
        end
        parts << "nota: #{notes.to_s.truncate(120)}" if notes.present?
        parts.any? ? parts.join("; ") : "Sin cambios"
      end

      def license_value(field, value)
        return "—" if value.blank?

        case field
        when :plan, :status then LICENSE_VALUES[field].fetch(value, value)
        when :billing_starts_on then audit_month(value)
        when :trial_ends_at, :suspended_at then (Time.zone.parse(value)&.strftime("%d/%m/%Y") || value)
        when :locked_price_monthly then audit_money(value)
        when :locked_price_monthly_usd then audit_money(value, "USD")
        when :salesperson_id then Salesperson.find_by(id: value)&.name || "##{value}"
        else value
        end
      end

      def patients_csv(tz)
        patients = Patient.includes(:owner).order(:name).all
        CSV.generate(encoding: "UTF-8") do |csv|
          csv << %w[id nombre tipo especie raza genero fecha_nacimiento propietario_nombre propietario_email propietario_telefono alergias condiciones_cronicas notas estado creado_en]
          patients.each do |p|
            csv << [
              p.id, p.name, p.patient_type, p.species, p.breed, p.gender,
              p.birthdate,
              p.owner&.full_name, p.owner&.email, p.owner&.phone,
              p.allergies, p.chronic_conditions, p.notes, p.status,
              p.created_at&.in_time_zone(tz)&.strftime("%Y-%m-%d %H:%M")
            ]
          end
        end
      end

      def appointments_csv(tz)
        appts = Appointment.includes(:patient, :location, doctor: :user).order(:scheduled_at).all
        CSV.generate(encoding: "UTF-8") do |csv|
          csv << %w[id paciente doctor sede estado tipo fecha_hora motivo notas creado_en]
          appts.each do |a|
            csv << [
              a.id,
              a.patient.name,
              a.doctor.full_name,
              a.location&.name,
              a.status,
              a.appointment_type,
              a.scheduled_at.in_time_zone(tz).strftime("%Y-%m-%d %H:%M"),
              a.reason,
              a.notes,
              a.created_at.in_time_zone(tz).strftime("%Y-%m-%d %H:%M")
            ]
          end
        end
      end

      def medical_records_csv(tz)
        records = MedicalRecord.includes(:patient, doctor: :user).order(:created_at).all
        CSV.generate(encoding: "UTF-8") do |csv|
          csv << %w[id paciente doctor diagnostico tratamiento medicamentos notas peso_kg temperatura proxima_visita creado_en]
          records.each do |r|
            csv << [
              r.id,
              r.patient.name,
              r.doctor.full_name,
              r.diagnosis,
              r.treatment,
              r.medications,
              r.notes,
              r.weight,
              r.temperature,
              r.next_visit_date,
              r.created_at.in_time_zone(tz).strftime("%Y-%m-%d %H:%M")
            ]
          end
        end
      end

      def org_field_change(field, (from, to))
        fmt = ->(v) { v.nil? || v == "" ? "—" : (v == true ? "sí" : v == false ? "no" : v.to_s) }
        "#{EDITABLE_FIELDS[field]}: #{fmt.(from)} → #{fmt.(to)}"
      end

      def load_organization
        @organization = ActsAsTenant.without_tenant { Organization.find_by(id: params[:id]) }
        render json: { error: "Organización no encontrada" }, status: :not_found unless @organization
      end

      def org_create_params
        params.require(:organization).permit(
          :name, :email, :phone, :address, :city, :country, :timezone, :clinic_type
        )
      end

      def org_summary_json(org)
        plan_config = PlanConfiguration.find_by(plan: org.plan)

        {
          id:                        org.id,
          name:                      org.name,
          slug:                      org.slug,
          email:                     org.email,
          phone:                     org.phone,
          city:                      org.city,
          country:                   org.country,
          clinic_type:               org.clinic_type,
          status:                    org.status,
          plan:                      org.plan,
          trial_ends_at:             org.trial_ends_at,
          trial_days_remaining:      org.trial_days_remaining,
          trial_expired:             org.trial_expired?,
          on_trial:                  org.trial?,
          expiring_soon:             org.expiring_soon?,
          suspended_at:              org.suspended_at,
          users_count:               org.users.count,
          doctors_count:             org.doctors.count,
          patients_count:            org.patients.count,
          appointments_count:        org.appointments.count,
          last_appointment_at:       org.appointments.maximum(:created_at),
          created_at:                org.created_at,
          registration_ip:           org.registration_ip,
          locked_price_monthly:      org.locked_price_monthly,
          locked_price_monthly_usd:  org.locked_price_monthly_usd,
          billing_currency:          org.billing_currency,
          billing_price:             org.billing_price({ org.plan.to_s => plan_config }, include_trial: true),
          plan_price_monthly:        plan_config&.price_monthly,
          plan_price_monthly_usd:    plan_config&.price_monthly_usd,
          has_custom_price:          org.locked_price_monthly.present? &&
                                       org.locked_price_monthly != plan_config&.price_monthly,
          max_doctors_override:      org.max_doctors_override,
          max_patients_override:     org.max_patients_override,
          effective_max_doctors:     org.effective_max_doctors,
          effective_max_patients:    org.effective_max_patients,
          salesperson_id:            org.salesperson_id,
          salesperson:               org.salesperson ? { id: org.salesperson.id, name: org.salesperson.name, commission_for_plan: org.salesperson.commission_for_plan(org.plan), commission_by_plan: org.salesperson.commission_by_plan } : nil
        }
      end

      def org_detail_json(org)
        org_summary_json(org).merge(
          phone:     org.phone,
          address:   org.address,
          city:      org.city,
          country:   org.country,
          timezone:  org.timezone,
          subdomain: org.subdomain,
          users:     org.users.order(:role, :first_name).map do |u|
            { id: u.id, full_name: u.full_name, email: u.email, role: u.role, status: u.status, last_login_ip: u.last_login_ip }
          end
        )
      end

      def license_log_json(log)
        {
          id:         log.id,
          changes:    log.change_data,
          notes:      log.notes,
          changed_by: log.changed_by&.full_name || "Sistema",
          created_at: log.created_at
        }
      end

      # expected está en la moneda de cobro del cliente; la diferencia sólo se
      # calcula si el pago se registró en esa misma moneda.
      def billing_history_json(record, expected, currency)
        {
          id:          record.id,
          period:      record.period.strftime("%Y-%m"),
          period_label: record.period.strftime("%B %Y"),
          amount_paid: record.amount_paid,
          currency:    record.currency,
          notes:       record.notes,
          recorded_at: record.recorded_at,
          recorded_by: record.recorded_by&.full_name,
          expected:          expected,
          expected_currency: currency,
          difference:        record.currency == currency ? (record.amount_paid.to_f - expected).round(2) : nil
        }
      end
    end
  end
end
