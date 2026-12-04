# == Schema Information
#
# Table name: organizations
#
#  id             :bigint           not null, primary key
#  name           :string           not null
#  slug           :string           not null
#  subdomain      :string           not null
#  email          :string           not null
#  phone          :string
#  address        :string
#  city           :string
#  country        :string
#  timezone       :string           default("America/Guatemala"), not null
#  logo           :string
#  clinic_type    :integer          default("veterinary"), not null
#  status         :integer          default("active"), not null
#  plan           :integer          default("trial"), not null
#  trial_ends_at  :datetime
#  suspended_at   :datetime
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#
class Organization < ApplicationRecord
  # Organizaciones internas de la plataforma: las únicas donde puede existir
  # el rol superadmin.
  PLATFORM_SLUGS = %w[sistema-superadmin clinicaportal-admin].freeze

  def platform?
    PLATFORM_SLUGS.include?(slug)
  end

  # Clientes reales (excluye las organizaciones internas de la plataforma)
  scope :customers, -> { where.not(slug: PLATFORM_SLUGS) }

  has_many :customer_notes, dependent: :destroy
  has_many :login_events,   dependent: :delete_all

  # ¿Se le cobra este mes (Date, primer día del mes)? Sólo desde el inicio de
  # cobro (no los meses en que no existía o estaba en prueba), nunca en
  # prueba/inactivo, y si está suspendido sólo hasta el mes de suspensión.
  def billable_period?(period)
    return false if trial? || inactive? || billing_starts_on.nil?
    return false if period < billing_starts_on.beginning_of_month
    return false if suspended? && suspended_at && period > suspended_at.to_date.beginning_of_month

    true
  end

  BILLING_CURRENCIES = %w[GTQ USD].freeze

  def usd_billing?
    billing_currency == "USD"
  end

  # Precio mensual vigente en GTQ: precio pactado o el del plan. Se usa en
  # reportes y MRR (que todavía suman en quetzales).
  def monthly_price(plan_configs = nil)
    return 0.0 if trial?
    config = plan_configs ? plan_configs[plan.to_s] : PlanConfiguration.find_by(plan: plan)
    (locked_price_monthly.presence || config&.price_monthly).to_f
  end

  # Precio que paga el cliente, en su moneda de cobro (billing_currency):
  # el pactado en esa moneda o, si no hay, el del catálogo del plan.
  # Con include_trial: true devuelve el precio aunque esté en prueba
  # (lo que verá el cliente en su perfil).
  def billing_price(plan_configs = nil, include_trial: false)
    return 0.0 if trial? && !include_trial
    config = plan_configs ? plan_configs[plan.to_s] : PlanConfiguration.find_by(plan: plan)
    if usd_billing?
      (locked_price_monthly_usd.presence || config&.price_monthly_usd).to_f
    else
      (locked_price_monthly.presence || config&.price_monthly).to_f
    end
  end

  # Logo upload
  has_one_attached :logo_file

  belongs_to :salesperson, optional: true

  # Multitenant
  has_many :users,           dependent: :destroy
  has_many :locations,       dependent: :destroy
  has_many :doctors,         dependent: :destroy
  has_many :schedules,       dependent: :destroy
  has_many :schedule_blocks, dependent: :destroy
  has_many :owners,          dependent: :destroy
  has_many :patients,        dependent: :destroy
  has_many :appointments,    dependent: :destroy
  has_many :notifications,        dependent: :destroy
  has_many :license_change_logs,  dependent: :destroy

  scope :bookable, -> { where(status: :active, listed: true).where.not(plan: :trial) }

  # Enums
  enum :clinic_type, { veterinary: 0, pediatric: 1, general: 2, dental: 3, psychology: 4, physiotherapy: 5, nutrition: 6, beauty: 7, coaching: 8, legal: 9, fitness: 10 }
  enum :status,      { active: 0, inactive: 1, suspended: 2 }
  enum :plan,        { trial: 0, basic: 1, professional: 2, enterprise: 3 }

  # Validaciones
  validates :name,       presence: true
  validates :slug,       presence: true, uniqueness: true, format: { with: /\A[a-z0-9\-]+\z/, message: "solo letras minúsculas, números y guiones" }
  validates :subdomain,  presence: true, uniqueness: true
  # Los slugs de plataforma no se pueden registrar como clínica (sólo los crea
  # el seed de producción / la consola).
  validate  :platform_slug_reserved, on: :create
  validates :email,      presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :clinic_type, presence: true
  validates :status,      presence: true
  validates :timezone,    presence: true
  validates :billing_currency, inclusion: { in: BILLING_CURRENCIES, message: "debe ser GTQ o USD" }
  validate  :usd_price_defined, if: -> { usd_billing? && (will_save_change_to_billing_currency? || will_save_change_to_locked_price_monthly_usd?) }

  # Callbacks
  before_validation :generate_slug,      if: -> { slug.blank? && name.present? }
  before_validation :generate_subdomain, if: -> { subdomain.blank? && name.present? }
  before_create     :set_trial_period
  before_create     :lock_plan_price

  TRIAL_APPOINTMENTS_LIMIT = 30

  # --- Helpers de licencia ---

  def trial_appointments_used
    ActsAsTenant.with_tenant(self) { Appointment.where.not(status: :cancelled).count }
  end

  def trial_appointments_remaining
    [ TRIAL_APPOINTMENTS_LIMIT - trial_appointments_used, 0 ].max
  end

  def trial_appointments_limit_reached?
    trial? && trial_appointments_used >= TRIAL_APPOINTMENTS_LIMIT
  end

  def expiring_soon?(days = 7)
    trial? && trial_ends_at.present? && trial_ends_at.between?(Time.current, days.days.from_now)
  end

  def trial_expired?
    trial? && trial_ends_at.present? && trial_ends_at < Time.current
  end

  def trial_days_remaining
    return 0 unless trial? && trial_ends_at.present?
    days = ((trial_ends_at - Time.current) / 1.day).ceil
    [ days, 0 ].max
  end

  # Funciones del plan, más/menos las excepciones de este cliente
  # (feature_overrides, configurables en la ficha del backoffice). Las funciones
  # base nunca se quitan y una excepción con fecha "until" vencida se ignora.
  def enabled_features
    features = PlanConfiguration.features_for(plan).dup
    active_feature_overrides.each do |key, override|
      if override["enabled"]
        features |= [ key ]
      elsif !PlanConfiguration::ALWAYS_ON.include?(key)
        features -= [ key ]
      end
    end
    features
  end

  # Estado de cada función para este cliente: lo que da el plan, la excepción
  # (si existe) y el resultado final. Lo usa la ficha del backoffice.
  def feature_matrix
    plan_features = PlanConfiguration.features_for(plan)
    active        = active_feature_overrides
    enabled       = enabled_features
    PlanConfiguration::FEATURES.map do |key, meta|
      override = (feature_overrides || {})[key]
      { key: key, label: meta[:label], category: meta[:category],
        always_on: PlanConfiguration::ALWAYS_ON.include?(key),
        in_plan: plan_features.include?(key), enabled: enabled.include?(key),
        override: override.is_a?(Hash) ? override.merge("active" => active.key?(key)) : nil }
    end
  end

  def active_feature_overrides
    (feature_overrides || {}).select do |key, override|
      next false unless PlanConfiguration::FEATURES.key?(key) && override.is_a?(Hash)

      override["until"].blank? || Date.parse(override["until"].to_s) >= Date.current
    rescue Date::Error
      false
    end
  end

  # ¿La licencia actual incluye esta función? (lo que se configura en /planes)
  def feature?(key)
    enabled_features.include?(key.to_s)
  end

  def effective_max_doctors
    max_doctors_override || PlanConfiguration.find_by(plan: plan)&.max_doctors
  end

  def effective_max_patients
    max_patients_override || PlanConfiguration.find_by(plan: plan)&.max_patients
  end

  def license_active?
    return false if suspended?
    return false if trial_expired?
    true
  end

  private

  def set_trial_period
    # La org de administración del sistema nunca tiene trial
    return if platform?
    self.trial_ends_at = 15.days.from_now
    self.plan = :trial
  end

  def generate_slug
    self.slug = name
      .unicode_normalize(:nfd)
      .gsub(/\p{Mn}/, "")
      .downcase
      .gsub(/[^a-z0-9\s\-]/, "")
      .gsub(/\s+/, "-")
      .gsub(/-+/, "-")
      .strip
  end

  def generate_subdomain
    self.subdomain = slug
  end

  # Fija el precio vigente del plan al momento del registro.
  # Clientes existentes conservan su precio aunque el plan cambie
  # de precio en el futuro.
  def lock_plan_price
    config = PlanConfiguration.find_by(plan: plan)
    return unless config

    self.locked_price_monthly     = config.price_monthly
    self.locked_price_monthly_usd = config.price_monthly_usd
  end

  # Un cliente que paga en dólares necesita su precio pactado en USD.
  def usd_price_defined
    return if locked_price_monthly_usd.to_f.positive?

    errors.add(:base, "Para cobrar en USD define el precio pactado en USD")
  end

  def platform_slug_reserved
    return unless PLATFORM_SLUGS.include?(slug) || PLATFORM_SLUGS.include?(subdomain)
    errors.add(:base, "Ese nombre no está disponible") unless @allow_platform_slug
  end

  public

  # Sólo para seeds/consola: permite crear la organización de plataforma.
  def allow_platform_slug!
    @allow_platform_slug = true
    self
  end
end
