class RefreshToken < ApplicationRecord
  belongs_to :user

  # ── Generation ──────────────────────────────────────────────────────────────

  # Returns [raw_token_string, RefreshToken record]
  # raw_token is what gets sent to the client; we only store the digest.
  def self.generate_for(user, expires_at: 30.days.from_now)
    raw   = SecureRandom.urlsafe_base64(48)
    digest = Digest::SHA256.hexdigest(raw)

    record = create!(
      user:         user,
      token_digest: digest,
      expires_at:   expires_at
    )

    [ raw, record ]
  end

  # ── Lookup ───────────────────────────────────────────────────────────────────

  def self.find_valid(raw)
    return nil if raw.blank?
    digest = Digest::SHA256.hexdigest(raw)
    token  = find_by(token_digest: digest)
    return nil unless token
    return nil if token.revoked?
    return nil if token.expired?
    token
  end

  # Busca por el token en claro sin filtrar (incluye revocados/expirados).
  def self.lookup(raw)
    return nil if raw.blank?
    find_by(token_digest: Digest::SHA256.hexdigest(raw))
  end

  # Revoca todas las sesiones vigentes del usuario (logout global, robo de
  # token detectado, cambio de contraseña, activación de MFA).
  def self.revoke_all_for(user, except: nil)
    scope = where(user_id: user.id, revoked_at: nil)
    scope = scope.where.not(id: except.id) if except
    scope.update_all(revoked_at: Time.current)
  end

  # ── Lifecycle ─────────────────────────────────────────────────────────────────

  def revoke!
    update!(revoked_at: Time.current)
  end

  def revoked?
    revoked_at.present?
  end

  def expired?
    expires_at < Time.current
  end
end
