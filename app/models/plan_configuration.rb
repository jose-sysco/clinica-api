class PlanConfiguration < ApplicationRecord
  FEATURES = {
    # ── Core (todos los planes) ──────────────────────────────────────────────
    "appointments"     => { label: "Gestión de citas",            category: "core" },
    "medical_records"  => { label: "Expedientes médicos",         category: "core" },
    "notifications"    => { label: "Notificaciones internas",     category: "core" },
    # ── Basic+ ──────────────────────────────────────────────────────────────
    "reports"          => { label: "Reportes y estadísticas",     category: "core" },
    "public_booking"   => { label: "Reserva pública en línea",    category: "core" },
    "digital_admission"=> { label: "Admisión digital",            category: "core" },
    # ── Professional+ ───────────────────────────────────────────────────────
    "multi_doctor"     => { label: "Múltiples doctores",          category: "team" },
    "nps_surveys"      => { label: "Encuestas NPS post-cita",     category: "team" },
    "attachments"      => { label: "Adjuntos en expediente",      category: "team" },
    "prescriptions"    => { label: "Recetas electrónicas con QR", category: "team" },
    "multi_location"   => { label: "Multi-sede / sucursales",     category: "team" },
    # ── Enterprise ──────────────────────────────────────────────────────────
    "inventory"        => { label: "Inventario de productos",     category: "advanced" },
    "custom_branding"  => { label: "Marca personalizada",         category: "advanced" },
    "backup_export"    => { label: "Backup exportable",           category: "advanced" }
  }.freeze

  # Base del producto: siempre incluidas en todos los planes (no se pueden quitar).
  ALWAYS_ON = %w[appointments medical_records notifications].freeze

  PLAN_DEFAULTS = {
    "trial"        => %w[appointments medical_records notifications],
    "basic"        => %w[appointments medical_records notifications
                         reports public_booking digital_admission],
    "professional" => %w[appointments medical_records notifications
                         reports public_booking digital_admission
                         multi_doctor nps_surveys attachments prescriptions multi_location],
    "enterprise"   => FEATURES.keys
  }.freeze

  enum :plan, { trial: 0, basic: 1, professional: 2, enterprise: 3 }

  before_validation :ensure_always_on_features
  validate :only_known_features

  # Planes que incluyen una función (para consultas sobre muchas organizaciones).
  def self.plans_with(feature)
    plans.keys.select { |p| features_for(p).include?(feature.to_s) }
  end

  serialize :features, coder: JSON

  validates :plan,  presence: true, uniqueness: true
  validates :name,  presence: true

  def self.features_for(plan_key)
    config = ActsAsTenant.without_tenant { find_by(plan: plan_key) }
    config&.features || PLAN_DEFAULTS[plan_key.to_s] || []
  end

  private

  def ensure_always_on_features
    self.features = (Array(features) | ALWAYS_ON) if will_save_change_to_features? || new_record?
  end

  def only_known_features
    unknown = Array(features) - FEATURES.keys
    errors.add(:features, "desconocidas: #{unknown.join(', ')}") if unknown.any?
  end
end
