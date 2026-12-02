module Api
  module Superadmin
    class SalespersonsController < BaseController
      before_action -> { require_backoffice_role!(:owner, :finance, :sales) }, only: :index
      before_action -> { require_backoffice_role!(:owner, :finance) }, except: :index

      def index
        salespersons = Salesperson.order(:name)
        render json: salespersons.map { |s| salesperson_json(s) }
      end

      def create
        sp = Salesperson.new(salesperson_params)
        sp.save!
        audit_summary!("Vendedor nuevo: #{sp.name}")
        render json: salesperson_json(sp), status: :created
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      def update
        sp = Salesperson.find(params[:id])
        sp.update!(salesperson_params)
        changed = sp.saved_changes.keys - %w[updated_at]
        audit_summary!("Vendedor #{sp.name}: #{changed.any? ? "cambió #{changed.map { |c| SALESPERSON_FIELDS.fetch(c, c) }.join(', ')}" : 'sin cambios'}")
        render json: salesperson_json(sp)
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      def destroy
        sp = Salesperson.find(params[:id])
        sp.update!(active: false)
        audit_summary!("Vendedor desactivado: #{sp.name}")
        render json: salesperson_json(sp)
      end

      private

      SALESPERSON_FIELDS = { "name" => "nombre", "email" => "correo", "phone" => "teléfono",
                             "active" => "estado", "commission_by_plan" => "comisiones" }.freeze

      def salesperson_params
        base = params.permit(:name, :email, :phone, :active)
        if params[:commission_by_plan].present?
          base[:commission_by_plan] = params[:commission_by_plan]
            .to_unsafe_h
            .slice("basic", "professional", "enterprise")
            .transform_values { |v| v.to_f.round(2) }
        end
        base
      end

      def salesperson_json(sp)
        {
          id:                  sp.id,
          name:                sp.name,
          email:               sp.email,
          phone:               sp.phone,
          commission_by_plan:  sp.commission_by_plan,
          active:              sp.active,
          organizations_count: ActsAsTenant.without_tenant { sp.organizations.where(status: :active).where.not(plan: :trial).count },
          created_at:          sp.created_at
        }
      end
    end
  end
end
