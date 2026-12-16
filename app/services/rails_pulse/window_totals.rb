module RailsPulse
  # How often each route or query ran in an arbitrary window, for how long in
  # total, its slowest run and its errors, for ranking every subject with
  # traffic in it.
  #
  # Read from summaries plus the raw rows and rollups not summarized yet
  # (SummarizedWindow), so the figures count all traffic whatever detail
  # capture stored, and cost a few small rows per period rather than a scan
  # of every request or operation in the window. All four are exact: they
  # combine across periods without a histogram.
  class WindowTotals
    Total = Struct.new(:id, :count, :duration, :max, :errors) do
      def avg
        count.positive? ? duration / count : 0.0
      end
    end

    # subjects: the routes or queries to total, as a relation.
    def self.routes(range, subjects: RailsPulse::Route.all)
      new(SummarizedWindow.routes(range), subjects, raw_errors: "SUM(CASE WHEN is_error THEN 1 ELSE 0 END)")
    end

    def self.queries(range, subjects: RailsPulse::Query.all)
      new(SummarizedWindow.queries(range), subjects, raw_errors: "0")
    end

    delegate :since, :until, to: :@window

    def initialize(window, subjects, raw_errors:)
      @window = window
      @ids = subjects.select(:id)
      @raw_errors = raw_errors
    end

    # A Total for each subject with traffic in the window, in no order.
    def call
      (summarized + raw + folded).each_with_object({}) do |(id, count, duration, max, errors), totals|
        total = (totals[id] ||= Total.new(id, 0, 0.0, 0.0, 0))
        total.count += count.to_i
        total.duration += duration.to_f
        total.max = [ total.max, max.to_f ].max
        total.errors += errors.to_i
      end.values
    end

    private

    def summarized
      @window.summaries(@ids).flat_map do |rows|
        grouped(rows, :summarizable_id, "SUM(count)", "SUM(total_duration)", "MAX(max_duration)", "SUM(error_count)")
      end
    end

    def raw
      grouped(@window.raw_rows(@ids), @window.key, "COUNT(*)", "SUM(duration)", "MAX(duration)", @raw_errors)
    end

    def folded
      grouped(@window.rollups(@ids), :rollupable_id, "SUM(count)", "SUM(sum_duration)", "MAX(max_duration)", "SUM(error_count)")
    end

    def grouped(rows, key, *figures)
      return [] if rows.nil?

      rows.group(key).pluck(key, *figures.map { |sql| Arel.sql(sql) })
    end
  end
end
