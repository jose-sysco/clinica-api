# Registro de cada correo que envía el sistema (para soporte: "no me llegó").
class CreateEmailLogs < ActiveRecord::Migration[8.1]
  def change
    create_table :email_logs do |t|
      t.references :organization, foreign_key: { on_delete: :nullify }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string  :to, null: false
      t.string  :subject
      t.string  :mailer, null: false
      t.string  :action
      t.integer :status, null: false, default: 0
      t.string  :error
      t.string  :provider_message_id
      t.datetime :created_at, null: false
    end
    add_index :email_logs, :created_at
    add_index :email_logs, :to
    add_index :email_logs, [ :organization_id, :created_at ]
  end
end
