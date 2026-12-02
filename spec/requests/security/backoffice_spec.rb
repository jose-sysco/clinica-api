require "rails_helper"

RSpec.describe "Backoffice: autenticación, MFA, roles y auditoría", type: :request do
  let!(:clinic)       { create(:organization, :basic) }
  let!(:clinic_admin) { create(:user, organization: clinic, email_verified_at: Time.current) }

  describe "inicio de sesión" do
    it "sin MFA configurado sólo permite configurarlo" do
      admin = create_superadmin
      post "/api/superadmin/auth/sign_in", params: { email: admin.email, password: "Password123!" }.to_json,
                                           headers: cookie_headers
      expect(json["mfa_setup_required"]).to be(true)

      get "/api/superadmin/overview", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:forbidden)
      expect(json["code"]).to eq("mfa_setup_required")

      post "/api/superadmin/mfa/setup", headers: cookie_headers
      expect(json["otpauth_uri"]).to start_with("otpauth://totp/Agendia")
      expect(json["qr_svg"]).to include("<svg")

      post "/api/superadmin/mfa/enable", params: { code: totp_for(admin) }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(json["backup_codes"].size).to eq(10)

      get "/api/superadmin/overview", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
      expect(AuditLog.where(action: "backoffice.mfa_enabled", actor_id: admin.id)).to exist
    end

    it "con MFA exige el código y no acepta reutilizarlo" do
      admin = create_superadmin(mfa: true)
      post "/api/superadmin/auth/sign_in", params: { email: admin.email, password: "Password123!" }.to_json,
                                           headers: cookie_headers
      expect(json["mfa_required"]).to be(true)
      expect(response.headers["Set-Cookie"].to_s).not_to include("agendia_sa_at")
      mfa_token = json["mfa_token"]

      post "/api/superadmin/auth/mfa", params: { mfa_token: mfa_token, code: "000000" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unauthorized)

      code = totp_for(admin)
      post "/api/superadmin/auth/mfa", params: { mfa_token: mfa_token, code: code }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)

      post "/api/superadmin/auth/mfa", params: { mfa_token: mfa_token, code: code }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "acepta un código de respaldo una sola vez" do
      admin = create_superadmin
      admin.prepare_otp!
      backup = admin.enable_otp!(totp_for(admin)).first

      post "/api/superadmin/auth/sign_in", params: { email: admin.email, password: "Password123!" }.to_json,
                                           headers: cookie_headers
      token = json["mfa_token"]
      post "/api/superadmin/auth/mfa", params: { mfa_token: token, code: backup }.to_json, headers: cookie_headers
      expect(json["backup_code_used"]).to be(true)
      expect(json["backup_codes_remaining"]).to eq(9)

      post "/api/superadmin/auth/mfa", params: { mfa_token: token, code: backup }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unauthorized)
    end

    it "contraseña incorrecta queda auditada" do
      admin = create_superadmin(mfa: true)
      post "/api/superadmin/auth/sign_in", params: { email: admin.email, password: "mala" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unauthorized)
      expect(AuditLog.where(action: "backoffice.login_failed")).to exist
    end

    it "un token del portal de clínicas no sirve en el backoffice" do
      token = sign_in_as(clinic_admin, clinic)
      get "/api/superadmin/overview", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "acciones sensibles" do
    let!(:admin) { create_superadmin(mfa: true) }

    before do
      backoffice_login(admin)
      travel 6.minutes # fuera de la ventana de MFA reciente del login
      post "/api/superadmin/auth/refresh", headers: cookie_headers
    end

    after { travel_back }

    it "entrar como cliente exige MFA reciente y motivo, y queda auditado" do
      post "/api/superadmin/organizations/#{clinic.id}/impersonate", params: { reason: "Soporte ticket #123 agenda" }.to_json,
                                                                    headers: cookie_headers
      expect(json["code"]).to eq("step_up_required")

      post "/api/superadmin/auth/step_up", params: { code: totp_for(admin) }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)

      post "/api/superadmin/organizations/#{clinic.id}/impersonate", params: { reason: "corto" }.to_json, headers: cookie_headers
      expect(json["code"]).to eq("reason_required")

      post "/api/superadmin/organizations/#{clinic.id}/impersonate", params: { reason: "Soporte ticket #123 agenda" }.to_json,
                                                                    headers: cookie_headers
      expect(response).to have_http_status(:ok)
      start = AuditLog.find_by(action: "impersonate.start")
      expect(start.reason).to eq("Soporte ticket #123 agenda")
      expect(start.organization_id).to eq(clinic.id)

      # La sesión del portal queda marcada y sus escrituras se auditan
      get "/api/v1/me", headers: cookie_headers(clinic, origin: nil)
      expect(json["impersonation"]["email"]).to eq(admin.email)

      patch "/api/v1/organization", params: { organization: { phone: "5555-0000" } }.to_json, headers: cookie_headers(clinic)
      expect(AuditLog.where(action: "impersonate.write", actor_id: admin.id)).to exist

      patch "/api/v1/me/change_password", params: { current_password: "Password123!", password: "OtraClave123!",
                                                     password_confirmation: "OtraClave123!" }.to_json,
                                          headers: cookie_headers(clinic)
      expect(response).to have_http_status(:forbidden)

      delete "/api/v1/auth/sign_out", headers: cookie_headers(clinic)
      expect(AuditLog.where(action: "impersonate.end", actor_id: admin.id)).to exist
    end

    it "exportar respaldo: sólo owner, con motivo y MFA reciente" do
      post "/api/superadmin/auth/step_up", params: { code: totp_for(admin) }.to_json, headers: cookie_headers
      post "/api/superadmin/organizations/#{clinic.id}/export_backup",
           params: { reason: "Solicitud formal del cliente por correo" }.to_json, headers: cookie_headers

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Type"]).to include("application/zip")
      expect(AuditLog.where(action: "organization.export_backup", organization_id: clinic.id)).to exist
    end
  end

  describe "roles internos" do
    it "soporte no puede exportar datos ni ver la bitácora" do
      support = create_superadmin(role: :support, mfa: true)
      backoffice_login(support)

      post "/api/superadmin/organizations/#{clinic.id}/export_backup",
           params: { reason: "Solicitud formal del cliente por correo" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:forbidden)

      get "/api/superadmin/audit_logs", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:forbidden)
    end

    it "finanzas no puede entrar como cliente pero sí ver cobros" do
      finance = create_superadmin(role: :finance, mfa: true)
      backoffice_login(finance)

      post "/api/superadmin/organizations/#{clinic.id}/impersonate",
           params: { reason: "Revisión de configuración" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:forbidden)

      get "/api/superadmin/collections", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
    end

    it "el equipo sólo gestiona usuarios del equipo, no de clínicas" do
      owner = create_superadmin(mfa: true)
      backoffice_login(owner)

      patch "/api/superadmin/users/#{clinic_admin.id}/change_password",
            params: { password: "UnaClaveLarga123" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:not_found)
      expect(clinic_admin.reload.valid_password?("Password123!")).to be(true)
    end
  end

  describe "datos del backoffice" do
    it "devuelve inicio, clientes con salud y ficha 360°" do
      owner = create_superadmin(mfa: true)
      backoffice_login(owner)

      get "/api/superadmin/overview", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
      expect(json["kpis"]).to include("mrr", "paying_customers")
      expect(json["series"].size).to eq(12)

      get "/api/superadmin/customers", headers: cookie_headers(origin: nil)
      row = json["data"].find { |c| c["id"] == clinic.id }
      expect(row["health"]).to include("score", "level")
      expect(json["data"].map { |c| c["id"] }).not_to include(platform_org.id)

      post "/api/superadmin/customers/#{clinic.id}/notes", params: { body: "Llamar para renovar", kind: "task",
                                                                    due_on: Date.current }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:created)

      get "/api/superadmin/customers/#{clinic.id}", headers: cookie_headers(origin: nil)
      expect(json["usage"].size).to eq(12)
      expect(json["timeline"].map { |e| e["type"] }).to include("signup", "task")
      expect(json["users"].map { |u| u["email"] }).to include(clinic_admin.email)

      get "/api/superadmin/tasks", headers: cookie_headers(origin: nil)
      expect(json["data"].size).to eq(1)
    end
  end
end
