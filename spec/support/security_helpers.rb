# Helpers para specs de sesión con cookies y del backoffice.
module SecurityHelpers
  TRUSTED_ORIGIN = "http://localhost:3000".freeze

  def cookie_headers(organization = nil, origin: TRUSTED_ORIGIN)
    h = { "Content-Type" => "application/json", "X-Auth-Mode" => "cookie" }
    h["Origin"] = origin if origin
    h["X-Organization-Slug"] = organization.slug if organization
    h
  end

  def platform_org
    @platform_org ||= ActsAsTenant.without_tenant do
      Organization.find_by(slug: "sistema-superadmin") ||
        Organization.new(name: "Sistema", slug: "sistema-superadmin", subdomain: "sistema-superadmin",
                         email: "sistema@example.com", clinic_type: :general, timezone: "America/Guatemala")
                    .allow_platform_slug!.tap(&:save!)
    end
  end

  def create_superadmin(role: nil, mfa: false)
    user = ActsAsTenant.without_tenant do
      User.create!(organization: platform_org, first_name: "Ana", last_name: "Root",
                   email: "root#{SecureRandom.hex(3)}@agendia.test", password: "Password123!",
                   password_confirmation: "Password123!", role: :superadmin, status: :active,
                   email_verified_at: Time.current, backoffice_role: role)
    end
    if mfa
      user.prepare_otp!
      user.enable_otp!(ROTP::TOTP.new(user.otp_secret).now)
      user.update_column(:otp_last_used_step, nil)
    end
    user
  end

  def totp_for(user, at: Time.current)
    ROTP::TOTP.new(user.reload.otp_secret).at(at)
  end

  # Inicia sesión completa (password + MFA) en el backoffice.
  def backoffice_login(user)
    post "/api/superadmin/auth/sign_in", params: { email: user.email, password: "Password123!" }.to_json,
                                         headers: cookie_headers
    mfa_token = JSON.parse(response.body)["mfa_token"]
    post "/api/superadmin/auth/mfa", params: { mfa_token: mfa_token, code: totp_for(user) }.to_json,
                                     headers: cookie_headers
    expect(response).to have_http_status(:ok)
  end

  def json
    JSON.parse(response.body)
  end
end

RSpec.configure do |config|
  config.include SecurityHelpers, type: :request
  config.include ActiveSupport::Testing::TimeHelpers
end
