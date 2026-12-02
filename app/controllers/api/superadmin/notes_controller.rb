module Api
  module Superadmin
    # Notas y tareas internas por cliente.
    class NotesController < BaseController
      before_action :load_note, only: %i[update destroy]

      # GET /api/superadmin/tasks — tareas abiertas de todos los clientes
      def tasks
        notes = ActsAsTenant.without_tenant do
          CustomerNote.open_tasks.includes(:organization, :author).order(Arel.sql("due_on ASC NULLS LAST"), :created_at).limit(200).to_a
        end
        render json: { data: notes.map { |n| note_json(n) } }
      end

      # POST /api/superadmin/customers/:customer_id/notes
      def create
        note = ActsAsTenant.without_tenant do
          org = Organization.customers.find(params[:customer_id])
          org.customer_notes.create!(note_params.merge(author: current_user))
        end
        audit_summary!("#{note_kind(note)}: #{note.body.to_s.truncate(120)}")
        render json: note_json(note), status: :created
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Cliente no encontrado" }, status: :not_found
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      # PATCH /api/superadmin/customers/:customer_id/notes/:id
      def update
        attrs = note_params.to_h
        attrs[:completed_at] = ActiveModel::Type::Boolean.new.cast(params[:completed]) ? Time.current : nil if params.key?(:completed)
        was_done = @note.completed_at.present?
        ActsAsTenant.without_tenant { @note.update!(attrs) }
        verb = if params.key?(:completed) && was_done != @note.completed_at.present?
                 @note.completed_at ? "completada" : "reabierta"
        elsif params.key?(:pinned) && attrs.keys == [ "pinned" ]
                 @note.pinned ? "fijada" : "desfijada"
        else
                 "editada"
        end
        audit_summary!("#{note_kind(@note)} #{verb}: #{@note.body.to_s.truncate(120)}")
        render json: note_json(@note)
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      def destroy
        audit_summary!("#{note_kind(@note)} eliminada: #{@note.body.to_s.truncate(120)}")
        ActsAsTenant.without_tenant { @note.destroy! }
        head :no_content
      end

      private

      def note_kind(note)
        note.due_on.present? || note.kind.to_s == "task" ? "Tarea" : "Nota"
      end

      def load_note
        @note = ActsAsTenant.without_tenant do
          CustomerNote.find_by(id: params[:id], organization_id: params[:customer_id])
        end
        render json: { error: "Nota no encontrada" }, status: :not_found unless @note
      end

      def note_params
        params.permit(:body, :kind, :pinned, :due_on)
      end

      def note_json(note)
        { id: note.id, kind: note.kind, body: note.body, pinned: note.pinned, due_on: note.due_on,
          completed_at: note.completed_at, author: note.author&.full_name, created_at: note.created_at,
          organization_id: note.organization_id, organization_name: note.organization&.name }
      end
    end
  end
end
