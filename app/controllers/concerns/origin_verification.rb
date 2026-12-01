# Protección CSRF para peticiones autenticadas con cookies: toda petición que
# modifica datos debe venir de un origen de confianza (portal o backoffice).
# Las peticiones con "Authorization: Bearer" no la necesitan (un sitio ajeno
# no puede poner ese header sin pasar por CORS).
module OriginVerification
  extend ActiveSupport::Concern

  SAFE_METHODS = %w[GET HEAD OPTIONS].freeze

  private

  def verify_trusted_origin!
    return if SAFE_METHODS.include?(request.request_method)
    return unless auth_via_cookie?
    return if trusted_origin?(request_origin)

    Rails.logger.warn("[CSRF] Origin rechazado: #{request_origin.inspect} #{request.request_method} #{request.path}")
    render json: { error: "Origen no permitido", code: "invalid_origin" }, status: :forbidden
  end

  # Para endpoints sin sesión (login): si el navegador declara un Origin, debe
  # ser de confianza (evita "login CSRF"). Clientes sin navegador no lo envían.
  def reject_untrusted_browser_origin!
    origin = request.headers["Origin"].presence
    return if origin.nil? || trusted_origin?(origin)

    render json: { error: "Origen no permitido", code: "invalid_origin" }, status: :forbidden
  end

  def request_origin
    origin = request.headers["Origin"].presence
    return origin if origin && origin != "null"

    referer = request.headers["Referer"].presence
    return nil unless referer
    uri = URI.parse(referer)
    "#{uri.scheme}://#{uri.host}#{":#{uri.port}" if uri.port && ![ 80, 443 ].include?(uri.port)}"
  rescue URI::InvalidURIError
    nil
  end

  def trusted_origin?(origin)
    return false if origin.blank?
    Rails.application.config.x.allowed_origins.any? do |allowed|
      allowed.is_a?(Regexp) ? allowed.match?(origin) : ActiveSupport::SecurityUtils.secure_compare(allowed, origin)
    end
  end
end
