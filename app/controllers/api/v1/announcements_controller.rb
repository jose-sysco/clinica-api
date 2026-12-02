module Api
  module V1
    # Avisos vigentes del equipo Agendia para la clínica actual.
    class AnnouncementsController < ApplicationController
      def index
        org  = ActsAsTenant.current_tenant
        list = ActsAsTenant.without_tenant { Announcement.for_organization(org).limit(5).to_a }
        render json: {
          data: list.map do |a|
            { id: a.id, title: a.title, body: a.body, level: a.level, dismissible: a.dismissible,
              starts_at: a.starts_at, ends_at: a.ends_at }
          end
        }
      end
    end
  end
end
