module Api
  module Superadmin
    # GET /api/superadmin/overview — inicio del backoffice: el negocio de un
    # vistazo y la cola de acciones del día.
    class OverviewController < BaseController
      def show
        ActsAsTenant.without_tenant do
          now          = Time.current
          month_start  = now.beginning_of_month
          plan_configs = PlanConfiguration.all.index_by { |c| c.plan.to_s }
          customers    = Organization.customers.to_a
          health       = CustomerHealth.for(customers, now: now)
          paying       = customers.select { |o| o.active? && !o.trial? }

          mrr = paying.sum { |o| o.monthly_price(plan_configs) }.round(2)

          render json: {
            generated_at: now,
            kpis:         kpis(customers, paying, mrr, plan_configs, now),
            mrr_movements: mrr_movements(month_start, plan_configs),
            series:       series(now),
            plan_mix:     paying.group_by(&:plan).transform_values { |g| { count: g.size, mrr: g.sum { |o| o.monthly_price(plan_configs) }.round(2) } },
            health_mix:   customers.group_by { |o| health[o.id]&.level }.transform_values(&:size),
            action_queue: action_queue(customers, paying, health, plan_configs, now)
          }
        end
      end

      private

      def kpis(customers, paying, mrr, plan_configs, now)
        trials        = customers.select(&:trial?)
        trials_active = trials.count { |o| o.trial_ends_at && o.trial_ends_at >= now }

        # Conversión: organizaciones cuya prueba terminó en los últimos 90 días
        ended = customers.select { |o| o.created_at <= 15.days.ago(now) && o.created_at >= 105.days.ago(now) }
        converted = ended.count { |o| !o.trial? }

        churned_90 = LicenseChangeLog.where(created_at: 90.days.ago(now)..now)
                                     .where("change_data -> 'status' ->> 'to' IN ('suspended','inactive')")
                                     .distinct.count(:organization_id)

        period    = now.to_date.beginning_of_month
        collected = BillingRecord.where(period: period).sum(:amount_paid).to_f
        expected  = customers.select { |o| o.billable_period?(period) }.sum { |o| o.monthly_price(plan_configs) }.round(2)

        {
          mrr:                 mrr,
          arr:                 (mrr * 12).round(2),
          paying_customers:    paying.size,
          arpa:                paying.any? ? (mrr / paying.size).round(2) : 0,
          customers_total:     customers.size,
          trials_active:       trials_active,
          trial_conversion_90d: ended.any? ? (converted.to_f / ended.size * 100).round(1) : nil,
          churned_90d:         churned_90,
          suspended:           customers.count(&:suspended?),
          collected_month:     collected.round(2),
          expected_month:      expected,
          collection_rate:     expected.positive? ? (collected / expected * 100).round(1) : nil
        }
      end

      # Movimientos de MRR del mes a partir de la bitácora de licencias.
      def mrr_movements(month_start, plan_configs)
        moves = { new: 0.0, expansion: 0.0, contraction: 0.0, churn: 0.0 }
        price = ->(plan) { plan_configs[plan.to_s]&.price_monthly.to_f }

        LicenseChangeLog.where(created_at: month_start..).find_each do |log|
          data = log.change_data || {}
          if (plan = data["plan"])
            from, to = plan["from"], plan["to"]
            if from == "trial" && to != "trial"
              moves[:new] += price.call(to)
            elsif from != "trial" && to != "trial"
              delta = price.call(to) - price.call(from)
              delta.positive? ? moves[:expansion] += delta : moves[:contraction] += delta.abs
            end
          end
          if (status = data["status"]) && %w[suspended inactive].include?(status["to"]) && status["from"] == "active"
            org = log.organization
            moves[:churn] += org.monthly_price(plan_configs) if org
          end
        end

        moves.transform_values { |v| v.round(2) }.merge(net: (moves[:new] + moves[:expansion] - moves[:contraction] - moves[:churn]).round(2))
      end

      # Últimos 12 meses: cobrado, altas de clientes y citas en la plataforma.
      def series(now)
        months = (0..11).map { |i| (now - i.months).to_date.beginning_of_month }.reverse
        range  = months.first..now

        collected = BillingRecord.where(period: months).group(:period).sum(:amount_paid)
        signups   = Organization.customers.where(created_at: range)
                                .group(Arel.sql("DATE_TRUNC('month', created_at)::date")).count
        appts     = Appointment.where(created_at: range)
                               .group(Arel.sql("DATE_TRUNC('month', created_at)::date")).count

        months.map do |m|
          { month: m.strftime("%Y-%m"), collected: collected[m].to_f.round(2),
            signups: signups[m].to_i, appointments: appts[m].to_i }
        end
      end

      def action_queue(customers, paying, health, plan_configs, now)
        period   = now.to_date.beginning_of_month
        paid_ids = BillingRecord.where(period: period).pluck(:organization_id).to_set
        brief    = ->(o, extra = {}) { { id: o.id, name: o.name, plan: o.plan, phone: o.phone, email: o.email }.merge(extra) }

        {
          trials_expiring: customers.select { |o| o.trial? && o.trial_ends_at&.between?(now, 7.days.from_now(now)) }
                                    .sort_by(&:trial_ends_at)
                                    .map { |o| brief.call(o, trial_ends_at: o.trial_ends_at, health: health[o.id]&.score) },
          unpaid: paying.select { |o| o.billable_period?(period) && !paid_ids.include?(o.id) }
                        .map { |o| brief.call(o, amount: o.monthly_price(plan_configs)) },
          at_risk: paying.select { |o| health[o.id]&.level == "risk" }
                         .sort_by { |o| health[o.id].score }
                         .map { |o| brief.call(o, health: health[o.id].score, last_activity_at: health[o.id].last_activity_at) },
          inactive_paying: paying.select { |o| (h = health[o.id]) && (h.last_activity_at.nil? || h.last_activity_at < 14.days.ago(now)) }
                                 .map { |o| brief.call(o, last_activity_at: health[o.id].last_activity_at) },
          tasks_due: CustomerNote.open_tasks.where("due_on IS NULL OR due_on <= ?", 3.days.from_now(now).to_date)
                                 .includes(:organization, :author).order(Arel.sql("due_on ASC NULLS LAST")).limit(30)
                                 .map { |n| { id: n.id, body: n.body, due_on: n.due_on, organization_id: n.organization_id,
                                              organization_name: n.organization&.name, author: n.author&.full_name } }
        }
      end
    end
  end
end
