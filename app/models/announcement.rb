# Aviso publicado por el equipo Agendia dentro del portal de las clínicas
# (mantenimientos, novedades). Puede ir a todas las clínicas, a ciertos planes
# o a clínicas concretas, y tiene una ventana de publicación.
class Announcement < ApplicationRecord
  belongs_to :created_by, class_name: "User", optional: true

  enum :level, { info: 0, warning: 1, critical: 2 }, validate: true

  validates :title, presence: true, length: { maximum: 140 }
  validates :body, length: { maximum: 2000 }
  validates :starts_at, presence: true
  validate  :ends_after_start
  validate  :valid_targets

  before_validation { self.target_plans = Array(target_plans).compact_blank.map(&:to_s).uniq }
  before_validation { self.organization_ids = Array(organization_ids).compact_blank.map(&:to_i).uniq }

  scope :current, -> { where("starts_at <= ?", Time.current).where("ends_at IS NULL OR ends_at > ?", Time.current) }

  # Avisos vigentes que aplican a una clínica.
  def self.for_organization(org)
    current
      .where("cardinality(target_plans) = 0 OR ? = ANY(target_plans)", org.plan.to_s)
      .where("cardinality(organization_ids) = 0 OR ? = ANY(organization_ids)", org.id)
      .order(level: :desc, starts_at: :desc)
  end

  def state
    return "scheduled" if starts_at > Time.current
    return "ended" if ends_at.present? && ends_at <= Time.current

    "active"
  end

  private

  def ends_after_start
    return if ends_at.blank? || starts_at.blank?

    errors.add(:ends_at, "debe ser posterior al inicio") if ends_at <= starts_at
  end

  def valid_targets
    unknown = target_plans - Organization.plans.keys
    errors.add(:target_plans, "contiene planes desconocidos: #{unknown.join(', ')}") if unknown.any?
  end
end
