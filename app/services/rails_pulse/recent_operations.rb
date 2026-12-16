module RailsPulse
  # Where each query was issued from and how often it repeated within one
  # request, read from its most recent stored operations.
  #
  # Summaries hold neither, so these need raw rows. Each query's newest rows
  # are found through the (query_id, occurred_at) index, which keeps the cost
  # to the rows read however many the window holds.
  class RecentOperations
    MAX_PER_QUERY = 1_000

    # Across every query asked for, so a long list reads fewer rows of each
    # rather than more in all.
    MAX_ROWS = 50_000

    # SQLite accepts 500 terms in a compound select.
    BATCH_SIZE = 100

    LOCATIONS_PER_QUERY = 3

    Detail = Struct.new(:source_locations, :max_repetition_count)

    def initialize(query_ids, range)
      @query_ids = query_ids
      @range = range
    end

    # { query id => Detail } for the queries with operations in the window.
    def call
      @query_ids.each_slice(BATCH_SIZE).flat_map { |ids| read(ids) }
        .group_by(&:first)
        .transform_values { |rows| detail(rows) }
    end

    def per_query
      [ MAX_PER_QUERY, MAX_ROWS / [ @query_ids.size, 1 ].max ].min
    end

    private

    # [query_id, codebase_location, operations, max repetition_count] rows.
    def read(ids)
      sql = ids.map { |id| summary_of_recent(id).to_sql }.join(" UNION ALL ")
      RailsPulse::Operation.connection.select_rows(sql)
    end

    def summary_of_recent(id)
      recent = RailsPulse::Operation
        .where(query_id: id, occurred_at: @range)
        .order(occurred_at: :desc)
        .limit(per_query)
        .select(:query_id, :codebase_location, :repetition_count)

      RailsPulse::Operation
        .from(recent, :recent)
        .group("recent.query_id", "recent.codebase_location")
        .select("recent.query_id, recent.codebase_location, COUNT(*), MAX(recent.repetition_count)")
    end

    def detail(rows)
      locations = rows
        .filter_map { |_, location, count, _| { location: location, count: count.to_i } if location }
        .sort_by { |entry| [ -entry[:count], entry[:location] ] }
        .first(LOCATIONS_PER_QUERY)

      Detail.new(locations, rows.filter_map { |row| row.last&.to_i }.max)
    end
  end
end
