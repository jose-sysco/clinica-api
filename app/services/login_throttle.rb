# Lee y reinicia el bloqueo temporal de login por correo (Rack::Attack,
# "auth/sign_in/email": 15 intentos por hora). Lo usa soporte para desbloquear
# a un usuario sin esperar a que pase la hora.
#
# Nota: el store de Rack::Attack es MemoryStore (por proceso). Con un solo
# proceso web (Render) basta; con varios, cada proceso tiene su contador.
module LoginThrottle
  RULE   = "auth/sign_in/email".freeze
  LIMIT  = 15
  PERIOD = 1.hour.to_i

  module_function

  def attempts(email)
    cache = Rack::Attack.cache
    key = "#{cache.prefix}:#{Time.now.to_i / PERIOD}:#{RULE}:#{normalize(email)}"
    cache.store.read(key).to_i
  end

  def locked?(email)
    attempts(email) >= LIMIT
  end

  def reset!(email)
    Rack::Attack.cache.reset_count("#{RULE}:#{normalize(email)}", PERIOD)
  end

  def normalize(email)
    email.to_s.downcase.strip
  end
end
