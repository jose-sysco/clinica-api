require "rails_helper"

# La bitácora debe decir en palabras qué cambió, no sólo la ruta del endpoint.
RSpec.describe "Backoffice: resumen legible en la auditoría", type: :request do
  let!(:admin)  { create_superadmin(mfa: true) }
  let!(:clinic) { ActsAsTenant.without_tenant { create(:organization, :basic, billing_starts_on: Date.new(2026, 4, 1)) } }

  before { backoffice_login(admin) }

  def last_summary(action)
    AuditLog.where(action: action).order(:id).last&.metadata&.dig("summary")
  end

  it "cambios en un plan: funciones agregadas/quitadas y precio" do
    config = ActsAsTenant.without_tenant do
      PlanConfiguration.find_or_initialize_by(plan: :professional).tap do |c|
        c.update!(name: "professional", features: %w[reports], price_monthly: 700)
      end
    end

    patch "/api/superadmin/plan_configurations/#{config.id}",
          params: { features: %w[inventory], price_monthly: 800 }.to_json, headers: cookie_headers
    expect(response).to have_http_status(:ok)

    summary = last_summary("backoffice.plan_configurations.update")
    expect(summary).to start_with("Plan Profesional:")
    expect(summary).to include("+Inventario de productos", "−Reportes y estadísticas", "precio Q700 → Q800")
  end

  it "cambios de licencia: inicio de cobro y plan en palabras" do
    patch "/api/superadmin/organizations/#{clinic.id}/update_license",
          params: { billing_starts_on: "2026-05", plan: "professional" }.to_json, headers: cookie_headers
    expect(response).to have_http_status(:ok)

    summary = last_summary("backoffice.organizations.update_license")
    expect(summary).to include("Inicio de cobro: abr 2026 → may 2026", "Plan: Básico → Profesional")
    expect(AuditLog.where(action: "backoffice.organizations.update_license").last.organization_id).to eq(clinic.id)
  end

  it "notas y tareas de clientes" do
    post "/api/superadmin/customers/#{clinic.id}/notes", params: { body: "Llamar por renovación", kind: "task" }.to_json,
                                                          headers: cookie_headers
    expect(response).to have_http_status(:created)
    expect(last_summary("backoffice.notes.create")).to eq("Tarea: Llamar por renovación")
  end

  it "pagos registrados" do
    post "/api/superadmin/billing", params: { organization_id: clinic.id, period: "2026-11", amount_paid: 2625 }.to_json,
                                    headers: cookie_headers
    expect(response).to have_http_status(:created)
    expect(last_summary("backoffice.billing.create")).to eq("Pago de Q2,625 · periodo nov 2026")
  end

  it "la API de auditoría devuelve el resumen" do
    post "/api/superadmin/customers/#{clinic.id}/notes", params: { body: "Cliente pidió factura" }.to_json,
                                                          headers: cookie_headers
    get "/api/superadmin/audit_logs", params: { event: "backoffice.notes" }, headers: cookie_headers(origin: nil)
    expect(json["data"].first.dig("metadata", "summary")).to eq("Nota: Cliente pidió factura")
  end
end
