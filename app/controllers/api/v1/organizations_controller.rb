module Api
  module V1
    class OrganizationsController < BaseController
      LOGO_CONTENT_TYPES = %w[image/png image/jpeg image/webp image/svg+xml].freeze

      skip_before_action :authenticate_user!, only: [ :create ]
      skip_before_action :set_tenant,         only: [ :create ]

      include PersistentStorage
      before_action :require_persistent_storage!, only: :upload_logo

      def show
        authorize ActsAsTenant.current_tenant, policy_class: OrganizationPolicy
        render json: organization_json(ActsAsTenant.current_tenant)
      end

      def create
        organization = Organization.new(organization_params)
        organization.save!
        render json: organization_json(organization), status: :created
      end

      def update
        authorize ActsAsTenant.current_tenant, policy_class: OrganizationPolicy
        attrs = organization_params
        org   = ActsAsTenant.current_tenant
        # Sólo se rechaza si intenta PONER una marca distinta: el formulario
        # reenvía los valores actuales y quitar la marca siempre se permite.
        branding_change = %i[primary_color logo].any? do |k|
          attrs.key?(k) && attrs[k].present? && attrs[k].to_s != org.public_send(k).to_s
        end
        if branding_change && !org.feature?("custom_branding")
          render json: branding_unavailable, status: :payment_required
          return
        end
        ActsAsTenant.current_tenant.update!(attrs)
        render json: organization_json(ActsAsTenant.current_tenant)
      end

      # PATCH /api/v1/organization/upload_logo
      def upload_logo
        org = ActsAsTenant.current_tenant
        authorize org, policy_class: OrganizationPolicy

        unless org.feature?("custom_branding")
          render json: branding_unavailable, status: :payment_required
          return
        end

        file = params[:logo]

        unless file.present?
          render json: { error: "No se recibió ningún archivo" }, status: :unprocessable_entity
          return
        end

        # El content_type que envía el cliente se puede falsificar (p. ej. un
        # .php renombrado a .png): se detecta el tipo real leyendo los bytes.
        detected_type = Marcel::MimeType.for(file.tempfile, name: file.original_filename)
        unless LOGO_CONTENT_TYPES.include?(detected_type)
          render json: { error: "El archivo debe ser una imagen (PNG, JPG, SVG, WebP)" }, status: :unprocessable_entity
          return
        end

        if file.size > 2.megabytes
          render json: { error: "La imagen no puede superar los 2 MB" }, status: :unprocessable_entity
          return
        end

        org.logo_file.attach(StorageKeys.upload(file, StorageKeys.logo(org)))

        render json: {
          logo_url: rails_blob_url(org.logo_file, host: request.base_url)
        }, status: :ok
      end

      private

      def branding_unavailable
        { error: "La marca personalizada no está disponible en tu plan actual.", code: "feature_not_available" }
      end

      def organization_params
        params.require(:organization).permit(
          :name, :phone, :address, :city, :country,
          :timezone, :logo, :clinic_type, :primary_color, :listed
        )
      end

      def organization_json(org)
        {
          id:                   org.id,
          name:                 org.name,
          slug:                 org.slug,
          subdomain:            org.subdomain,
          email:                org.email,
          phone:                org.phone,
          address:              org.address,
          city:                 org.city,
          country:              org.country,
          timezone:             org.timezone,
          clinic_type:          org.clinic_type,
          status:               org.status,
          plan:                 org.plan,
          trial_ends_at:        org.trial_ends_at,
          trial_days_remaining: org.trial_days_remaining,
          trial_expired:        org.trial_expired?,
          on_trial:             org.trial?,
          features:             org.enabled_features,
          logo_url:             org.logo_file.attached? \
                                  ? rails_blob_url(org.logo_file, host: request.base_url) \
                                  : org.logo,
          primary_color:        org.primary_color,
          listed:               org.listed
        }.merge(plan_config_for(org))
      end
    end
  end
end
