# Primer mes que se le cobra al cliente. Evita contar como deuda los meses en
# que la clínica no existía o estaba en período de prueba.
class AddBillingStartsOnToOrganizations < ActiveRecord::Migration[8.1]
  def up
    add_column :organizations, :billing_starts_on, :date

    # Clientes de pago existentes: el mes de su primer pago registrado; si no
    # hay pagos, el mes siguiente al fin de la prueba; si tampoco, el de alta.
    execute <<~SQL
      UPDATE organizations o
      SET billing_starts_on = COALESCE(
        (SELECT MIN(b.period) FROM billing_records b WHERE b.organization_id = o.id),
        (DATE_TRUNC('month', o.trial_ends_at) + INTERVAL '1 month')::date,
        DATE_TRUNC('month', o.created_at)::date
      )
      WHERE o.plan <> 0
    SQL
  end

  def down
    remove_column :organizations, :billing_starts_on
  end
end
