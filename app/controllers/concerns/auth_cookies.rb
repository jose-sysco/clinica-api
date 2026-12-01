# Cookies httpOnly de sesión. JavaScript del navegador no puede leerlas, así
# que un XSS no puede robar tokens.
#
# Dos ámbitos separados para que una sesión de clínica y una del backoffice
# no se pisen (y para "entrar como cliente" sin perder la del superadmin):
#   :tenant     -> portal de clínicas  (agendia_at / agendia_rt)
#   :superadmin -> backoffice          (agendia_sa_at / agendia_sa_rt)
#
# SameSite=Strict + verificación de Origin (OriginVerification) protegen
# contra CSRF. El portal y el backoffice deben servirse desde subdominios de
# sysco.com.gt (mismo "site" que la API) para que el navegador envíe cookies
# Strict.
module AuthCookies
  extend ActiveSupport::Concern

  NAMES = {
    tenant:     { access: "agendia_at",    refresh: "agendia_rt" },
    superadmin: { access: "agendia_sa_at", refresh: "agendia_sa_rt" }
  }.freeze

  REFRESH_TTL = 30.days

  included do
    include ActionController::Cookies
  end

  private

  def set_auth_cookies(scope:, access_token:, refresh_token: nil, access_ttl: AccessToken::DEFAULT_TTL)
    cookies[NAMES[scope][:access]] = cookie_options(expires: access_ttl.from_now).merge(value: access_token)
    if refresh_token
      cookies[NAMES[scope][:refresh]] = cookie_options(expires: REFRESH_TTL.from_now, path: "/api").merge(value: refresh_token)
    end
  end

  def clear_auth_cookies(scope:)
    cookies.delete(NAMES[scope][:access],  cookie_options.slice(:path, :same_site, :secure))
    cookies.delete(NAMES[scope][:refresh], cookie_options(path: "/api").slice(:path, :same_site, :secure))
  end

  # Token desde "Authorization: Bearer" (clientes API / tests) o desde la cookie.
  def access_token_from_request(scope)
    header = request.headers["Authorization"].to_s
    if header.start_with?("Bearer ")
      @auth_via_cookie = false
      header.delete_prefix("Bearer ").strip.presence
    else
      @auth_via_cookie = true
      cookies[NAMES[scope][:access]].presence
    end
  end

  def refresh_token_from_request(scope)
    if params[:refresh_token].present?
      [ params[:refresh_token], :body ]
    else
      [ cookies[NAMES[scope][:refresh]].presence, :cookie ]
    end
  end

  # El cliente nuevo (portal/backoffice) envía "X-Auth-Mode: cookie" y no
  # recibe tokens en el JSON. Los clientes antiguos siguen recibiéndolos
  # mientras dura la transición.
  def cookie_auth_mode?
    request.headers["X-Auth-Mode"] == "cookie"
  end

  def auth_via_cookie?
    @auth_via_cookie == true
  end

  def cookie_options(expires: nil, path: "/")
    {
      httponly:  true,
      secure:    Rails.env.production?,
      same_site: :strict,
      path:      path,
      expires:   expires
    }.compact
  end
end
