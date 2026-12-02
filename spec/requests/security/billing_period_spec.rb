require "rails_helper"

# Los cobros sólo cuentan desde el inicio de cobro del cliente: nunca los
# meses en que no existía, en que estaba en prueba o posteriores a una
# suspensión.
RSpec.describe "Meses cobrables", type: :model do
  let(:may) { Date.new(2026, 5, 1) }

  def org_with(**attrs)
    ActsAsTenant.without_tenant do
      create(:organization).tap { |o| o.update_columns(**attrs) }
    end
  end

  it "no cobra meses anteriores al inicio de cobro (prueba o antes del alta)" do
    org = org_with(plan: 3, billing_starts_on: Date.new(2026, 4, 1))
    expect(org.billable_period?(Date.new(2026, 3, 1))).to be(false)
    expect(org.billable_period?(Date.new(2026, 4, 1))).to be(true)
    expect(org.billable_period?(may)).to be(true)
  end

  it "no cobra a clínicas en prueba ni inactivas" do
    expect(org_with(plan: 0, billing_starts_on: nil).billable_period?(may)).to be(false)
    expect(org_with(plan: 1, status: 1, billing_starts_on: Date.new(2026, 1, 1)).billable_period?(may)).to be(false)
  end

  it "con suspensión cobra hasta el mes de suspensión, no después" do
    org = org_with(plan: 1, status: 2, billing_starts_on: Date.new(2026, 1, 1), suspended_at: Time.zone.parse("2026-05-10"))
    expect(org.billable_period?(may)).to be(true)
    expect(org.billable_period?(Date.new(2026, 6, 1))).to be(false)
  end
end
