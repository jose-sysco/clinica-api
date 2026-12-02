# En producción el disco local (Render) se borra en cada deploy: aceptar un
# archivo ahí significaría perderlo. Si no hay almacenamiento externo
# configurado, las subidas se rechazan con un mensaje claro.
module PersistentStorage
  extend ActiveSupport::Concern

  def self.ephemeral?
    Rails.env.production? && Rails.application.config.active_storage.service.to_s == "local"
  end

  private

  def require_persistent_storage!
    return unless PersistentStorage.ephemeral?

    Rails.logger.error("[Storage] Subida rechazada: falta configurar STORAGE_* (almacenamiento externo)")
    render json: { error: "La subida de archivos no está disponible en este momento. Contacta a soporte.",
                   code: "storage_unavailable" }, status: :service_unavailable
  end
end
