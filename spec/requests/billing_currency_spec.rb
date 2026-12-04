require "rails_helper"

# Cada cliente tiene una moneda de cobro (GTQ o USD): ve, paga y se le
# compara el cobro en esa moneda.
RSpec.describe "Moneda de cobro por cliente", type: :request do
  let!(:org) { ActsAsTenant.without_tenant { create(:organization, :basic) } }

  before do
    ActsAsTenant.without_tenant do
      PlanConfiguration.find_or_initialize_by(plan: :basic)
                       .update!(name: "basic", price_monthly: 1800, price_monthly_usd: 240)
    end
    org.update_columns(locked_price_monthly: 2625, locked_price_monthly_usd: 350, billing_starts_on: Date.current.beginning_of_month)
  end

  describe "Organization#billing_price" do
    it "usa el precio pactado en la moneda de cobro" do
      expect(org.billing_price).to eq(2625.0)
      org.update!(billing_currency: "USD")
      expect(org.billing_price).to eq(350.0)
    end

    it "sin precio pactado usa el del catálogo en esa moneda" do
      org.update_columns(locked_price_monthly: nil, locked_price_monthly_usd: nil, billing_currency: "USD")
      expect(org.billing_price).to eq(240.0)
    end

    it "no permite cobrar en USD sin precio pactado en USD" do
      org.update_columns(locked_price_monthly_usd: nil)
      expect(org.update(billing_currency: "USD")).to be(false)
      expect(org.errors.full_messages.join).to include("precio pactado en USD")
    end

    it "rechaza monedas desconocidas" do
      expect(org.update(billing_currency: "EUR")).to be(false)
    end
  end

  describe "perfil del cliente" do
    let!(:admin) { ActsAsTenant.without_tenant { create(:user, organization: org) } }
    let(:token)  { sign_in_as(admin, org) }

    def profile
      get "/api/v1/organization", headers: auth_headers(token, org)
      body = JSON.parse(response.body)
      body.key?("data") ? body["data"] : body
    end

    it "un cliente en GTQ ve su precio en quetzales" do
      expect(profile.values_at("billing_currency", "billing_price_monthly")).to eq([ "GTQ", 2625.0 ])
    end

    it "un cliente en USD ve su precio en dólares" do
      org.update!(billing_currency: "USD")
      expect(profile.values_at("billing_currency", "billing_price_monthly")).to eq([ "USD", 350.0 ])
    end
  end

  describe "backoffice" do
    let(:owner) { create_superadmin(role: "owner", mfa: true) }

    before { backoffice_login(owner) }

    it "cambia la moneda de cobro desde Licencia y queda auditado" do
      patch "/api/superadmin/organizations/#{org.id}/update_license",
            params: { billing_currency: "USD" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:ok)
      expect(json.values_at("billing_currency", "billing_price")).to eq([ "USD", 350.0 ])
      expect(org.license_change_logs.last.change_data).to include("billing_currency")
    end

    it "no deja pasar a USD si no hay precio en USD" do
      org.update_columns(locked_price_monthly_usd: nil)
      patch "/api/superadmin/organizations/#{org.id}/update_license",
            params: { billing_currency: "USD" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(org.reload.billing_currency).to eq("GTQ")
    end

    it "registra el pago en la moneda del cliente y compara contra su precio" do
      org.update!(billing_currency: "USD")

      post "/api/superadmin/billing", params: { organization_id: org.id, period: Date.current.strftime("%Y-%m"),
                                                amount_paid: 350, currency: "GTQ" }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:unprocessable_entity)

      post "/api/superadmin/billing", params: { organization_id: org.id, period: Date.current.strftime("%Y-%m"),
                                                amount_paid: 300 }.to_json, headers: cookie_headers
      expect(response).to have_http_status(:created)
      expect(json["currency"]).to eq("USD")

      get "/api/superadmin/organizations/#{org.id}/billing_history", headers: cookie_headers
      expect(json.first.values_at("expected", "expected_currency", "difference")).to eq([ 350.0, "USD", -50.0 ])
    end

    it "el registro mensual suma esperado y cobrado por moneda" do
      org.update!(billing_currency: "USD")
      get "/api/superadmin/billing", params: { period: Date.current.strftime("%Y-%m") }, headers: cookie_headers
      expect(json["summary"].values_at("total_expected_gtq", "total_expected_usd")).to eq([ 0.0, 350.0 ])
      row = json["data"].find { |d| d["organization"]["id"] == org.id }["organization"]
      expect(row.values_at("billing_currency", "billing_price")).to eq([ "USD", 350.0 ])
    end

    it "cobros separa lo pendiente en GTQ y en USD" do
      org.update!(billing_currency: "USD")
      get "/api/superadmin/collections", headers: cookie_headers
      row = json["data"].find { |r| r["id"] == org.id }
      expect(row.values_at("currency", "amount_due")).to eq([ "USD", 350.0 ])
      expect(json["total_due_usd"]).to eq(350.0)
      expect(json["total_due"]).to eq(0.0)
    end
  end
end
