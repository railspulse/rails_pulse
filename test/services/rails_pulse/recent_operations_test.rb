require "test_helper"

module RailsPulse
  class RecentOperationsTest < ActiveSupport::TestCase
    fixtures :rails_pulse_routes, :rails_pulse_queries, :rails_pulse_requests

    NOW = Time.utc(2026, 3, 2, 12)

    setup do
      RailsPulse::Operation.delete_all
      @query = rails_pulse_queries(:simple_query)
      @other_query = rails_pulse_queries(:analyzed_query)
    end

    # Calculation Tests

    test "names the most frequent call sites first, at most three" do
      insert(@query, "b.rb:1", 2)
      insert(@query, "a.rb:1", 2)
      insert(@query, "c.rb:1", 3)
      insert(@query, "d.rb:1", 1)

      locations = details.fetch(@query.id).source_locations

      assert_equal [ [ "c.rb:1", 3 ], [ "a.rb:1", 2 ], [ "b.rb:1", 2 ] ], locations.map(&:values)
    end

    test "reports the highest repetition across call sites" do
      insert(@query, "a.rb:1", 1, repetition_count: 4)
      insert(@query, nil, 1, repetition_count: 9)
      insert(@query, "a.rb:1", 1)

      assert_equal 9, details.fetch(@query.id).max_repetition_count
    end

    test "each query reads its own newest operations, up to the limit" do
      insert(@query, "old.rb:1", 3, at: NOW - 2.hours, repetition_count: 50)
      insert(@query, "new.rb:1", 2, at: NOW - 1.hour)
      insert(@other_query, "other.rb:1", 1, at: NOW - 3.hours)

      result = with_max_per_query(2) { details }

      assert_equal [ { location: "new.rb:1", count: 2 } ], result[@query.id].source_locations
      assert_nil result[@query.id].max_repetition_count
      assert_equal [ { location: "other.rb:1", count: 1 } ], result[@other_query.id].source_locations
    end

    # Edge Cases

    test "operations outside the window are left out" do
      insert(@query, "a.rb:1", 1, at: NOW - 2.days)

      assert_empty details
    end

    test "a query with no recorded call site has none" do
      insert(@query, nil, 2)

      assert_empty details.fetch(@query.id).source_locations
    end

    test "no queries returns nothing" do
      assert_empty RecentOperations.new([], (NOW - 1.day)..NOW).call
    end

    # The API allows pages of 500, past SQLite's limit on one compound select
    # together with the rows each query is allowed.
    test "a page of 500 queries is answered, with fewer rows of each" do
      insert(@query, "a.rb:1", 1)
      ids = [ @query.id, *(1..499).map { |i| @query.id + 1_000_000 + i } ]
      recent = RecentOperations.new(ids, (NOW - 1.day)..NOW)

      assert_equal [ @query.id ], recent.call.keys
      assert_equal 100, recent.per_query
    end

    private

    def details
      RecentOperations.new([ @query.id, @other_query.id ], (NOW - 1.day)..NOW).call
    end

    def with_max_per_query(value)
      RecentOperations.any_instance.stubs(:per_query).returns(value)
      yield
    ensure
      RecentOperations.any_instance.unstub(:per_query)
    end

    def insert(query, location, times, at: NOW - 1.hour, repetition_count: nil)
      RailsPulse::Operation.insert_all!(Array.new(times) do
        { request_id: rails_pulse_requests(:users_request_1).id, query_id: query.id, operation_type: "sql",
          label: "SELECT", duration: 1.0, occurred_at: at, start_time: 0.0, codebase_location: location,
          repetition_count: repetition_count, created_at: at, updated_at: at }
      end)
    end
  end
end
