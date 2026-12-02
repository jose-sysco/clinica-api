source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4"
# Use postgresql as the database for Active Record
gem "pg", "~> 1.1"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
# gem "jbuilder"
# Use Redis adapter to run Action Cable in production
# gem "redis", ">= 4.0.1"

# Use Kredis to get higher-level data types in Redis [https://github.com/rails/kredis]
# gem "kredis"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
# gem "bcrypt", "~> 3.1.7"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
gem "image_processing", "~> 1.2"

# Almacenamiento de archivos persistente (Supabase Storage vía protocolo S3)
gem "aws-sdk-s3", require: false

# Use Rack CORS for handling Cross-Origin Resource Sharing (CORS), making cross-origin Ajax possible
# gem "rack-cors"

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false

  gem "rspec-rails"
  gem "factory_bot_rails"
  gem "faker"
  gem "rswag-specs"
  gem "dotenv-rails"
  gem "annotaterb"
end

group :test do
  gem "shoulda-matchers", "~> 6.0"
  gem "simplecov", require: false
end


# Auth
gem "devise"
gem "devise-jwt"
gem "jwt"

# Multitenant
gem "acts_as_tenant"

# Autorizacion
gem "pundit"

# Background jobs
gem "solid_queue"

# Email via Resend HTTP API
gem "resend"

# Paginacion
gem "pagy", "~> 9.0"

# CORS
gem "rack-cors"

# Generación de ZIP para exportación de datos
gem "rubyzip"

# Generación de PDFs (recetas electrónicas)
gem "prawn", "~> 2.5"
gem "prawn-table"

# Códigos QR
gem "rqrcode"

# Notificaciones push (Web Push / VAPID)
gem "webpush", "~> 1.1"

# Rate limiting
gem "rack-attack"

# Serializers
gem "jsonapi-serializer"

# Documentacion de API
gem "rswag-api"
gem "rswag-ui"

group :development do
  gem "letter_opener"
end

# MFA (TOTP) para superadmin — compatible con Google/Microsoft Authenticator
gem "rotp", "~> 6.3"
