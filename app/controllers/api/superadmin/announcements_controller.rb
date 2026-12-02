module Api
  module Superadmin
    # Avisos para las clínicas (mantenimientos, novedades) que aparecen dentro
    # del portal durante la ventana de publicación.
    class AnnouncementsController < BaseController
      before_action -> { require_backoffice_role!(:owner, :support) }, except: :index
      before_action :load_announcement, only: %i[update destroy]

      LEVEL_ES = { "info" => "informativo", "warning" => "importante", "critical" => "crítico" }.freeze

      def index
        list = Announcement.includes(:created_by).order(starts_at: :desc).limit(200)
        orgs = Organization.where(id: list.flat_map(&:organization_ids).uniq).pluck(:id, :name).to_h
        render json: { data: list.map { |a| announcement_json(a, orgs) } }
      end

      def create
        announcement = Announcement.new(announcement_params.merge(created_by: current_user))
        announcement.starts_at ||= Time.current
        announcement.save!
        audit_summary!("Aviso #{LEVEL_ES[announcement.level]}: “#{announcement.title}” · #{audience(announcement)}")
        render json: announcement_json(announcement), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      def update
        @announcement.update!(announcement_params)
        changed = @announcement.saved_changes.keys - %w[updated_at]
        audit_summary!("Aviso “#{@announcement.title}”: cambió #{changed.join(', ').presence || 'nada'}")
        render json: announcement_json(@announcement)
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # DELETE: si ya se mostró, se finaliza (queda en el historial); si estaba
      # programado y nunca se publicó, se elimina.
      def destroy
        if @announcement.starts_at > Time.current
          @announcement.destroy!
          audit_summary!("Aviso programado eliminado: “#{@announcement.title}”")
        else
          @announcement.update!(ends_at: Time.current)
          audit_summary!("Aviso finalizado: “#{@announcement.title}”")
        end
        head :no_content
      end

      private

      def load_announcement
        @announcement = Announcement.find_by(id: params[:id])
        render json: { error: "Aviso no encontrado" }, status: :not_found unless @announcement
      end

      def announcement_params
        params.permit(:title, :body, :level, :starts_at, :ends_at, :dismissible, target_plans: [], organization_ids: [])
      end

      def audience(a)
        return "#{a.organization_ids.size} clínica(s)" if a.organization_ids.any?
        return "planes #{a.target_plans.join(', ')}" if a.target_plans.any?

        "todas las clínicas"
      end

      def announcement_json(a, orgs = nil)
        orgs ||= Organization.where(id: a.organization_ids).pluck(:id, :name).to_h
        {
          id: a.id, title: a.title, body: a.body, level: a.level, starts_at: a.starts_at, ends_at: a.ends_at,
          dismissible: a.dismissible, target_plans: a.target_plans, state: a.state,
          organizations: a.organization_ids.map { |id| { id: id, name: orgs[id] } },
          created_by: a.created_by&.email, created_at: a.created_at
        }
      end
    end
  end
end
