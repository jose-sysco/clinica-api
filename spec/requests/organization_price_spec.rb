require "rails_helper"

# El precio que ve el cliente en Configuración debe ser el que paga
# (precio pactado en el backoffice), no el del catálogo del plan.
RSpec.describe "Precio mensual en el perfil de la organización", type: :request do
  let!(:org)   { ActsAsTenant.without_tenant { create(:organization, :basic) } }
  let!(:admin) { ActsAsTenant.without_tenant { create(:user, organization: org) } }
  let(:token)  { sign_in_as(admin, org) }

  before do
    ActsAsTenant.without_tenant do
      PlanConfiguration.find_or_initialize_by(plan: :basic)
                       .update!(name: "basic", price_monthly: 1800, price_monthly_usd: 240)
    end
  end

  def fetch_price
    get "/api/v1/organization", headers: auth_headers(token, org)
    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    body = body["data"] if body.key?("data")
    [ body["plan_price_monthly"]&.to_f, body["plan_price_monthly_usd"]&.to_f ]
  end

  it "muestra el precio pactado en GTQ y USD" do
    org.update_columns(locked_price_monthly: 2625, locked_price_monthly_usd: 350)
    expect(fetch_price).to eq([ 2625.0, 350.0 ])
  end

  it "con precio pactado solo en GTQ no muestra el USD del catálogo" do
    org.update_columns(locked_price_monthly: 2625, locked_price_monthly_usd: nil)
    expect(fetch_price).to eq([ 2625.0, nil ])
  end

  it "sin precio pactado usa el del plan" do
    org.update_columns(locked_price_monthly: nil, locked_price_monthly_usd: nil)
    expect(fetch_price).to eq([ 1800.0, 240.0 ])
  end
end
