# Emisión y verificación de access tokens (JWT HS256).
#
# Claims: sub (user id), org (organization id), jti, exp y, opcionalmente,
#   scope: "superadmin" — sesión del backoffice
#   mfa:   true         — la sesión superadmin pasó el segundo factor
#   imp:   <user id>    — token de "entrar como cliente" emitido por ese superadmin
#   imp_log: <id>       — AuditLog que originó la sesión de suplantación
module AccessToken
  ALGORITHM   = "HS256".freeze
  DEFAULT_TTL = 1.hour

  module_function

  def issue(user, ttl: DEFAULT_TTL, **claims)
    payload = {
      sub: user.id.to_s,
      org: user.organization_id,
      jti: SecureRandom.uuid,
      exp: ttl.from_now.to_i
    }.merge(claims.compact)
    JWT.encode(payload, secret, ALGORITHM)
  end

  # Devuelve el payload (Hash con claves string) o nil si es inválido,
  # expiró o fue revocado.
  def decode(token)
    return nil if token.blank?
    payload = JWT.decode(token, secret, true, algorithm: ALGORITHM).first
    return nil if JwtDenylist.exists?(jti: payload["jti"])
    payload
  rescue JWT::DecodeError
    nil
  end

  def revoke(payload)
    return if payload.blank? || payload["jti"].blank?
    JwtDenylist.find_or_create_by!(jti: payload["jti"]) { |d| d.exp = Time.at(payload["exp"].to_i) }
  end

  def secret
    Rails.application.config.x.jwt_secret
  end
end
