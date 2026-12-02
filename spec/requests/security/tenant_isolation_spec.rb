require "rails_helper"
RSpec.describe "Aislamiento entre clínicas (multi-tenant)", type: :request do
  it "una clínica no puede ver ni modificar datos de otra" do
    a, b = ActsAsTenant.without_tenant { [ create(:organization, :enterprise), create(:organization, :enterprise) ] }
    admin_a = ActsAsTenant.without_tenant { create(:user, organization: a) }
    prod_b  = ActsAsTenant.without_tenant { create(:product, organization: b) }
    pat_b   = ActsAsTenant.without_tenant { owner = create(:owner, organization: b); create(:patient, organization: b, owner: owner) }
    expect(prod_b.organization_id).to eq(b.id)
    token = sign_in_as(admin_a, a)

    get "/api/v1/inventory/#{prod_b.id}", headers: auth_headers(token, a)
    expect(response).to have_http_status(:not_found)
    get "/api/v1/patients/#{pat_b.id}", headers: auth_headers(token, a)
    expect(response).to have_http_status(:not_found)
    # token de A con el slug de B
    get "/api/v1/patients", headers: auth_headers(token, b)
    expect(response).to have_http_status(:unauthorized)
    # sin credenciales
    get "/api/v1/inventory", headers: json_headers(a)
    expect(response).to have_http_status(:unauthorized)
  end
end
