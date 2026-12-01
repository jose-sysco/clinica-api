# Historial de inicios de sesión (exitosos y fallidos) para la ficha del
# cliente, el indicador de salud y la detección de abuso.
class CreateLoginEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :login_events do |t|
      t.bigint   :user_id
      t.bigint   :organization_id
      t.string   :email
      t.boolean  :success, null: false
      t.string   :failure_reason
      t.string   :ip
      t.string   :user_agent
      t.datetime :created_at, null: false
    end
    add_index :login_events, [ :organization_id, :created_at ]
    add_index :login_events, [ :user_id, :created_at ]
    add_index :login_events, :created_at
  end
end
