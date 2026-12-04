class ApplicationController < ActionController::API
  include ActsAsTenant::ControllerExtensions
  include Pundit::Authorization
  include Pagy::Backend

  include AuthCookies
  include OriginVerification

  before_action :authenticate_user!
  before_action :set_tenant
  after_action  :audit_impersonated_write

  rescue_from StandardError, with: :internal_server_error
  rescue_from Pundit::NotAuthorizedError, with: :forbidden

  private

  def authenticate_user!
    token = access_token_from_request(:tenant)

    if token.nil?
      render json: { error: "Token no proporcionado" }, status: :unauthorized
      return
    end

    payload = AccessToken.decode(token)
    if payload.nil?
      render json: { error: "Token inválido o expirado" }, status: :unauthorized
      return
    end

    # Los tokens del backoffice no sirven para la API de clínicas
    if payload["scope"] == "superadmin"
      render json: { error: "Token no válido para esta API" }, status: :unauthorized
      return
    end

    verify_trusted_origin!
    return if performed?

    org_id       = payload["org"]
    organization = Organization.find_by(slug: request.headers["X-Organization-Slug"])

    if organization.nil? || organization.id != org_id
      render json: { error: "Token no válido para esta organización" }, status: :unauthorized
      return
    end

    @current_user = User.find_by(id: payload["sub"], organization_id: org_id)

    if @current_user.nil? || !@current_user.active?
      render json: { error: "Usuario no encontrado o inactivo" }, status: :unauthorized
      return
    end

    if AccessToken.revoked_for?(payload, @current_user)
      render json: { error: "Tu sesión fue cerrada. Inicia sesión de nuevo.", code: "session_revoked" }, status: :unauthorized
      return
    end

    @access_payload = payload
    @impersonator   = ActsAsTenant.without_tenant { User.find_by(id: payload["imp"]) } if payload["imp"].present?
    touch_last_seen unless @impersonator

    # Superadmin nunca tiene restricciones de licencia
    return if @current_user.superadmin?

    if organization.suspended?
      render json: {
        error: "Licencia suspendida. Contacta al administrador para reactivar tu suscripción.",
        code: "license_suspended"
      }, status: :payment_required
      return
    end

    # Trial vencido: solo bloquea escrituras (POST, PATCH, PUT, DELETE)
    # Los GET siguen funcionando para que el usuario pueda ver sus datos
    if organization.trial_expired? && !request.get?
      render json: {
        error: "Tu período de prueba ha expirado. Solo puedes consultar información. Adquiere una suscripción para continuar.",
        code: "trial_expired"
      }, status: :payment_required
    end
  end

  # Sesión de "entrar como cliente" (emitida por un superadmin), o nil.
  def impersonator
    @impersonator
  end

  # Actualiza la última actividad como máximo cada 5 minutos (evita escrituras
  # en cada request). Alimenta el indicador de salud del cliente.
  def touch_last_seen
    return if @current_user.last_seen_at && @current_user.last_seen_at > 5.minutes.ago
    @current_user.update_column(:last_seen_at, Time.current)
  end

  # Todo lo que un superadmin modifica "como cliente" queda auditado.
  def audit_impersonated_write
    return unless @impersonator
    return if OriginVerification::SAFE_METHODS.include?(request.request_method)

    AuditLog.record!(
      action:       "impersonate.write",
      actor:        @impersonator,
      request:      request,
      organization: @current_user&.organization,
      metadata:     {
        method: request.request_method, path: request.path, status: response.status,
        as_user_id: @current_user&.id, session_log_id: @access_payload&.dig("imp_log")
      }
    )
  end

  def current_user
    @current_user
  end

  def set_tenant
    organization = find_organization

    if organization.nil?
      render json: { error: "Organización no encontrada" }, status: :not_found
      return
    end

    ActsAsTenant.current_tenant = organization
    # Set request-scoped timezone so all Time operations (slot generation,
    # comparisons, appointment display) use the org's configured timezone.
    # Falls back to the app default ('Central America') if not configured.
    Time.zone = organization.timezone.presence || Rails.application.config.time_zone
  end

  def find_organization
    slug = request.headers["X-Organization-Slug"]
    return nil if slug.blank?
    Organization.find_by(slug: slug)
  end

  def internal_server_error(error)
    Rails.logger.error error.message
    Rails.logger.error error.backtrace.join("\n")
    render json: { error: "Error interno del servidor" }, status: :internal_server_error
  end

  def forbidden
    render json: { error: "No tienes permisos para realizar esta acción" }, status: :forbidden
  end

  # Serializa configuración del plan y uso actual de la organización.
  # Compartido entre sessions_controller, organizations_controller y users_controller.
  def plan_config_for(org)
    config = PlanConfiguration.find_by(plan: org.plan)
    price_gtq, price_usd = price_for(org, config)
    {
      plan_display_name:      config&.display_name || org.plan.to_s.capitalize,
      plan_max_doctors:       org.effective_max_doctors,
      plan_max_patients:      org.effective_max_patients,
      plan_price_monthly:     price_gtq,
      plan_price_monthly_usd: price_usd,
      # Lo que paga el cliente, en su moneda de cobro (GTQ o USD).
      billing_currency:       org.billing_currency,
      billing_price_monthly:  org.billing_price({ org.plan.to_s => config }, include_trial: true),
      doctors_used:           Doctor.where(organization_id: org.id, status: 0).count,
      patients_used:          Patient.where(organization_id: org.id, status: 0).count
    }
  end

  # Precio que paga el cliente: el pactado (locked_price_monthly) o, si no hay,
  # el del catálogo del plan. Si el precio pactado en GTQ difiere del catálogo
  # y no se pactó en USD, no se muestra el USD del catálogo (no correspondería).
  def price_for(org, config)
    locked_gtq = org.locked_price_monthly.presence
    gtq = locked_gtq || config&.price_monthly
    usd = org.locked_price_monthly_usd.presence
    usd ||= config&.price_monthly_usd if locked_gtq.nil? || locked_gtq.to_f == config&.price_monthly.to_f
    [ gtq, usd ]
  end
end
