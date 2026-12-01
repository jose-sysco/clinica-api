# Rack::Attack guarda los contadores en memoria: sin limpiarlos, los límites
# de login (5 cada 20 s) se acumulan entre tests y provocan 429 aleatorios.
RSpec.configure do |config|
  config.before(:each) { Rack::Attack.reset! }
end
