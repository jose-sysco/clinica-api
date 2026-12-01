# Secreto único para firmar y verificar los JWT (access tokens y devise-jwt).
#
# Se carga antes que devise.rb (orden alfabético) y todos los controladores
# leen Rails.application.config.x.jwt_secret en vez de ENV/credentials.
#
# Un secreto vacío permitiría falsificar tokens (ver GHSA "empty-key HMAC
# bypass" en ruby-jwt), así que en producción la app NO arranca sin uno válido.
# Generar uno con: bin/rails secret
jwt_secret = ENV["DEVISE_JWT_SECRET_KEY"].presence ||
             Rails.application.credentials.devise_jwt_secret_key.presence

if Rails.env.production? && (jwt_secret.nil? || jwt_secret.length < 32)
  raise "DEVISE_JWT_SECRET_KEY no está definido o tiene menos de 32 caracteres. " \
        "Configúralo en las variables de entorno (Render) antes de desplegar."
end

Rails.application.config.x.jwt_secret = jwt_secret
