# Llaves de Active Record Encryption (cifrado de columnas sensibles como
# users.otp_secret).
#
# Si existen en credentials (active_record_encryption.*) se usan esas; si no,
# se derivan de secret_key_base para no requerir variables nuevas en Render.
# IMPORTANTE: si secret_key_base cambia, los secretos MFA cifrados dejan de
# poder leerse y los superadmins deberán usar un código de respaldo o que otro
# owner les reinicie el MFA.
creds = Rails.application.credentials.active_record_encryption

keys =
  if creds.present?
    creds.to_h.slice(:primary_key, :deterministic_key, :key_derivation_salt)
  else
    gen = Rails.application.key_generator
    {
      primary_key:         gen.generate_key("agendia/ar_encryption/primary", 32).unpack1("H*"),
      deterministic_key:   gen.generate_key("agendia/ar_encryption/deterministic", 32).unpack1("H*"),
      key_derivation_salt: gen.generate_key("agendia/ar_encryption/salt", 32).unpack1("H*")
    }
  end

ActiveRecord::Encryption.configure(**keys)
