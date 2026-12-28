require "test_helper"

class RailsPulse::Middleware::RequestCollectorTest < ActiveSupport::TestCase
  ENDPOINT = ->(_env) { [ 200, {}, [] ] }

  def setup
    @collector = RailsPulse::Middleware::RequestCollector.new(ENDPOINT)
  end

  # detect_n_plus_one Tests

  test "flags repeated SQL operations with repetition_count and group" do
    ops = [
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 2" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 3" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    ops.each do |op|
      assert_equal 3, op[:repetition_count]
      assert_not_nil op[:repeated_query_group]
    end
  end

  test "repeated_query_group contains normalized SQL" do
    ops = [
      { operation_type: "sql", actual_sql: "SELECT * FROM posts WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM posts WHERE id = 2" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    group = ops.first[:repeated_query_group]

    assert_not_nil group
    assert_includes group, "posts"
    assert_equal ops.first[:repeated_query_group], ops.last[:repeated_query_group]
  end

  test "does not flag unique SQL operations" do
    ops = [
      { operation_type: "sql", actual_sql: "SELECT * FROM users" },
      { operation_type: "sql", actual_sql: "SELECT * FROM posts" },
      { operation_type: "sql", actual_sql: "SELECT COUNT(*) FROM comments" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    ops.each do |op|
      assert_nil op[:repetition_count]
      assert_nil op[:repeated_query_group]
    end
  end

  test "does not flag operations when fewer than 2 SQL ops total" do
    ops = [ { operation_type: "sql", actual_sql: "SELECT * FROM users" } ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    assert_nil ops.first[:repetition_count]
  end

  test "does not modify non-SQL operations" do
    ops = [
      { operation_type: "template", label: "app/views/users/index.html.erb" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 2" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    template_op = ops.first

    assert_nil template_op[:repetition_count]
    assert_nil template_op[:repeated_query_group]
  end

  test "handles mixed repeated and unique SQL operations" do
    ops = [
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 2" },
      { operation_type: "sql", actual_sql: "SELECT COUNT(*) FROM posts" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    assert_equal 2, ops[0][:repetition_count]
    assert_equal 2, ops[1][:repetition_count]
    assert_nil ops[2][:repetition_count]
  end

  test "handles empty operations array" do
    assert_nothing_raised { RailsPulse::Tracker.detect_n_plus_one([]) }
  end

  test "handles operations with nil actual_sql" do
    ops = [
      { operation_type: "sql", actual_sql: nil },
      { operation_type: "sql", actual_sql: nil }
    ]

    assert_nothing_raised { RailsPulse::Tracker.detect_n_plus_one(ops) }

    assert_equal 2, ops.first[:repetition_count]
  end

  test "groups queries from different tables separately" do
    ops = [
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM users WHERE id = 2" },
      { operation_type: "sql", actual_sql: "SELECT * FROM posts WHERE id = 1" },
      { operation_type: "sql", actual_sql: "SELECT * FROM posts WHERE id = 2" }
    ]

    RailsPulse::Tracker.detect_n_plus_one(ops)

    assert_equal 2, ops[0][:repetition_count]
    assert_equal 2, ops[2][:repetition_count]
    refute_equal ops[0][:repeated_query_group], ops[2][:repeated_query_group]
  end

  # Unhandled Exception Tests

  test "records a request whose controller raises as a 500 and re-raises the exception" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise StandardError, "boom" })
    tracked = nil
    RailsPulse::Tracker.expects(:track_request).with { |data| tracked = data }

    error = assert_raises(StandardError) { collector.call(Rack::MockRequest.env_for("/boom")) }

    assert_equal "boom", error.message
    assert_equal 500, tracked[:status]
    assert tracked[:is_error]
    assert_equal "/boom", tracked[:path]
    assert_operator tracked[:duration], :>=, 0
  end

  test "records the status the error page will send, not always 500" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise ActiveRecord::RecordNotFound })
    tracked = nil
    RailsPulse::Tracker.expects(:track_request).with { |data| tracked = data }

    assert_raises(ActiveRecord::RecordNotFound) { collector.call(Rack::MockRequest.env_for("/missing")) }

    assert_equal 404, tracked[:status]
    assert_not tracked[:is_error]
  end

  test "records a missing record raised from a view as the 404 the user gets" do
    view_error = begin
      raise ActiveRecord::RecordNotFound
    rescue ActiveRecord::RecordNotFound
      ActionView::Template::Error.new("show.html.erb")
    end
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise view_error })
    tracked = nil
    RailsPulse::Tracker.expects(:track_request).with { |data| tracked = data }

    assert_raises(ActionView::Template::Error) { collector.call(Rack::MockRequest.env_for("/missing")) }

    assert_equal 404, tracked[:status]
    assert_not tracked[:is_error]
  end

  test "records a 500 and re-raises the host's exception when its status cannot be determined" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise ArgumentError, "host bug" })
    tracked = nil
    RailsPulse::Tracker.expects(:track_request).with { |data| tracked = data }
    ActionDispatch::ExceptionWrapper.stubs(:new).raises(RuntimeError, "wrapper bug")

    error = assert_raises(ArgumentError) { collector.call(Rack::MockRequest.env_for("/boom")) }

    assert_equal "host bug", error.message
    assert_equal 500, tracked[:status]
  end

  test "re-raises the host's exception even when tracking it fails" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise ArgumentError, "host bug" })
    RailsPulse::Tracker.expects(:track_request).raises(RuntimeError, "tracker down")

    error = assert_raises(ArgumentError) { collector.call(Rack::MockRequest.env_for("/boom")) }

    assert_equal "host bug", error.message
  end

  test "a tracking failure never breaks a successful response" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { [ 200, { "Content-Length" => "2" }, [ "ok" ] ] })
    RailsPulse::Tracker.expects(:track_request).raises(RuntimeError, "tracker down")

    status, _headers, _body = collector.call(Rack::MockRequest.env_for("/fine"))

    assert_equal 200, status
  end

  test "clears request state after an exception" do
    collector = RailsPulse::Middleware::RequestCollector.new(->(_env) { raise StandardError })
    RailsPulse::Tracker.stubs(:track_request)

    assert_raises(StandardError) { collector.call(Rack::MockRequest.env_for("/boom")) }

    assert_nil RailsPulse::Current.rails_pulse_request_id
    assert_nil RailsPulse::Current.rails_pulse_operations
  end

  # Matched Route Tests

  test "reuses a nested route when two parameters have the same value" do
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { get "/teams/:team_id/members/:id", to: ENDPOINT }

    distinct = recorded_route(routes, "/teams/42/members/13")
    repeated = recorded_route(routes, "/teams/42/members/42")

    assert_equal "/teams/:team_id/members/:id", distinct.path
    assert_equal distinct.id, repeated.id
  end

  test "groups multi-segment glob captures and keeps explicit extensions" do
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { get "/files/*path", to: ENDPOINT, defaults: { format: :json } }

    assert_equal "/files/*path", recorded_route(routes, "/files/folder/readme").path
    assert_equal "/files/*path.json", recorded_route(routes, "/files/sub/folder/data.json").path
  end

  test "keeps the mount point when two engines match the same inner pattern" do
    inner = ActionDispatch::Routing::RouteSet.new
    inner.draw { get "/files/*path", to: ENDPOINT }
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw do
      mount inner, at: "/public", as: :public_files
      mount inner, at: "/private", as: :private_files
    end

    assert_equal "/public/files/*path", recorded_route(routes, "/public/files/a/b").path
    assert_equal "/private/files/*path", recorded_route(routes, "/private/files/a/b").path
  end

  test "distinguishes a mount parameter from an equal inner parameter" do
    inner = ActionDispatch::Routing::RouteSet.new
    inner.draw { get "/members/:id", to: ENDPOINT, format: true }
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { mount inner, at: "/teams/:team_id", as: :team }

    assert_equal "/teams/:team_id/members/:id.csv", recorded_route(routes, "/teams/42/members/42.csv").path
  end

  test "keeps the rest of the path for a mounted Rack app without an inner route" do
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { mount ENDPOINT, at: "/tools", as: :tools }

    assert_equal "/tools/jobs/:id", recorded_route(routes, "/tools/jobs/123").path
  end

  test "bounds the matched pattern after expanding parameter names" do
    prefix = "/#{"a" * 248}"
    routes = ActionDispatch::Routing::RouteSet.new
    routes.draw { get "#{prefix}/:long_parameter", to: ENDPOINT }

    assert_equal "#{prefix}/:long", recorded_route(routes, "#{prefix}/1").path
  end

  # Long Path Tests

  test "records a request whose unmatched path is longer than the path column" do
    long_path = "/#{"a" * 299}"

    assert_difference "RailsPulse::Request.count", 1 do
      @collector.call(Rack::MockRequest.env_for(long_path))
    end

    route = RailsPulse::Request.order(:id).last.route

    assert_equal 300, long_path.length
    assert_equal 255, route.path.length
    assert_equal long_path[0, 255], route.path
  end

  test "a second request to the same long path reuses its route" do
    long_path = "/#{"a" * 299}"
    @collector.call(Rack::MockRequest.env_for(long_path))

    assert_no_difference "RailsPulse::Route.count" do
      assert_difference "RailsPulse::Request.count", 1 do
        @collector.call(Rack::MockRequest.env_for(long_path))
      end
    end

    assert_equal 1, RailsPulse::Request.order(:id).last(2).map(&:route_id).uniq.size
  end

  test "a path of exactly 255 characters is stored whole" do
    path = "/#{"b" * 254}"
    @collector.call(Rack::MockRequest.env_for(path))

    assert_equal path, RailsPulse::Request.order(:id).last.route.path
  end

  # response_size_bytes Tests

  test "returns Content-Length header as integer when present" do
    headers = { "Content-Length" => "1234" }
    response = Object.new

    result = @collector.send(:response_size_bytes, headers, response)

    assert_equal 1234, result
  end

  test "falls back to body bytesize when Content-Length absent" do
    headers = {}
    response = double_response("hello world")

    result = @collector.send(:response_size_bytes, headers, response)

    assert_equal 11, result
  end

  test "returns nil when neither Content-Length nor string body available" do
    headers = {}
    response = Object.new

    result = @collector.send(:response_size_bytes, headers, response)

    assert_nil result
  end

  test "returns nil when response body is not a string" do
    headers = {}
    response = double_response([ "chunk1", "chunk2" ])

    result = @collector.send(:response_size_bytes, headers, response)

    assert_nil result
  end

  test "prefers Content-Length over body bytesize" do
    headers = { "Content-Length" => "999" }
    response = double_response("hello")

    result = @collector.send(:response_size_bytes, headers, response)

    assert_equal 999, result
  end

  test "returns nil on error" do
    headers = {}
    response = Object.new
    response.define_singleton_method(:body) { raise "unexpected error" }

    result = @collector.send(:response_size_bytes, headers, response)

    assert_nil result
  end

  test "handles multibyte body correctly" do
    headers = {}
    body = "héllo"
    response = double_response(body)

    result = @collector.send(:response_size_bytes, headers, response)

    assert_equal body.bytesize, result
  end

  private

  def recorded_route(routes, path)
    collector = RailsPulse::Middleware::RequestCollector.new(routes)

    assert_difference "RailsPulse::Request.count", 1 do
      collector.call(Rack::MockRequest.env_for(path))
    end
    RailsPulse::Request.order(:id).last.route
  end

  def double_response(body)
    obj = Object.new
    obj.define_singleton_method(:body) { body }
    obj
  end
end
