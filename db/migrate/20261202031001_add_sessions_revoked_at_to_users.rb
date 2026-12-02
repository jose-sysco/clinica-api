# Momento en que se cerraron todas las sesiones de un usuario: los access
# tokens emitidos antes (claim iat) dejan de valer aunque no hayan expirado.
class AddSessionsRevokedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :sessions_revoked_at, :datetime
  end
end
