# Registro inmutable de acciones sensibles de la plataforma.
class AuditLog < ApplicationRecord
  belongs_to :actor,        class_name: "User",         optional: true
  belongs_to :organization, optional: true
  belongs_to :auditable,    polymorphic: true,          optional: true

  validates :action, presence: true

  scope :recent, -> { order(created_at: :desc) }

  def readonly?
    persisted?
  end

  # AuditLog.record!(action: "impersonate.start", actor: user, request: request, ...)
  def self.record!(action:, actor: nil, request: nil, organization: nil, auditable: nil, reason: nil, metadata: {})
    ActsAsTenant.without_tenant do
      create!(
        action:          action,
        actor_id:        actor&.id,
        actor_email:     actor&.email,
        organization_id: organization&.id,
        auditable_type:  auditable&.class&.name,
        auditable_id:    auditable&.id,
        reason:          reason.presence,
        ip:              request && (request.headers["CF-Connecting-IP"] || request.remote_ip),
        user_agent:      request&.user_agent.to_s.first(255).presence,
        metadata:        metadata
      )
    end
  end
end
