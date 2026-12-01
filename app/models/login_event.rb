class LoginEvent < ApplicationRecord
  belongs_to :user,         optional: true
  belongs_to :organization, optional: true

  scope :successful, -> { where(success: true) }
  scope :failed,     -> { where(success: false) }

  def self.record!(request:, success:, email:, user: nil, organization: nil, failure_reason: nil)
    ActsAsTenant.without_tenant do
      create!(
        user_id:         user&.id,
        organization_id: organization&.id || user&.organization_id,
        email:           email.to_s.downcase.first(255),
        success:         success,
        failure_reason:  failure_reason,
        ip:              request.headers["CF-Connecting-IP"] || request.remote_ip,
        user_agent:      request.user_agent.to_s.first(255).presence
      )
    end
  rescue => e
    # Registrar actividad nunca debe impedir un login
    Rails.logger.error("[LoginEvent] #{e.class}: #{e.message}")
  end
end
