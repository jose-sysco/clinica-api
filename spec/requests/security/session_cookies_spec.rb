require "rails_helper"

# Sesiones del portal con cookies httpOnly, CSRF y ciclo de vida de tokens.
RSpec.describe "Sesión con cookies httpOnly", type: :request do
  let!(:org)  { create(:organization, :basic) }
  let!(:user) { create(:user, organization: org, email_verified_at: Time.current) }

  def sign_in_with_cookies
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "Password123!" } }.to_json,
                                 headers: cookie_headers(org)
  end

  it "en modo cookie no devuelve tokens en el JSON y emite cookies httpOnly" do
    sign_in_with_cookies

    expect(response).to have_http_status(:ok)
    expect(json).not_to include("token", "refresh_token")
    set_cookie = Array(response.headers["Set-Cookie"]).join("\n")
    expect(set_cookie).to match(/agendia_at=.*httponly/i)
    expect(set_cookie).to match(/agendia_rt=.*path=\/api\/v1\/auth/i)
    expect(set_cookie).to match(/samesite=strict/i)
  end

  it "los clientes antiguos (sin X-Auth-Mode) siguen recibiendo tokens" do
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "Password123!" } }.to_json,
                                 headers: json_headers(org)
    expect(json).to include("token", "refresh_token")
  end

  it "autentica lecturas con la cookie" do
    sign_in_with_cookies
    get "/api/v1/me", headers: cookie_headers(org, origin: nil)

    expect(response).to have_http_status(:ok)
    expect(json["email"]).to eq(user.email)
    expect(json["impersonation"]).to be_nil
  end

  it "rechaza escrituras con cookie desde un origen no confiable (CSRF)" do
    sign_in_with_cookies
    patch "/api/v1/me", params: { user: { first_name: "Hack" } }.to_json,
                        headers: cookie_headers(org, origin: "https://evil.example")

    expect(response).to have_http_status(:forbidden)
    expect(user.reload.first_name).not_to eq("Hack")
  end

  it "rechaza escrituras con cookie sin Origin ni Referer" do
    sign_in_with_cookies
    patch "/api/v1/me", params: { user: { first_name: "Hack" } }.to_json, headers: cookie_headers(org, origin: nil)
    expect(response).to have_http_status(:forbidden)
  end

  it "permite escrituras con cookie desde el portal" do
    sign_in_with_cookies
    patch "/api/v1/me", params: { user: { first_name: "Nuevo" } }.to_json, headers: cookie_headers(org)
    expect(response).to have_http_status(:ok)
    expect(user.reload.first_name).to eq("Nuevo")
  end

  it "rechaza el login desde un origen de navegador no confiable (login CSRF)" do
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "Password123!" } }.to_json,
                                 headers: cookie_headers(org, origin: "https://evil.example")
    expect(response).to have_http_status(:forbidden)
  end

  it "renueva la sesión con la cookie de refresh y la rota" do
    sign_in_with_cookies
    post "/api/v1/auth/refresh", headers: cookie_headers(org)

    expect(response).to have_http_status(:ok)
    expect(json).not_to include("token", "refresh_token")
    expect(RefreshToken.where(user: user, revoked_at: nil).count).to eq(1)
  end

  it "si se reutiliza un refresh token ya rotado, revoca todas las sesiones" do
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "Password123!" } }.to_json,
                                 headers: json_headers(org)
    stolen = json["refresh_token"]
    post "/api/v1/auth/refresh", params: { refresh_token: stolen }.to_json, headers: json_headers(org)
    expect(response).to have_http_status(:ok)

    post "/api/v1/auth/refresh", params: { refresh_token: stolen }.to_json, headers: json_headers(org)
    expect(response).to have_http_status(:unauthorized)
    expect(RefreshToken.where(user: user, revoked_at: nil)).to be_empty
  end

  it "un usuario desactivado no puede renovar ni usar su sesión" do
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "Password123!" } }.to_json,
                                 headers: json_headers(org)
    token, refresh = json.values_at("token", "refresh_token")
    user.update_column(:status, User.statuses[:inactive])

    get "/api/v1/me", headers: auth_headers(token, org)
    expect(response).to have_http_status(:unauthorized)

    post "/api/v1/auth/refresh", params: { refresh_token: refresh }.to_json, headers: json_headers(org)
    expect(response).to have_http_status(:unauthorized)
  end

  it "cerrar sesión revoca el token y borra las cookies" do
    sign_in_with_cookies
    delete "/api/v1/auth/sign_out", headers: cookie_headers(org)
    expect(response).to have_http_status(:ok)

    get "/api/v1/me", headers: cookie_headers(org, origin: nil)
    expect(response).to have_http_status(:unauthorized)
  end

  it "los superadmins no pueden iniciar sesión en el portal de clínicas" do
    admin = create_superadmin
    post "/api/v1/auth/sign_in", params: { user: { email: admin.email, password: "Password123!" } }.to_json,
                                 headers: cookie_headers(platform_org)
    expect(response).to have_http_status(:forbidden)
    expect(json["code"]).to eq("use_backoffice")
  end

  it "registra los intentos de inicio de sesión" do
    post "/api/v1/auth/sign_in", params: { user: { email: user.email, password: "mala" } }.to_json, headers: cookie_headers(org)
    sign_in_with_cookies

    events = LoginEvent.where(email: user.email).order(:created_at)
    expect(events.map(&:success)).to eq([ false, true ])
    expect(user.reload.last_login_at).to be_present
  end
end
