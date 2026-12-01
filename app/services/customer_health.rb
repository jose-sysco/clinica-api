# Indicador de salud del cliente (0-100) para el backoffice.
#
# Combina (con datos que ya existen en la base):
#   Actividad reciente (40) — días desde el último uso de cualquier usuario
#   Uso del producto   (30) — citas creadas en 30 días y su tendencia vs. los 30 anteriores
#   Adopción del equipo(20) — usuarios activos en 30 días / usuarios activos totales
#   Pagos al día       (10) — pago registrado del mes en curso (o en prueba vigente)
#
# Se calcula por lote para todas las organizaciones con pocas consultas.
class CustomerHealth
  LEVELS = { healthy: 70, attention: 40 }.freeze

  Result = Struct.new(:score, :level, :last_activity_at, :appointments_30d, :appointments_prev_30d,
                      :active_users_30d, :users_total, :paid_current_month, :breakdown, keyword_init: true) do
    def as_json(*)
      to_h
    end
  end

  def self.for(organizations, now: Time.current)
    new(organizations, now: now).compute
  end

  def initialize(organizations, now: Time.current)
    @orgs = organizations.to_a
    @ids  = @orgs.map(&:id)
    @now  = now
  end

  def compute
    return {} if @ids.empty?

    ActsAsTenant.without_tenant do
      last_seen   = User.where(organization_id: @ids).group(:organization_id).maximum(:last_seen_at)
      last_login  = User.where(organization_id: @ids).group(:organization_id).maximum(:last_login_at)
      last_appt   = Appointment.where(organization_id: @ids).group(:organization_id).maximum(:created_at)
      appts_30    = Appointment.where(organization_id: @ids, created_at: 30.days.ago(@now)..@now).group(:organization_id).count
      appts_prev  = Appointment.where(organization_id: @ids, created_at: 60.days.ago(@now)...30.days.ago(@now)).group(:organization_id).count
      users_total = User.where(organization_id: @ids, status: :active).where.not(role: :patient).group(:organization_id).count
      users_30    = User.where(organization_id: @ids, status: :active).where("last_seen_at >= ?", 30.days.ago(@now)).group(:organization_id).count
      paid_now    = BillingRecord.where(organization_id: @ids, period: @now.to_date.beginning_of_month).distinct.pluck(:organization_id).to_set

      @orgs.index_by(&:id).transform_values do |org|
        last_activity = [ last_seen[org.id], last_login[org.id], last_appt[org.id] ].compact.max
        build(org, last_activity, appts_30[org.id].to_i, appts_prev[org.id].to_i,
              users_30[org.id].to_i, users_total[org.id].to_i, paid_now.include?(org.id))
      end
    end
  end

  private

  def build(org, last_activity, appts, appts_prev, users_active, users_total, paid)
    days = last_activity ? ((@now - last_activity) / 1.day).floor : nil

    recency = case days
              when nil then 0
              when 0..2 then 40
              when 3..7 then 30
              when 8..14 then 15
              when 15..30 then 5
              else 0
              end

    usage = if appts.zero?
              0
            else
              trend = appts_prev.zero? ? 1.0 : (appts.to_f / appts_prev).clamp(0.0, 1.5) / 1.5
              (15 + 15 * trend).round
            end

    adoption = users_total.zero? ? 0 : ((users_active.to_f / users_total).clamp(0.0, 1.0) * 20).round
    billing  = org.trial? || paid ? 10 : 0

    score = recency + usage + adoption + billing
    level = if score >= LEVELS[:healthy] then "healthy"
            elsif score >= LEVELS[:attention] then "attention"
            else "risk"
            end

    Result.new(
      score: score, level: level, last_activity_at: last_activity,
      appointments_30d: appts, appointments_prev_30d: appts_prev,
      active_users_30d: users_active, users_total: users_total, paid_current_month: paid,
      breakdown: { recency: recency, usage: usage, adoption: adoption, billing: billing, days_since_activity: days }
    )
  end
end
