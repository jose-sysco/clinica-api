class AddSecurityFieldsToUsers < ActiveRecord::Migration[8.1]
  def change
    # MFA (TOTP). otp_secret se guarda cifrado (Active Record Encryption).
    add_column :users, :otp_secret, :text
    add_column :users, :otp_enabled_at, :datetime
    add_column :users, :otp_last_used_step, :bigint
    add_column :users, :otp_backup_code_digests, :jsonb, null: false, default: []

    # Actividad (para el indicador de salud del cliente)
    add_column :users, :last_seen_at, :datetime
    add_column :users, :last_login_at, :datetime

    # Rol interno del equipo Agendia en el backoffice (sólo superadmins).
    # null = owner (compatibilidad con superadmins existentes).
    add_column :users, :backoffice_role, :integer
  end
end
