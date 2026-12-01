# Datos compartidos por los specs de documentación (rswag, spec/integration):
# una clínica con admin, doctor con horario, tutor, paciente y una cita.
RSpec.shared_context "swagger api" do
  let(:org)     { ActsAsTenant.without_tenant { create(:organization, :professional) } }
  let(:admin)   { ActsAsTenant.with_tenant(org) { create(:user, organization: org) } }
  let(:doctor)  { ActsAsTenant.with_tenant(org) { create(:doctor, organization: org) } }
  let(:owner)   { ActsAsTenant.with_tenant(org) { create(:owner, organization: org) } }
  let(:patient) { ActsAsTenant.with_tenant(org) { create(:patient, organization: org, owner: owner) } }
  let(:next_monday) do
    today = Date.current
    today + ((1 - today.wday) % 7).then { |d| d.zero? ? 7 : d }
  end
  let(:slot_at) { Time.zone.parse("#{next_monday} 10:00") }
  let(:appointment) do
    ActsAsTenant.with_tenant(org) do
      create(:appointment, organization: org, doctor: doctor, owner: owner, patient: patient,
                           scheduled_at: slot_at, ends_at: slot_at + 30.minutes)
    end
  end

  before do
    ActsAsTenant.with_tenant(org) { create(:schedule, organization: org, doctor: doctor, day_of_week: :monday) }
  end

  let(:'X-Organization-Slug') { org.slug }
  let(:Authorization)         { "Bearer #{sign_in_as(admin, org)}" }
end
