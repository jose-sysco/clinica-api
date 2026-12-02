# Rutas (keys) de los archivos en el bucket, organizadas para leerse igual que
# la app: clínica → paciente → expediente → archivos.
#
#   <org_id>/logo/<token>
#   <org_id>/pacientes/<patient_id>/expedientes/<medical_record_id>/<token>
#
# Sólo ids (nunca nombres de clínicas ni pacientes) y el archivo con un token
# aleatorio: el nombre original vive en la base (blob.filename) y es el que ve
# el usuario al descargar.
module StorageKeys
  module_function

  def logo(organization)
    "#{organization.id}/logo/#{token}"
  end

  def medical_record_attachment(record)
    "#{record.organization_id}/pacientes/#{record.patient_id}/expedientes/#{record.id}/#{token}"
  end

  # Ruta que le corresponde a un adjunto ya existente (para reorganizar).
  def for_attachment(attachment)
    case [ attachment.record_type, attachment.name ]
    when [ "Organization", "logo_file" ] then logo(attachment.record)
    when [ "MedicalRecord", "attachments" ] then medical_record_attachment(attachment.record)
    end
  end

  # Archivo subido (ActionDispatch::Http::UploadedFile) → parámetros de attach
  # con la ruta elegida.
  def upload(file, key)
    { io: file.tempfile || file, filename: file.original_filename, content_type: file.content_type, key: key }
  end

  def token
    ActiveStorage::Blob.generate_unique_secure_token
  end
end
