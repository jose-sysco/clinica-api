namespace :storage do
  desc "Prueba el almacenamiento de Supabase (STORAGE_*): sube, lee, firma una URL y borra un archivo"
  task check: :environment do
    missing = %w[STORAGE_ENDPOINT STORAGE_ACCESS_KEY_ID STORAGE_SECRET_ACCESS_KEY STORAGE_BUCKET].reject { |k| ENV[k].present? }
    abort "Faltan variables: #{missing.join(', ')}" if missing.any?

    configs = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/storage.yml"))
    service = ActiveStorage::Service.configure(:supabase, configs)
    key     = "healthcheck/#{SecureRandom.hex(8)}.txt"
    body    = "agendia #{Time.current.iso8601}"

    print "Subiendo #{key} al bucket #{service.bucket.name}… "
    service.upload(key, StringIO.new(body), checksum: OpenSSL::Digest::MD5.base64digest(body), content_type: "text/plain")
    puts "OK"

    print "Leyendo… "
    abort "el contenido no coincide" unless service.download(key) == body
    puts "OK"

    print "URL firmada (lo que recibe el navegador)… "
    url = service.url(key, expires_in: 1.minute, disposition: :inline, filename: ActiveStorage::Filename.new("prueba.txt"),
                           content_type: "text/plain")
    res = Net::HTTP.get_response(URI(url))
    abort "respondió #{res.code}: #{res.body.to_s.first(200)}" unless res.is_a?(Net::HTTPSuccess) && res.body == body
    puts "OK (#{res.code})"

    print "Acceso sin firma (debe estar bloqueado: bucket privado)… "
    public_url = "#{ENV['STORAGE_ENDPOINT'].sub(%r{/s3/?\z}, '')}/object/public/#{service.bucket.name}/#{key}"
    anon = Net::HTTP.get_response(URI(public_url))
    puts anon.is_a?(Net::HTTPSuccess) ? "⚠️  ACCESIBLE (#{anon.code}): marca el bucket como privado" : "bloqueado (#{anon.code}) OK"

    service.delete(key)
    puts "Borrado. Todo listo: el almacenamiento funciona."
  end
end
