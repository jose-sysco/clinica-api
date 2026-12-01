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

  # Cada cookie sólo viaja a la parte de la API que la usa.
  NAMES = {
    tenant:     { access: "agendia_at",    refresh: "agendia_rt",
                  access_path: "/api",            refresh_path: "/api/v1/auth" },
    superadmin: { access: "agendia_sa_at", refresh: "agendia_sa_rt",
                  access_path: "/api/superadmin", refresh_path: "/api/superadmin/auth" }
  }.freeze

  REFRESH_TTL = 30.days

  included do
    include ActionController::Cookies
  end

  private

  def set_auth_cookies(scope:, access_token:, refresh_token: nil, access_ttl: AccessToken::DEFAULT_TTL,
                       refresh_expires_at: REFRESH_TTL.from_now)
    names = NAMES[scope]
    cookies[names[:access]] = cookie_options(expires: access_ttl.from_now, path: names[:access_path])
                                .merge(value: access_token)
    return unless refresh_token

    cookies[names[:refresh]] = cookie_options(expires: refresh_expires_at, path: names[:refresh_path])
                                 .merge(value: refresh_token)
  end

  def clear_auth_cookies(scope:)
    names = NAMES[scope]
    cookies.delete(names[:access],  cookie_options(path: names[:access_path]).slice(:path, :same_site, :secure))
    cookies.delete(names[:refresh], cookie_options(path: names[:refresh_path]).slice(:path, :same_site, :secure))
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
