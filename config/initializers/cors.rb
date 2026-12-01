# Be sure to restart your server when you modify this file.

# Orígenes de confianza: portal de clínicas (FRONTEND_URL) y backoffice
# (BACKOFFICE_URL). Se usan para CORS y para la verificación de Origin que
# protege contra CSRF las peticiones autenticadas con cookies.
#
# La autenticación usa cookies httpOnly, así que CORS debe permitir
# credenciales y por lo tanto NO puede usar "*": en desarrollo se aceptan
# localhost/127.0.0.1 en cualquier puerto.
production_origins = [ ENV["FRONTEND_URL"], ENV["BACKOFFICE_URL"] ]
  .compact.flat_map { |v| v.split(",") }.map { |v| v.strip.chomp("/") }.reject(&:empty?)

Rails.application.config.x.allowed_origins =
  if Rails.env.production?
    production_origins
  else
    [ %r{\Ahttps?://(localhost|127\.0\.0\.1)(:\d+)?\z} ] + production_origins
  end

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins(*Rails.application.config.x.allowed_origins)

    resource "*",
      headers: :any,
      credentials: true,
      expose: [ "Authorization" ],
      methods: [ :get, :post, :put, :patch, :delete, :options, :head ]
  end
end
