module Api
  module Superadmin
    class PlanConfigurationsController < BaseController
      before_action -> { require_backoffice_role!(:owner) }, only: :update

      def index
        ActsAsTenant.without_tenant do
          configs = PlanConfiguration.order(:plan)
          @customers_by_plan = Organization.customers.where.not(status: :inactive).group(:plan).count
          render json: {
            plans:     configs.map { |c| config_json(c) },
            features:  PlanConfiguration::FEATURES,
            always_on: PlanConfiguration::ALWAYS_ON
          }
        end
      end

      def update
        ActsAsTenant.without_tenant do
          config = PlanConfiguration.find(params[:id])

          attrs = {}
          attrs[:features]           = Array(params[:features])      if params.key?(:features)
          attrs[:name]               = params[:name]               if params[:name].present?
          attrs[:display_name]       = params[:display_name]       if params.key?(:display_name)
          attrs[:price_monthly]      = params[:price_monthly]      if params.key?(:price_monthly)
          attrs[:price_monthly_usd]  = params[:price_monthly_usd]  if params.key?(:price_monthly_usd)
          attrs[:max_doctors]        = params[:max_doctors]        if params.key?(:max_doctors)
          attrs[:max_patients]       = params[:max_patients]       if params.key?(:max_patients)

          before = config.attributes.slice("features", "price_monthly", "price_monthly_usd", "max_doctors", "max_patients")
          config.update!(attrs)
          audit_summary!(plan_change_summary(config, before))
          @customers_by_plan = Organization.customers.where.not(status: :inactive).group(:plan).count
          render json: config_json(config)
        end
      rescue ActiveRecord::RecordInvalid => e
        render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
      end

      private

      PLAN_NAMES = { "trial" => "Trial", "basic" => "Básico", "professional" => "Profesional",
                     "enterprise" => "Empresarial" }.freeze

      def plan_change_summary(config, before)
        label   = ->(key) { PlanConfiguration::FEATURES.dig(key, :label) || key }
        old_f   = Array(before["features"])
        new_f   = Array(config.features)
        parts   = (new_f - old_f).map { |f| "+#{label.(f)}" } + (old_f - new_f).map { |f| "−#{label.(f)}" }

        if before["price_monthly"].to_f != config.price_monthly.to_f
          parts << "precio #{audit_money(before['price_monthly'])} → #{audit_money(config.price_monthly)}"
        end
        if before["price_monthly_usd"].to_f != config.price_monthly_usd.to_f
          parts << "precio USD #{audit_money(before['price_monthly_usd'], 'USD')} → #{audit_money(config.price_monthly_usd, 'USD')}"
        end
        { "max_doctors" => "doctores", "max_patients" => "pacientes" }.each do |attr, name|
          old_v, new_v = before[attr], config.public_send(attr)
          parts << "máx. #{name} #{old_v || 'sin límite'} → #{new_v || 'sin límite'}" if old_v != new_v
        end

        "Plan #{PLAN_NAMES.fetch(config.plan, config.name)}: #{parts.any? ? parts.join(', ') : 'sin cambios'}"
      end

      def config_json(config)
        {
          id:                config.id,
          plan:              config.plan,
          name:              config.name,
          display_name:      config.display_name,
          price_monthly:     config.price_monthly.to_f,
          price_monthly_usd: config.price_monthly_usd.to_f,
          max_doctors:       config.max_doctors,
          max_patients:      config.max_patients,
          features:          config.features,
          customers_count:   @customers_by_plan ? @customers_by_plan[config.plan].to_i : nil
        }
      end
    end
  end
end
