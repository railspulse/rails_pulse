module RailsPulse
  module StatusHelper
    def operation_status_indicator(operation)
      return query_status_indicator(operation) if operation.operation_type == "sql"

      # Define operation-specific thresholds
      thresholds = case operation.operation_type
      when "template", "partial", "layout", "collection"
        { slow: 50, very_slow: 150, critical: 300 }
      when "controller"
        { slow: 200, very_slow: 500, critical: 1000 }
      when "cache_read", "cache_write"
        { slow: 10, very_slow: 50, critical: 100 }
      when "http"
        { slow: 500, very_slow: 1000, critical: 3000 }
      when "job"
        { slow: 1000, very_slow: 5000, critical: 10000 }
      when "mailer"
        { slow: 500, very_slow: 2000, critical: 5000 }
      when "storage"
        { slow: 500, very_slow: 1000, critical: 3000 }
      else
        { slow: 100, very_slow: 300, critical: 1000 }
      end

      duration = operation.duration.to_f
      status_value = case duration
      when 0...thresholds[:slow]
        0 # Healthy
      when thresholds[:slow]...thresholds[:very_slow]
        1 # Warning
      when thresholds[:very_slow]...thresholds[:critical]
        2 # Slow
      else
        3 # Critical
      end

      case status_value
      when 0
        # Healthy operations show no icon to reduce visual clutter
        ""
      when 1
        content_tag(
          :span,
          lucide_icon("alert-triangle", width: "16", height: "16", class: "text-yellow-600"),
          title: "Warning - Operation time > #{thresholds[:slow]} ms"
        )
      when 2
        content_tag(
          :span,
          lucide_icon("alert-circle", width: "16", height: "16", class: "text-orange-600"),
          title: "Slow - Operation time > #{thresholds[:very_slow]} ms"
        )
      when 3
        content_tag(
          :span,
          lucide_icon("x-circle", width: "16", height: "16", class: "text-red-600"),
          title: "Critical - Operation time > #{thresholds[:critical]} ms"
        )
      else
        content_tag(
          :span,
          lucide_icon("help-circle", width: "16", height: "16", class: "text-gray-400"),
          title: "Unknown status"
        )
      end
    end

    QUERY_STATUS_ICONS = {
      slow: [ "Slow", "alert-triangle", "text-yellow-600" ],
      very_slow: [ "Very slow", "alert-circle", "text-orange-600" ],
      critical: [ "Critical", "x-circle", "text-red-600" ]
    }.freeze

    # A SQL operation is judged against its own query's lines. The tooltip
    # gives the operation's duration because the row of a repeated operation
    # shows the combined one.
    def query_status_indicator(operation)
      lines = RailsPulse::Thresholds.lines(:query, operation.query)
      reached = RailsPulse::Thresholds.line_reached(operation.duration, lines)
      return "" if reached.nil?

      label, icon, color = QUERY_STATUS_ICONS.fetch(reached)
      comparison = times_usual_text(:query, operation.duration, operation.query) || "#{reached.to_s.humanize(capitalize: false)} ≥ #{lines[reached].round}ms"
      content_tag(
        :span,
        lucide_icon(icon, width: "16", height: "16", class: color),
        title: "#{label} - #{operation.duration.to_f.round(1)} ms, #{comparison}"
      )
    end

    def operations_performance_breakdown(operations)
      return { database: 0, view: 0, application: 0, other: 0 } if operations.empty?

      total_duration = operations.sum(&:duration).to_f
      return { database: 0, view: 0, application: 0, other: 0 } if total_duration.zero?

      breakdown = operations.group_by { |op| categorize_operation(op.operation_type) }
        .transform_values { |ops| ops.sum(&:duration) }

      {
        database: ((breakdown[:database] || 0) / total_duration * 100).round(1),
        view: ((breakdown[:view] || 0) / total_duration * 100).round(1),
        application: ((breakdown[:application] || 0) / total_duration * 100).round(1),
        other: ((breakdown[:other] || 0) / total_duration * 100).round(1)
      }
    end

    def categorize_operation(operation_type)
      case operation_type
      when "sql"
        :database
      when "template", "partial", "layout", "collection"
        :view
      when "controller"
        :application
      else
        :other
      end
    end

    def truncate_sql(sql, length: 100)
      return sql if sql.length <= length
      sql.truncate(length)
    end

    def event_color(operation_type)
      case operation_type
      when "sql"
        "#d27d6b"
      when "template", "partial", "layout", "collection"
        "#6c7ab9"
      when "controller"
        "#5ba6b0"
      else
        "#a6a6a6"
      end
    end

    AUTO_LINE_LABELS = { slow: "≥ usual P95", very_slow: "≥ 2× usual P95", critical: "≥ 4× usual P95" }.freeze

    # Options for a duration filter. The values are line names; each row
    # is then compared with its own subject's lines. A label shows the
    # milliseconds when one set of lines applies to every row: fixed
    # thresholds, or a show page's own `subject`. type is :route, :request,
    # :query or :job.
    def duration_options(type = :route, subject: nil)
      kind = type == :request ? :route : type
      lines =
        if !RailsPulse::Thresholds.auto?(kind) || subject
          type == :request ? RailsPulse::Thresholds.request_lines(subject) : RailsPulse::Thresholds.lines(kind, subject)
        end

      first_label = type == :job && subject ? "All Job Runs" : "All #{type.to_s.humanize.pluralize}"
      [
        [ first_label, :all ],
        *RailsPulse::Thresholds::LINES.map do |name|
          line = lines ? "≥ #{lines[name].round}ms" : AUTO_LINE_LABELS.fetch(name)
          [ "#{name.to_s.titleize} (#{line})", name ]
        end
      ]
    end
  end
end
