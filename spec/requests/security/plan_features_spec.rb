require "rails_helper"

# Lo que se configura en el backoffice (/planes) debe respetarse en la API:
# si la licencia incluye la función se puede usar, si no, se bloquea.
RSpec.describe "Funciones por plan (configurables en /planes)", type: :request do
  let!(:org)   { ActsAsTenant.without_tenant { create(:organization, :basic, listed: true) } }
  let!(:admin) { ActsAsTenant.without_tenant { create(:user, organization: org) } }
  let(:token)  { sign_in_as(admin, org) }

  def configure_plan(plan, features)
    ActsAsTenant.without_tenant do
      config = PlanConfiguration.find_or_initialize_by(plan: plan)
      config.update!(name: plan.to_s, features: features)
    end
  end

  it "quitar 'reports' del plan bloquea los reportes; agregarlo los habilita" do
    configure_plan(:basic, %w[reports])
    get "/api/v1/dashboard/reports", headers: auth_headers(token, org)
    expect(response).to have_http_status(:ok)

    configure_plan(:basic, [])
    get "/api/v1/dashboard/reports", headers: auth_headers(token, org)
    expect(response).to have_http_status(:forbidden)
  end

  it "las funciones base no se pueden quitar de un plan" do
    configure_plan(:basic, [])
    expect(PlanConfiguration.find_by(plan: :basic).features).to include(*PlanConfiguration::ALWAYS_ON)
  end

  it "rechaza funciones desconocidas" do
    config = ActsAsTenant.without_tenant { PlanConfiguration.new(plan: :basic, name: "b", features: %w[inventado]) }
    expect(config).not_to be_valid
  end

  describe "reserva pública" do
    it "depende de 'public_booking', no de si el plan es de prueba" do
      configure_plan(:basic, %w[public_booking])
      get "/api/public/clinics/#{org.slug}"
      expect(response).to have_http_status(:ok)
      get "/api/public/clinics"
      expect(JSON.parse(response.body).map { |c| c["slug"] }).to include(org.slug)

      configure_plan(:basic, [])
      get "/api/public/clinics/#{org.slug}"
      expect(response).to have_http_status(:not_found)
      get "/api/public/clinics"
      expect(JSON.parse(response.body).map { |c| c["slug"] }).not_to include(org.slug)
    end
  end

  describe "marca personalizada" do
    it "sin la función no se puede cambiar el color, pero sí guardar el resto o quitarla" do
      configure_plan(:basic, [])
      patch "/api/v1/organization", params: { organization: { primary_color: "#ff0000" } }.to_json, headers: auth_headers(token, org)
      expect(response).to have_http_status(:payment_required)

      patch "/api/v1/organization", params: { organization: { name: "Nuevo nombre", primary_color: "" } }.to_json, headers: auth_headers(token, org)
      expect(response).to have_http_status(:ok)
      expect(org.reload.name).to eq("Nuevo nombre")
    end

    it "con la función sí se puede cambiar" do
      configure_plan(:basic, %w[custom_branding])
      patch "/api/v1/organization", params: { organization: { primary_color: "#ff0000" } }.to_json, headers: auth_headers(token, org)
      expect(response).to have_http_status(:ok)
      expect(org.reload.primary_color).to eq("#ff0000")
    end
  end

  describe "encuestas NPS" do
    it "no se envían si el plan no incluye 'nps_surveys'" do
      configure_plan(:basic, [])
      appt = ActsAsTenant.with_tenant(org) { create(:appointment, organization: org) }
      appt.update_columns(status: Appointment.statuses[:completed])

      expect { NpsSurveyJob.perform_now(appt.id) }.not_to change(NpsSurvey, :count)
    end
  end
end
