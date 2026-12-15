require "test_helper"

class RailsPulse::OperationTest < ActiveSupport::TestCase
  include Shoulda::Matchers::ActiveModel
  include Shoulda::Matchers::ActiveRecord

  # Test associations
  test "should have correct associations" do
    assert belong_to(:request).optional.matches?(RailsPulse::Operation.new)
    assert belong_to(:job_run).optional.matches?(RailsPulse::Operation.new)
    assert belong_to(:query).optional.matches?(RailsPulse::Operation.new)
  end

  # Test validations
  test "should have correct validations" do
    operation = RailsPulse::Operation.new

    # Presence validations
    assert validate_presence_of(:operation_type).matches?(operation)
    assert validate_presence_of(:label).matches?(operation)
    assert validate_presence_of(:occurred_at).matches?(operation)
    assert validate_presence_of(:duration).matches?(operation)

    # Inclusion validation
    assert validate_inclusion_of(:operation_type).in_array(RailsPulse::Operation::OPERATION_TYPES).matches?(operation)

    # Numericality validation
    assert validate_numericality_of(:duration).is_greater_than_or_equal_to(0).matches?(operation)
  end

  test "should require either request or job run" do
    operation = RailsPulse::Operation.new(
      operation_type: "sql",
      label: "TEST",
      duration: 10,
      occurred_at: Time.current
    )

    assert_not operation.valid?
    assert_includes operation.errors[:base], "Operation must belong to a request or a job run"

    operation.request = rails_pulse_requests(:users_request_1)

    assert_predicate operation, :valid?, "operation should be valid with request present"
  end

  test "should be valid with required attributes" do
    operation = rails_pulse_operations(:sql_operation_1)

    assert_predicate operation, :valid?
  end

  test "should have correct operation types constant" do
    expected_types = %w[sql controller template partial layout collection cache_read cache_write http job mailer storage]

    assert_equal expected_types, RailsPulse::Operation::OPERATION_TYPES
  end

  test "should include ransackable attributes" do
    expected_attributes = %w[id occurred_at label duration start_time average_query_time_ms query_count operation_type query_id]

    assert_equal expected_attributes.sort, RailsPulse::Operation.ransackable_attributes.sort
  end

  test "should include ransackable associations" do
    expected_associations = []

    assert_equal expected_associations.sort, RailsPulse::Operation.ransackable_associations.sort
  end

  test "should have by_type scope" do
    sql_operation = rails_pulse_operations(:sql_operation_1)
    controller_operation = rails_pulse_operations(:controller_operation_1)

    sql_operations = RailsPulse::Operation.by_type("sql")

    assert_includes sql_operations, sql_operation
    assert_not_includes sql_operations, controller_operation
  end

  test "should associate query for sql operations" do
    operation = rails_pulse_operations(:sql_operation_1)

    assert_not_nil operation.query
    assert_instance_of RailsPulse::Query, operation.query
    assert_equal "SELECT * FROM posts WHERE id = ?", operation.query.normalized_sql
  end

  test "creates query using hashed_sql on save" do
    route = rails_pulse_routes(:api_users)
    request = RailsPulse::Request.create!(
      route: route,
      duration: 100,
      status: 200,
      is_error: false,
      request_uuid: SecureRandom.uuid,
      occurred_at: Time.current
    )

    sql = "SELECT * FROM users WHERE email = ?"
    operation = RailsPulse::Operation.new(
      request: request,
      operation_type: "sql",
      actual_sql: sql,
      duration: 10,
      occurred_at: Time.current
    )

    assert_nil operation.query, "Query should not be associated before save"

    operation.save!

    normalized = RailsPulse::SqlQueryNormalizer.normalize(sql)

    assert_not_nil operation.query, "Query should be associated after save"
    assert_equal normalized, operation.query.normalized_sql
    assert_equal Digest::MD5.hexdigest(normalized), operation.query.hashed_sql
    assert_equal normalized.truncate(255), operation.label
    assert_equal sql, operation.actual_sql
  end

  test "reuses existing query with same hashed_sql" do
    sql = "SELECT * FROM products WHERE active = ?"
    existing_query = RailsPulse::Query.create!(normalized_sql: sql)

    route = rails_pulse_routes(:api_users)
    request = RailsPulse::Request.create!(
      route: route,
      duration: 100,
      status: 200,
      is_error: false,
      request_uuid: SecureRandom.uuid,
      occurred_at: Time.current
    )

    operation = RailsPulse::Operation.create!(
      request: request,
      operation_type: "sql",
      actual_sql: sql,
      duration: 10,
      occurred_at: Time.current
    )

    assert_equal existing_query.id, operation.query.id, "Should reuse existing query"
    assert_equal 1, RailsPulse::Query.where(normalized_sql: sql).count, "Should not create duplicate query"
  end

  test "should not associate query for non-sql operations" do
    operation = rails_pulse_operations(:template_operation_1)

    assert_nil operation.query
  end

  test "should return id as string representation" do
    operation = rails_pulse_operations(:sql_operation_1)

    assert_equal operation.id, operation.to_s
  end

  test "should load fixture data correctly" do
    # Test that we can access fixture operations
    sql_op = rails_pulse_operations(:sql_operation_1)
    controller_op = rails_pulse_operations(:controller_operation_1)
    template_op = rails_pulse_operations(:template_operation_1)
    sql_op_2 = rails_pulse_operations(:sql_operation_2)

    # Verify we loaded 4 operations from fixtures
    assert_not_nil sql_op
    assert_not_nil controller_op
    assert_not_nil template_op
    assert_not_nil sql_op_2

    # Verify operation types match
    assert_equal "sql", sql_op.operation_type
    assert_equal "controller", controller_op.operation_type
    assert_equal "template", template_op.operation_type
    assert_equal "sql", sql_op_2.operation_type

    # Verify labels match
    assert_equal "SELECT * FROM posts WHERE id = ?", sql_op.label
    assert_equal "UsersController#index", controller_op.label
    assert_equal "render users/index.html.erb", template_op.label
    assert_equal "SELECT * FROM posts WHERE id = ?", sql_op_2.label

    # Verify actual_sql set for sql operations, nil for others
    assert_equal "SELECT * FROM posts WHERE id = ?", sql_op.actual_sql
    assert_nil controller_op.actual_sql
    assert_nil template_op.actual_sql

    # Verify durations match
    assert_in_delta(45.0, sql_op.duration)
    assert_in_delta(25.0, controller_op.duration)
    assert_in_delta(25.0, template_op.duration)
    assert_in_delta(35.0, sql_op_2.duration)

    # Verify associations work (sql operations should have queries)
    assert_not_nil sql_op.query
    assert_nil controller_op.query
    assert_nil template_op.query
    assert_not_nil sql_op_2.query

    # Verify query associations point to correct fixture queries
    assert_equal "SELECT * FROM posts WHERE id = ?", sql_op.query.normalized_sql
    assert_equal "SELECT * FROM posts WHERE id = ?", sql_op_2.query.normalized_sql

    # Verify we have exactly 6 operations total (4 original + 2 added for queries)
    assert_equal 7, RailsPulse::Operation.count

    # Test that we can access other fixture types
    route = rails_pulse_routes(:api_users)
    request = rails_pulse_requests(:users_request_1)
    query = rails_pulse_queries(:complex_query)

    assert_not_nil route
    assert_not_nil request
    assert_not_nil query

    # Verify associations between fixtures work
    assert_equal route, request.route
    assert_equal query, sql_op.query
    assert_equal request, sql_op.request

    # Verify job operation is associated with job run only
    job_operation = rails_pulse_operations(:job_sql_operation)

    assert_nil job_operation.request
    assert_equal rails_pulse_job_runs(:report_run_retried), job_operation.job_run
  end

  # Edge Cases
  test "truncates label to 255 characters on save" do
    operation = RailsPulse::Operation.create!(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "controller",
      label: "A" * 300,
      duration: 5,
      occurred_at: Time.current
    )

    assert_equal 255, operation.label.length
  end

  test "does not alter label shorter than 255 characters on save" do
    operation = RailsPulse::Operation.create!(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "controller",
      label: "UsersController#index",
      duration: 5,
      occurred_at: Time.current
    )

    assert_equal "UsersController#index", operation.label
  end

  test "actual_sql stores full SQL of any length for sql operations" do
    long_sql = "SELECT users.id FROM users WHERE " + ("id = 1 OR " * 30).chomp(" OR ")
    operation = RailsPulse::Operation.create!(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "sql",
      actual_sql: long_sql,
      duration: 10,
      occurred_at: Time.current
    )

    assert_equal long_sql, operation.actual_sql
    assert_operator operation.label.length, :<=, 255
  end

  test "label is derived from normalized SQL for sql operations" do
    operation = RailsPulse::Operation.create!(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "sql",
      actual_sql: "SELECT * FROM posts WHERE id = 42",
      duration: 10,
      occurred_at: Time.current
    )

    assert_equal "SELECT * FROM posts WHERE id = ?", operation.label
  end

  test "non-sql operations have nil actual_sql" do
    operation = RailsPulse::Operation.create!(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "controller",
      label: "UsersController#index",
      duration: 5,
      occurred_at: Time.current
    )

    assert_nil operation.actual_sql
  end

  test "falls back to label for query association on pre-migration records without actual_sql" do
    operation = RailsPulse::Operation.new(
      request: rails_pulse_requests(:users_request_1),
      operation_type: "sql",
      label: "SELECT * FROM users WHERE id = 1",
      duration: 10,
      occurred_at: Time.current
    )

    operation.save!

    assert_not_nil operation.query
    assert_equal "SELECT * FROM users WHERE id = ?", operation.label
  end

  # resolve_sql_durations_many Tests

  test "resolve_sql_durations_many returns one pairs list per input list, in order" do
    widgets = [ sql_op("SELECT * FROM widgets WHERE id = 1", duration: 3.0) ]
    gadgets = [ sql_op("SELECT * FROM gadgets WHERE id = 2", duration: 1.5) ]

    results = RailsPulse::Operation.resolve_sql_durations_many([ widgets, [], gadgets ])

    assert_equal 3, results.size
    assert_empty results[1]

    widget_query = RailsPulse::Query.find_by!(normalized_sql: "SELECT * FROM widgets WHERE id = ?")
    gadget_query = RailsPulse::Query.find_by!(normalized_sql: "SELECT * FROM gadgets WHERE id = ?")

    assert_equal [ [ widget_query.id, 3.0 ] ], results[0]
    assert_equal [ [ gadget_query.id, 1.5 ] ], results[2]
  end

  test "resolve_sql_durations_many creates one query for a statement shared across lists" do
    lists = [
      [ sql_op("SELECT * FROM widgets WHERE id = 1", duration: 3.0) ],
      [ sql_op("SELECT * FROM widgets WHERE id = 2", duration: 4.0) ]
    ]

    results = nil
    assert_difference "RailsPulse::Query.count", 1 do
      results = RailsPulse::Operation.resolve_sql_durations_many(lists)
    end

    query = RailsPulse::Query.find_by!(normalized_sql: "SELECT * FROM widgets WHERE id = ?")

    assert_equal [ [ [ query.id, 3.0 ] ], [ [ query.id, 4.0 ] ] ], results
  end

  test "resolve_sql_durations_many ignores non-sql operations and handles empty input" do
    template = { operation_type: "template", label: "users/index", duration: 2.0 }

    assert_no_difference "RailsPulse::Query.count" do
      assert_equal [ [], [] ], RailsPulse::Operation.resolve_sql_durations_many([ [ template ], nil ])
      assert_empty RailsPulse::Operation.resolve_sql_durations_many([])
    end
  end

  # persist_bulk Tests

  test "persist_bulk inserts the labelled rows of a batch that has an unlabelled one" do
    request = rails_pulse_requests(:users_request_1)
    ops = [
      bulk_operation(operation_type: "collection", label: nil),
      bulk_operation(operation_type: "controller", label: "UsersController#index")
    ]

    assert_difference "RailsPulse::Operation.count", 1 do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end

    assert_equal "UsersController#index", RailsPulse::Operation.order(:id).last.label
  end

  test "persist_bulk drops a row whose label is an empty string" do
    request = rails_pulse_requests(:users_request_1)
    ops = [
      bulk_operation(operation_type: "cache_read", label: ""),
      bulk_operation(operation_type: "controller", label: "UsersController#index")
    ]

    assert_difference "RailsPulse::Operation.count", 1 do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end
  end

  test "persist_bulk keeps a SQL row, which takes its label from the normalized query" do
    request = rails_pulse_requests(:users_request_1)
    ops = [ bulk_operation(operation_type: "sql", label: nil, actual_sql: "SELECT * FROM widgets WHERE id = 7") ]

    assert_difference "RailsPulse::Operation.count", 1 do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end

    assert_equal "SELECT * FROM widgets WHERE id = ?", RailsPulse::Operation.order(:id).last.label
  end

  test "persist_bulk normalizes only the SQL the caller has not already normalized" do
    request = rails_pulse_requests(:users_request_1)
    known = "SELECT * FROM widgets WHERE id = 7"
    unknown = "SELECT * FROM gadgets WHERE id = 8"
    ops = [ known, unknown ].map { |sql| bulk_operation(operation_type: "sql", label: nil, actual_sql: sql) }
    RailsPulse::SqlQueryNormalizer.expects(:normalize).with(unknown).once.returns("SELECT * FROM gadgets WHERE id = ?")

    RailsPulse::Operation.persist_bulk(ops, { request_id: request.id }, { known => "SELECT * FROM widgets WHERE id = ?" })

    assert_equal [ "SELECT * FROM widgets WHERE id = ?", "SELECT * FROM gadgets WHERE id = ?" ],
      RailsPulse::Operation.order(:id).last(2).map { |op| op.query.normalized_sql }
  end

  test "persist_bulk logs dropped rows once per batch" do
    request = rails_pulse_requests(:users_request_1)
    ops = [
      bulk_operation(operation_type: "collection", label: nil),
      bulk_operation(operation_type: "cache_read", label: nil),
      bulk_operation(operation_type: "controller", label: "UsersController#index")
    ]

    log = capture_rails_pulse_log do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end

    assert_equal 1, log.lines.size
    assert_includes log, "2 operations"
    assert_includes log, "cache_read, collection"
  end

  test "persist_bulk logs nothing when every row has a label" do
    request = rails_pulse_requests(:users_request_1)
    ops = [ bulk_operation(operation_type: "controller", label: "UsersController#index") ]

    log = capture_rails_pulse_log do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end

    assert_empty log
  end

  # Edge Cases

  test "persist_bulk inserts nothing when no row has a label" do
    request = rails_pulse_requests(:users_request_1)
    ops = [ bulk_operation(operation_type: "collection", label: nil) ]

    assert_no_difference "RailsPulse::Operation.count" do
      RailsPulse::Operation.persist_bulk(ops, { request_id: request.id })
    end
  end

  private

  def sql_op(sql, duration:)
    { operation_type: "sql", actual_sql: sql, label: sql, duration: duration }
  end

  def bulk_operation(**attributes)
    { duration: 1.5, start_time: 1_700_000_000.0, occurred_at: Time.current }.merge(attributes)
  end

  def capture_rails_pulse_log
    original = RailsPulse.configuration.logger
    output = StringIO.new
    RailsPulse.configuration.logger = Logger.new(output)
    yield
    output.string
  ensure
    RailsPulse.configuration.logger = original
  end
end
