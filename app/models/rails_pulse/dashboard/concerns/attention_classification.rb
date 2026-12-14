module RailsPulse
  module Dashboard
    module Concerns
      # How a route, query or job earns a place in a needs-attention list,
      # shared by the dashboard panel (NeedsAttention, over the selected
      # window) and the API's PeriodInsights (over one summary period) so the
      # two never disagree about what is critical.
      #
      # Each classify method takes the subject's attention lines
      # (Thresholds.attention_lines) and returns nil for something healthy,
      # otherwise [severity, reason, metric, metric_sub, sort_score].
      module AttentionClassification
        include ThresholdConstants

        private

        # `span` finishes the error-rate reason: "this week", "this period".
        def classify_route(p95, total, errors, error_rate, span, lines)
          if p95 >= lines[:critical] || error_rate >= CRITICAL_ERROR_RATE
            if error_rate >= CRITICAL_ERROR_RATE
              [ :critical,
                "#{error_rate}% error rate · #{total} requests #{span}",
                "#{errors} #{"error".pluralize(errors)}",
                "P95 #{p95.round(0).to_i}ms",
                errors * total.to_f ]
            else
              [ :critical,
                slow_reason(p95, lines) { "#{p95.round(0).to_i}ms P95 · exceeds #{lines[:critical].round}ms threshold" },
                "#{p95.round(0).to_i}ms P95",
                "#{total} requests",
                p95 ]
            end
          elsif p95 >= lines[:warning] || error_rate >= WARNING_ERROR_RATE
            if error_rate >= WARNING_ERROR_RATE && p95 < lines[:warning]
              [ :warning,
                "#{error_rate}% error rate · #{total} requests #{span}",
                "#{errors} #{"error".pluralize(errors)}",
                "P95 #{p95.round(0).to_i}ms",
                errors * total.to_f ]
            else
              [ :warning,
                slow_reason(p95, lines) do
                  "#{p95.round(0).to_i}ms P95 · #{error_rate > 0 ? "#{error_rate}% error rate" : "above slow threshold"}"
                end,
                "#{p95.round(0).to_i}ms P95",
                "#{total} requests",
                p95 ]
            end
          end
        end

        def classify_query(p95, count, lines)
          if p95 >= lines[:critical]
            severity = :critical
            reason   = slow_reason(p95, lines) { "#{p95.round(0).to_i}ms P95 · exceeds #{lines[:critical].round}ms threshold" }
          elsif p95 >= lines[:warning]
            severity = :warning
            reason   = slow_reason(p95, lines) { "#{p95.round(0).to_i}ms P95 · above #{lines[:warning].round}ms slow threshold" }
          else
            return
          end

          [ severity, reason, "#{p95.round(0).to_i}ms P95", "#{count} execution#{count == 1 ? "" : "s"}", p95 ]
        end

        def classify_job(failure_rate, p95, runs, failures, queue, lines)
          if failure_rate >= CRITICAL_JOB_FAILURE_RATE || p95 >= lines[:critical]
            if failure_rate >= CRITICAL_JOB_FAILURE_RATE
              [ :critical,
                "#{queue} queue · #{failure_rate}% failure rate",
                "#{failures} / #{runs} failed",
                "P95 #{p95.round(0).to_i}ms",
                failures * runs.to_f ]
            else
              [ :critical,
                slow_reason(p95, lines) { "P95 #{p95.round(0).to_i}ms · exceeds #{lines[:critical].round}ms threshold" },
                "#{p95.round(0).to_i}ms P95",
                "#{runs} runs",
                p95 ]
            end
          elsif failure_rate >= WARNING_JOB_FAILURE_RATE || p95 >= lines[:warning]
            if failure_rate >= WARNING_JOB_FAILURE_RATE
              [ :warning,
                "#{queue} queue · #{failure_rate}% failure rate",
                "#{failures} / #{runs} failed",
                "P95 #{p95.round(0).to_i}ms",
                failures * runs.to_f ]
            else
              [ :warning,
                slow_reason(p95, lines) { "P95 #{p95.round(0).to_i}ms · above slow threshold" },
                "#{p95.round(0).to_i}ms P95",
                "#{runs} runs",
                p95 ]
            end
          end
        end

        # Under auto lines the reason says how far past its own normal the
        # subject is; fixed lines keep the block's wording.
        def slow_reason(p95, lines)
          return yield unless lines[:usual]

          "#{p95.round(0).to_i}ms P95 · #{(p95 / lines[:usual]).round(1)}× its usual #{lines[:usual].round}ms"
        end

        def truncate_sql(sql)
          return "" if sql.blank?
          cleaned = sql.gsub(/\s+/, " ").strip
          cleaned.length > 80 ? "#{cleaned[0..79]}..." : cleaned
        end
      end
    end
  end
end
