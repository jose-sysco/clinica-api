# Funciones activadas o quitadas a un cliente concreto, encima de su plan:
# { "inventory" => { "enabled" => true, "until" => "2027-01-01", "note" => "..." } }
class AddFeatureOverridesToOrganizations < ActiveRecord::Migration[8.1]
  def change
    add_column :organizations, :feature_overrides, :jsonb, default: {}, null: false
  end
end
