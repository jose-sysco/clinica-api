# Cada correo que intenta enviar el sistema (ver ApplicationMailer#log_delivery).
# Sirve al equipo de soporte para responder "no me llegó el correo".
class EmailLog < ApplicationRecord
  belongs_to :organization, optional: true
  belongs_to :user, optional: true

  enum :status, { sent: 0, failed: 1 }

  scope :recent, -> { order(created_at: :desc) }

  MAILER_LABELS = {
    "AppointmentMailer#confirmation"   => "Confirmación de cita",
    "AppointmentMailer#reminder"       => "Recordatorio de cita",
    "AppointmentMailer#cancellation"   => "Cancelación de cita",
    "BookingMailer#request_received"   => "Solicitud de cita recibida",
    "BookingMailer#new_request"        => "Nueva solicitud de cita (clínica)",
    "NpsMailer#survey"                 => "Encuesta de satisfacción",
    "PasswordMailer#reset_password"    => "Restablecer contraseña",
    "UserMailer#verification_instructions" => "Verificación de correo"
  }.freeze

  def label
    MAILER_LABELS.fetch("#{mailer}##{action}", "#{mailer}##{action}")
  end

  # Llamado desde ApplicationMailer. Nunca debe romper el envío.
  def self.record!(message:, mailer:, action:, status:, error: nil)
    recipients = Array(message.to).compact
    return if recipients.empty?

    ActsAsTenant.without_tenant do
      users = User.where(email: recipients.map(&:downcase)).index_by(&:email)
      tenant = ActsAsTenant.current_tenant
      recipients.each do |to|
        user = users[to.downcase]
        create!(
          to:                  to.first(255),
          subject:             message.subject.to_s.first(255),
          mailer:              mailer,
          action:              action,
          status:              status,
          error:               error&.first(255),
          provider_message_id: message.header["X-Resend-Id"]&.value || message.message_id,
          organization_id:     tenant&.id || user&.organization_id,
          user_id:             user&.id
        )
      end
    end
  rescue StandardError => e
    Rails.logger.error("[EmailLog] no se pudo registrar el correo: #{e.class}: #{e.message}")
  end
end
