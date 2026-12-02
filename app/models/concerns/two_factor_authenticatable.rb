# MFA por TOTP (RFC 6238): códigos de 6 dígitos cada 30 s, compatibles con
# Google Authenticator, Microsoft Authenticator, 1Password, etc. Sin costo.
module TwoFactorAuthenticatable
  extend ActiveSupport::Concern

  ISSUER            = "Agendia".freeze
  BACKUP_CODE_COUNT = 10
  DRIFT_SECONDS     = 30 # tolera ±1 intervalo por desfase de reloj

  included do
    encrypts :otp_secret
  end

  def otp_enabled?
    otp_enabled_at.present? && otp_secret.present?
  end

  # Prepara (sin activar) el secreto y devuelve la URI otpauth:// para el QR.
  # Si ya hay uno pendiente de activar se reutiliza (recargar la página o una
  # petición duplicada no invalida el QR que el usuario ya escaneó).
  def prepare_otp!
    return otp_provisioning_uri if otp_secret.present? && !otp_enabled?

    update!(otp_secret: ROTP::Base32.random, otp_enabled_at: nil, otp_last_used_step: nil)
    otp_provisioning_uri
  end

  def otp_provisioning_uri
    ROTP::TOTP.new(otp_secret, issuer: ISSUER).provisioning_uri(email)
  end

  # Activa MFA si el código es válido; devuelve los códigos de respaldo en claro
  # (sólo se muestran una vez) o nil si el código es inválido.
  def enable_otp!(code)
    return nil if otp_secret.blank? || otp_enabled?
    return nil unless consume_totp(code)

    update!(otp_enabled_at: Time.current)
    regenerate_backup_codes!
  end

  # Reemplaza los códigos de respaldo y devuelve los nuevos en claro (se
  # muestran una sola vez; sólo se guarda su HMAC).
  def regenerate_backup_codes!
    codes = Array.new(BACKUP_CODE_COUNT) { SecureRandom.alphanumeric(10).downcase.scan(/.{5}/).join("-") }
    update!(otp_backup_code_digests: codes.map { |c| digest_backup(c) })
    codes
  end

  def disable_otp!
    update!(otp_secret: nil, otp_enabled_at: nil, otp_last_used_step: nil, otp_backup_code_digests: [])
  end

  # Verifica un código TOTP o, si no lo es, un código de respaldo (de un solo uso).
  # Devuelve :totp, :backup_code o nil.
  def verify_second_factor(code)
    return nil unless otp_enabled?
    normalized = code.to_s.strip.downcase

    return :totp if normalized.match?(/\A\d{6}\z/) && consume_totp(normalized)
    return :backup_code if consume_backup_code(normalized)

    nil
  end

  def backup_codes_remaining
    otp_backup_code_digests.size
  end

  private

  # Acepta cada código una sola vez (evita reutilizar un código interceptado).
  def consume_totp(code)
    totp = ROTP::TOTP.new(otp_secret, issuer: ISSUER)
    timestamp = totp.verify(code.to_s.strip, drift_behind: DRIFT_SECONDS, drift_ahead: DRIFT_SECONDS,
                                             after: otp_last_used_step && (otp_last_used_step * totp.interval))
    return false unless timestamp

    update_column(:otp_last_used_step, timestamp / totp.interval)
    true
  end

  def consume_backup_code(code)
    digest = digest_backup(code)
    remaining = otp_backup_code_digests.reject { |d| ActiveSupport::SecurityUtils.secure_compare(d, digest) }
    return false if remaining.size == otp_backup_code_digests.size

    update_column(:otp_backup_code_digests, remaining)
    true
  end

  def digest_backup(code)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key("agendia/otp_backup", 32), code.to_s)
  end
end
