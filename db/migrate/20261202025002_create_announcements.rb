# Avisos que el equipo publica dentro del portal de las clínicas.
class CreateAnnouncements < ActiveRecord::Migration[8.1]
  def change
    create_table :announcements do |t|
      t.string   :title, null: false
      t.text     :body
      t.integer  :level, null: false, default: 0
      t.datetime :starts_at, null: false
      t.datetime :ends_at
      t.string   :target_plans, array: true, null: false, default: []
      t.bigint   :organization_ids, array: true, null: false, default: []
      t.boolean  :dismissible, null: false, default: true
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end
    add_index :announcements, [ :starts_at, :ends_at ]
  end
end
