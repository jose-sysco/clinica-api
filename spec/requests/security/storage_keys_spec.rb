require "rails_helper"

# Los archivos se guardan en carpetas legibles por clínica y paciente:
#   <org_id>/logo/<token>
#   <org_id>/pacientes/<patient_id>/expedientes/<medical_record_id>/<token>
RSpec.describe "Carpetas de archivos en el almacenamiento", type: :request do
  let!(:org)     { create(:organization, :enterprise) }
  let!(:admin)   { create(:user, organization: org) }
  let!(:doctor)  { create(:doctor, organization: org) }
  let!(:owner)   { create(:owner, organization: org) }
  let!(:patient) { create(:patient, organization: org, owner: owner) }
  let(:token)    { sign_in_as(admin, org) }
  let(:headers)  { auth_headers(token, org).except("Content-Type") }
  let(:png)      { "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89".b }

  def uploaded(name, type, body)
    Rack::Test::UploadedFile.new(StringIO.new(body), type, original_filename: name)
  end

  before { ActsAsTenant.current_tenant = org }
  after  { ActsAsTenant.current_tenant = nil }

  it "el logo va a <org>/logo/ con nombre aleatorio y conserva el nombre original" do
    patch "/api/v1/organization/upload_logo", params: { logo: uploaded("logo de la clínica.png", "image/png", png) }, headers: headers
    expect(response).to have_http_status(:ok)

    blob = org.reload.logo_file.blob
    expect(blob.key).to match(%r{\A#{org.id}/logo/[a-z0-9]{28}\z})
    expect(blob.filename.to_s).to eq("logo de la clínica.png")
  end

  it "los adjuntos van a <org>/pacientes/<paciente>/expedientes/<expediente>/" do
    appointment = create(:appointment, organization: org, doctor: doctor, owner: owner, patient: patient)
    record = MedicalRecord.new(organization: org, appointment: appointment, patient: patient, doctor: doctor, diagnosis: "Control")
    record.save!(validate: false)

    post "/api/v1/medical_records/#{record.id}/attachments",
         params: { files: [ uploaded("rx_juan_perez.pdf", "application/pdf", "%PDF-1.4\n%prueba\n") ] }, headers: headers
    expect(response).to have_http_status(:created)

    blob = record.reload.attachments.first.blob
    expect(blob.key).to match(%r{\A#{org.id}/pacientes/#{patient.id}/expedientes/#{record.id}/[a-z0-9]{28}\z})
    expect(blob.key).not_to include("juan")
    expect(json.first["filename"]).to eq("rx_juan_perez.pdf")
  end
end
