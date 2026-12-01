# Notas y tareas internas del equipo sobre cada cliente (backoffice).
class CreateCustomerNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :customer_notes do |t|
      t.bigint   :organization_id, null: false
      t.bigint   :author_id, null: false
      t.integer  :kind, null: false, default: 0
      t.text     :body, null: false
      t.boolean  :pinned, null: false, default: false
      t.date     :due_on
      t.datetime :completed_at
      t.timestamps
    end
    add_index :customer_notes, [ :organization_id, :created_at ]
    add_index :customer_notes, [ :kind, :completed_at, :due_on ]
  end
end
