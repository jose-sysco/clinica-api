class ApplicationMailer < ActionMailer::Base
  default from: ENV.fetch("MAILER_FROM", "no-reply@clinicaportal.com")
  layout "mailer"

  # Historial de correos para soporte (backoffice → Correos): registra cada
  # envío, exitoso o fallido, sin alterar el comportamiento del envío.
  around_deliver :log_delivery

  private

  def log_delivery
    yield
    EmailLog.record!(message: message, mailer: self.class.name, action: action_name, status: :sent)
  rescue StandardError => e
    EmailLog.record!(message: message, mailer: self.class.name, action: action_name, status: :failed,
                     error: "#{e.class}: #{e.message}")
    raise
  end
end
