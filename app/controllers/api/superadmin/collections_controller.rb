module Api
  module Superadmin
    # Cobros: qué debe cada cliente de pago en los últimos meses y antigüedad.
    class CollectionsController < BaseController
      before_action -> { require_backoffice_role!(:owner, :finance) }

      # GET /api/superadmin/collections?months=6
      def index
        months_back = params[:months].to_i.positive? ? params[:months].to_i.clamp(1, 24) : 6

        ActsAsTenant.without_tenant do
          plan_configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
          current      = Date.current.beginning_of_month
          periods      = (0...months_back).map { |i| current << i }.reverse
          orgs         = Organization.customers.where.not(plan: :trial).where.not(status: :inactive).order(:name).to_a
          records      = BillingRecord.where(organization_id: orgs.map(&:id), period: periods)
                                      .group_by(&:organization_id)

          rows = orgs.map do |org|
            price     = org.billing_price(plan_configs)
            paid      = (records[org.id] || []).index_by(&:period)
            billable  = periods.select { |p| org.billable_period?(p) }
            due       = billable.reject { |p| paid.key?(p) }
            oldest    = due.min
            days_late = oldest ? (Date.current - oldest).to_i : 0

            {
              id: org.id, name: org.name, plan: org.plan, status: org.status, email: org.email, phone: org.phone,
              monthly_price: price,
              currency: org.billing_currency,
              billing_starts_on: org.billing_starts_on,
              months: periods.map do |p|
                { period: p.strftime("%Y-%m"), paid: paid[p]&.amount_paid&.to_f,
                  billable: billable.include?(p), due: billable.include?(p) && !paid.key?(p) }
              end,
              months_due: due.size,
              amount_due: (due.size * price).round(2),
              bucket: if due.empty? then "current"
                      elsif days_late <= 30 then "1_30"
                      elsif days_late <= 60 then "31_60"
                      elsif days_late <= 90 then "61_90"
                      else "90_plus"
                      end
            }
          end

          # Montos en GTQ (amount / total_due) y, aparte, los de clientes en USD.
          sum_in = ->(group, cur) { group.select { |r| r[:currency] == cur }.sum { |r| r[:amount_due] }.round(2) }
          aging  = rows.group_by { |r| r[:bucket] }.transform_values do |g|
            { count: g.size, amount: sum_in.(g, "GTQ"), amount_usd: sum_in.(g, "USD") }
          end

          render json: { periods: periods.map { |p| p.strftime("%Y-%m") }, aging: aging,
                         total_due: sum_in.(rows, "GTQ"), total_due_usd: sum_in.(rows, "USD"), data: rows }
        end
      end
    end
  end
end
