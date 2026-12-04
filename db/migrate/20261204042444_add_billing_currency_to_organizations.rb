# Moneda en la que se le cobra a cada cliente (GTQ por defecto; USD para
# clientes extranjeros). Los clientes existentes quedan en GTQ.
class AddBillingCurrencyToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :billing_currency, :string, default: "GTQ", null: false
    add_check_constraint :organizations, "billing_currency IN ('GTQ', 'USD')", name: "organizations_billing_currency_check"
  end
end
