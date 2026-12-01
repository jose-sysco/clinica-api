# Bitácora de auditoría de la plataforma: acciones del superadmin/backoffice,
# sesiones de "entrar como cliente", exportaciones de datos y eventos de MFA.
# No es multi-tenant: organization_id es la clínica afectada (puede ser nula).
class CreateAuditLogs < ActiveRecord::Migration[8.1]
  def change
    create_table :audit_logs do |t|
      t.bigint   :actor_id
      t.string   :actor_email
      t.string   :action, null: false
      t.bigint   :organization_id
      t.string   :auditable_type
      t.bigint   :auditable_id
      t.text     :reason
      t.string   :ip
      t.string   :user_agent
      t.jsonb    :metadata, null: false, default: {}
      t.datetime :created_at, null: false
    end
    add_index :audit_logs, :actor_id
    add_index :audit_logs, :organization_id
    add_index :audit_logs, :action
    add_index :audit_logs, :created_at
  end
end
