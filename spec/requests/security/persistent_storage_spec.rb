require "rails_helper"

# En producción (Render) el disco se borra en cada deploy: sin almacenamiento
# externo no se aceptan archivos, para no perderlos en silencio.
RSpec.describe "Almacenamiento persistente de archivos", type: :request do
  let!(:org)   { ActsAsTenant.without_tenant { create(:organization, :enterprise) } }
  let!(:admin) { ActsAsTenant.without_tenant { create(:user, organization: org) } }
  let(:token)  { sign_in_as(admin, org) }
  let(:logo)   { Rack::Test::UploadedFile.new(StringIO.new("\x89PNG\r\n\x1a\n"), "image/png", original_filename: "logo.png") }

  it "rechaza subir el logo si producción usa el disco local" do
    allow(PersistentStorage).to receive(:ephemeral?).and_return(true)
    patch "/api/v1/organization/upload_logo", params: { logo: logo },
                                              headers: auth_headers(token, org).except("Content-Type")
    expect(response).to have_http_status(:service_unavailable)
    expect(json["code"]).to eq("storage_unavailable")
    expect(org.reload.logo_file).not_to be_attached
  end

  it "sólo se considera efímero el disco local en producción" do
    expect(PersistentStorage.ephemeral?).to be(false) # entorno de test
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(Rails.application.config.active_storage).to receive(:service).and_return(:local)
    expect(PersistentStorage.ephemeral?).to be(true)
    allow(Rails.application.config.active_storage).to receive(:service).and_return(:supabase)
    expect(PersistentStorage.ephemeral?).to be(false)
  end

  it "el servicio de Supabase se arma como S3 con endpoint propio y path style" do
    env = { "STORAGE_ENDPOINT" => "https://proyecto.supabase.co/storage/v1/s3", "STORAGE_REGION" => "us-east-2",
            "STORAGE_BUCKET" => "agendia-files", "STORAGE_ACCESS_KEY_ID" => "id", "STORAGE_SECRET_ACCESS_KEY" => "secret" }
    stub_const("ENV", ENV.to_h.merge(env))
    configs = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/storage.yml"))
    service = ActiveStorage::Service.configure(:supabase, configs)

    expect(service).to be_a(ActiveStorage::Service::S3Service)
    expect(service.bucket.name).to eq("agendia-files")
    client = service.client.client
    expect(client.config.endpoint.to_s).to eq("https://proyecto.supabase.co/storage/v1/s3")
    expect(client.config.region).to eq("us-east-2")
    expect(client.config.force_path_style).to be(true)
  end
end
