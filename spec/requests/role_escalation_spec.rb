require "rails_helper"

# Regresión: un admin de clínica no puede crear ni convertir usuarios en
# superadmin, y un superadmin fuera de la organización de plataforma no
# puede usar la API de superadmin.
RSpec.describe "Escalamiento de rol a superadmin", type: :request do
  let!(:org)   { create(:organization, :basic) }
  let!(:admin) { create(:user, organization: org, email_verified_at: Time.current) }
  let(:token)  { sign_in_as(admin, org) }

  it "rechaza crear staff con role superadmin" do
    post "/api/v1/auth/sign_up_staff",
      params: { user: { first_name: "X", last_name: "Y", email: "x@example.com",
                        password: "Password123!", password_confirmation: "Password123!",
                        role: "superadmin" } }.to_json,
      headers: auth_headers(token, org)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(ActsAsTenant.without_tenant { User.superadmin.where(email: "x@example.com") }).to be_empty
  end

  it "permite crear staff con un rol de clínica" do
    post "/api/v1/auth/sign_up_staff",
      params: { user: { first_name: "X", last_name: "Y", email: "rec@example.com",
                        password: "Password123!", password_confirmation: "Password123!",
                        role: "receptionist" } }.to_json,
      headers: auth_headers(token, org)

    expect(response).to have_http_status(:created)
  end

  it "rechaza cambiar el rol de un usuario a superadmin" do
    other = ActsAsTenant.with_tenant(org) { create(:user, organization: org, role: :doctor) }

    patch "/api/v1/users/#{other.id}",
      params: { user: { role: "superadmin" } }.to_json,
      headers: auth_headers(token, org)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(other.reload.role).to eq("doctor")
  end

  it "el modelo no permite superadmin fuera de la organización de plataforma" do
    user = ActsAsTenant.with_tenant(org) { build(:user, organization: org, role: :superadmin) }
    expect(user).not_to be_valid
    expect(user.errors[:role]).to be_present
  end

  it "la API de superadmin rechaza a un superadmin de una clínica" do
    rogue = ActsAsTenant.with_tenant(org) { create(:user, organization: org, email_verified_at: Time.current) }
    rogue.update_column(:role, User.roles[:superadmin]) # simula un registro ya existente
    rogue_token = JWT.encode({ sub: rogue.id.to_s, org: org.id, jti: SecureRandom.uuid, exp: 1.hour.from_now.to_i },
                             Rails.application.config.x.jwt_secret, "HS256")

    get "/api/superadmin/organizations", headers: { "Authorization" => "Bearer #{rogue_token}" }

    expect(response).to have_http_status(:forbidden)
  end
end
