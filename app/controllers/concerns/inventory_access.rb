# Control de acceso del módulo de inventario (antes no tenía ninguno: bastaba
# con estar autenticado, sin importar el plan ni el rol).
#
# - Plan: requiere la función "inventory" (plan Empresarial).
# - Rol: sólo administradores; los doctores pueden usar el buscador de
#   productos (acciones listadas en inventory_doctor_actions) al registrar
#   una consulta. El descuento de stock en consultas lo hace el servidor.
module InventoryAccess
  extend ActiveSupport::Concern

  included do
    class_attribute :inventory_doctor_actions, default: []
    before_action :require_inventory_feature!
    before_action :require_inventory_role!
  end

  private

  def require_inventory_feature!
    return if ActsAsTenant.current_tenant&.enabled_features&.include?("inventory")

    render json: { error: "El inventario no está disponible en tu plan actual.", code: "feature_not_available" },
           status: :payment_required
  end

  def require_inventory_role!
    return if current_user&.admin? || current_user&.superadmin?
    return if current_user&.doctor? && inventory_doctor_actions.include?(action_name.to_sym)

    render json: { error: "No tienes permisos para realizar esta acción" }, status: :forbidden
  end
end
