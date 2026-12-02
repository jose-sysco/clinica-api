require "rails_helper"

# Herramientas del backoffice para resolver soporte sin entrar a la base de datos.
RSpec.describe "Backoffice: herramientas de soporte", type: :request do
  let!(:owner)   { create_superadmin(mfa: true) }
  let!(:clinic)  { ActsAsTenant.without_tenant { create(:organization, :basic, name: "Clínica Sol") } }
  let!(:admin)   { ActsAsTenant.without_tenant { create(:user, organization: clinic, email: "ana@clinicasol.test") } }
  let!(:doctor)  { ActsAsTenant.without_tenant { create(:user, :doctor, :unverified, organization: clinic, email: "doc@clinicasol.test") } }

  before { backoffice_login(owner) }

  def summary_of(action)
    AuditLog.where(action: action).order(:id).last&.metadata&.dig("summary")
  end

  describe "1. soporte de usuarios entre clínicas" do
    it "busca en todas las clínicas sin mostrar al equipo Agendia" do
      get "/api/superadmin/support_users", params: { q: "clinicasol" }, headers: cookie_headers(origin: nil)
      expect(json["data"].map { |u| u["email"] }).to contain_exactly("ana@clinicasol.test", "doc@clinicasol.test")
      expect(json["data"].first.dig("organization", "name")).to eq("Clínica Sol")

      get "/api/superadmin/support_users", params: { q: "clínica sol" }, headers: cookie_headers(origin: nil)
      expect(json["data"].size).to eq(2)

      get "/api/superadmin/support_users", params: { q: owner.email }, headers: cookie_headers(origin: nil)
      expect(json["data"]).to be_empty
    end

    it "la ficha muestra intentos de login y correos enviados" do
      get "/api/superadmin/support_users/#{doctor.id}", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
      expect(json).to include("email_verified" => false, "login_attempts_limit" => 15)
      expect(json["emails"]).to eq([])
    end

    it "reenvía la verificación y marca el correo como verificado (con motivo)" do
      allow(EmailVerificationJob).to receive(:perform_later)
      post "/api/superadmin/support_users/#{doctor.id}/resend_verification", headers: cookie_headers
      expect(EmailVerificationJob).to have_received(:perform_later).with(doctor.id)
      expect(summary_of("backoffice.support_users.resend_verification")).to include("doc@clinicasol.test")

      post "/api/superadmin/support_users/#{doctor.id}/verify_email", params: { reason: "corto" }.to_json, headers: cookie_headers
      expect(json["code"]).to eq("reason_required")

      post "/api/superadmin/support_users/#{doctor.id}/verify_email",
           params: { reason: "Ticket 12: el correo no le llega" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(doctor.reload.email_verified?).to be(true)
      expect(AuditLog.where(action: "backoffice.support_users.verify_email").last.reason).to eq("Ticket 12: el correo no le llega")
    end

    it "envía el enlace de contraseña sin que el equipo la vea y queda en el historial de correos" do
      expect {
        post "/api/superadmin/support_users/#{admin.id}/send_password_reset",
             params: { reason: "Olvidó su contraseña, llamada" }.to_json, headers: cookie_headers
      }.to change { ActionMailer::Base.deliveries.size }.by(1)
      expect(response).to have_http_status(:ok)
      expect(admin.reload.reset_password_token).to be_present

      log = EmailLog.last
      expect(log).to have_attributes(to: "ana@clinicasol.test", status: "sent", mailer: "PasswordMailer",
                                     action: "reset_password", organization_id: clinic.id, user_id: admin.id)
    end

    it "desbloquea el login por correo" do
      LoginThrottle::LIMIT.times { Rack::Attack.cache.count("#{LoginThrottle::RULE}:ana@clinicasol.test", LoginThrottle::PERIOD) }
      expect(LoginThrottle.locked?("ana@clinicasol.test")).to be(true)

      post "/api/superadmin/support_users/#{admin.id}/unlock",
           params: { reason: "Se bloqueó por intentos fallidos" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(LoginThrottle.locked?("ana@clinicasol.test")).to be(false)
    end

    it "cerrar sesiones invalida al instante el token de acceso que ya tenía abierto" do
      token = sign_in_as(admin, clinic)
      get "/api/v1/me", headers: auth_headers(token, clinic)
      expect(response).to have_http_status(:ok)

      travel 1.second do
        post "/api/superadmin/support_users/#{admin.id}/sign_out_all",
             params: { reason: "Perdió su laptop, cerrar todo" }.to_json, headers: cookie_headers
        expect(response).to have_http_status(:ok)

        get "/api/v1/me", headers: auth_headers(token, clinic)
        expect(response).to have_http_status(:unauthorized)
        expect(json["code"]).to eq("session_revoked")
      end

      travel 2.seconds do
        new_token = sign_in_as(admin, clinic)
        get "/api/v1/me", headers: auth_headers(new_token, clinic)
        expect(response).to have_http_status(:ok)
      end
    end

    it "cambia rol y estado, pero no deja a la clínica sin administrador" do
      patch "/api/superadmin/support_users/#{doctor.id}", params: { role: "receptionist" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(summary_of("backoffice.support_users.update")).to eq("doc@clinicasol.test: rol Doctor → Recepción")

      patch "/api/superadmin/support_users/#{doctor.id}", params: { status: "inactive" }.to_json, headers: cookie_headers
      expect(json["code"]).to eq("reason_required")

      patch "/api/superadmin/support_users/#{admin.id}",
            params: { status: "inactive", reason: "La clínica pidió darlo de baja" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(admin.reload).to be_active

      patch "/api/superadmin/support_users/#{doctor.id}", params: { role: "superadmin" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "ventas no tiene acceso" do
      sales = create_superadmin(role: :sales, mfa: true)
      backoffice_login(sales)
      get "/api/superadmin/support_users", params: { q: "ana" }, headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "2. editar la clínica" do
    it "actualiza datos, valida zona horaria y nunca cambia el correo" do
      patch "/api/superadmin/organizations/#{clinic.id}",
            params: { name: "Clínica Sol Norte", city: "Mixco", email: "otro@x.test" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      clinic.reload
      expect(clinic.name).to eq("Clínica Sol Norte")
      expect(clinic.email).not_to eq("otro@x.test")
      expect(summary_of("backoffice.organizations.update")).to include("Nombre: Clínica Sol → Clínica Sol Norte")

      patch "/api/superadmin/organizations/#{clinic.id}", params: { timezone: "Marte/Olympus" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "3. funciones por cliente" do
    it "activa una función fuera del plan, con vencimiento, y la API la respeta" do
      expect(clinic.reload.feature?(:inventory)).to be(false)

      patch "/api/superadmin/organizations/#{clinic.id}/update_features",
            params: { feature: "inventory", enabled: true, until: (Date.current + 30).iso8601, note: "Prueba gratis" }.to_json,
            headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(json["features"].find { |f| f["key"] == "inventory" }).to include("enabled" => true, "in_plan" => false)
      expect(clinic.reload.feature?(:inventory)).to be(true)
      expect(summary_of("backoffice.organizations.update_features")).to start_with("Inventario de productos: activada")

      travel_to(Date.current + 31) { expect(clinic.reload.feature?(:inventory)).to be(false) }
    end

    it "quita una función del plan y vuelve al plan al limpiar la excepción" do
      patch "/api/superadmin/organizations/#{clinic.id}/update_features",
            params: { feature: "reports", enabled: false }.to_json, headers: cookie_headers
      expect(clinic.reload.feature?(:reports)).to be(false)

      patch "/api/superadmin/organizations/#{clinic.id}/update_features",
            params: { feature: "reports", enabled: nil }.to_json, headers: cookie_headers
      expect(clinic.reload.feature?(:reports)).to be(true)
    end

    it "no permite quitar funciones base" do
      patch "/api/superadmin/organizations/#{clinic.id}/update_features",
            params: { feature: "appointments", enabled: false }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "4. CSV" do
    it "exporta clientes con BOM, protege fórmulas y lo audita" do
      ActsAsTenant.without_tenant { clinic.update!(city: "=HYPERLINK(\"http://x\")") }
      get "/api/superadmin/exports/customers", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Type"]).to include("text/csv")
      body = response.body.force_encoding("UTF-8")
      expect(body).to start_with("﻿ID,Nombre")
      expect(body).to include("'=HYPERLINK")
      expect(AuditLog.where(action: "backoffice.export_csv").last.metadata["kind"]).to eq("customers")
    end

    it "respeta los roles por tipo" do
      support = create_superadmin(role: :support, mfa: true)
      backoffice_login(support)
      get "/api/superadmin/exports/payments", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:forbidden)
      get "/api/superadmin/exports/users", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:ok)
      get "/api/superadmin/exports/secretos", headers: cookie_headers(origin: nil)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "5. anuncios" do
    it "publica un aviso y sólo lo ve la audiencia elegida mientras esté vigente" do
      other = ActsAsTenant.without_tenant { create(:organization, :enterprise) }
      other_admin = ActsAsTenant.without_tenant { create(:user, organization: other) }

      post "/api/superadmin/announcements",
           params: { title: "Mantenimiento el sábado", body: "De 22:00 a 23:00", level: "warning",
                     target_plans: [ "basic" ] }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:created)
      id = json["id"]

      get "/api/v1/announcements", headers: auth_headers(sign_in_as(admin, clinic), clinic)
      expect(json["data"].map { |a| a["title"] }).to eq([ "Mantenimiento el sábado" ])

      get "/api/v1/announcements", headers: auth_headers(sign_in_as(other_admin, other), other)
      expect(json["data"]).to be_empty

      delete "/api/superadmin/announcements/#{id}", headers: cookie_headers
      expect(response).to have_http_status(:no_content)
      get "/api/v1/announcements", headers: auth_headers(sign_in_as(admin, clinic), clinic)
      expect(json["data"]).to be_empty
      expect(Announcement.find(id).state).to eq("ended")
    end
  end

  describe "6. historial de correos" do
    it "registra envíos exitosos y fallidos y los lista" do
      ActsAsTenant.with_tenant(clinic) { UserMailer.verification_instructions(doctor).deliver_now }

      allow_any_instance_of(Mail::Message).to receive(:deliver).and_raise(Net::SMTPFatalError.new("550 buzón no existe"))
      expect {
        ActsAsTenant.with_tenant(clinic) { UserMailer.verification_instructions(doctor).deliver_now }
      }.to raise_error(Net::SMTPFatalError)

      get "/api/superadmin/email_logs", params: { q: "doc@clinicasol" }, headers: cookie_headers(origin: nil)
      expect(json["data"].map { |e| e["status"] }).to eq(%w[failed sent])
      expect(json["data"].first["error"]).to include("550")
      expect(json["data"].first["label"]).to eq("Verificación de correo")
      expect(json["summary"]["failed_24h"]).to eq(1)

      get "/api/superadmin/email_logs", params: { status: "failed" }, headers: cookie_headers(origin: nil)
      expect(json["data"].size).to eq(1)
    end
  end
end
