require "test_helper"

module RailsPulse
  class ExceptionRequestContextTest < ActiveSupport::TestCase
    TURBO_STREAM_ACCEPT = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml".freeze

    def setup
      @original_capture_params = RailsPulse.configuration.capture_exception_params
      RailsPulse.configuration.capture_exception_params = true
    end

    def teardown
      RailsPulse.configuration.capture_exception_params = @original_capture_params
    end

    # Structure Tests

    test "from_headers reads the referrer, kind and frame id" do
      context = ExceptionRequestContext.from_headers(
        { "Referer" => "https://example.com/posts", "Turbo-Frame" => "comments", "Accept" => "text/html" },
        format: :html
      )

      assert_equal({ "referrer" => "https://example.com/posts", "kind" => "turbo_frame", "turbo_frame" => "comments" }, context)
    end

    test "from_headers reads ActionDispatch headers" do
      env = { "HTTP_REFERER" => "https://example.com/", "HTTP_TURBO_FRAME" => "modal" }
      context = ExceptionRequestContext.from_headers(ActionDispatch::Http::Headers.from_hash(env), format: :html)

      assert_equal "https://example.com/", context["referrer"]
      assert_equal "turbo_frame", context["kind"]
      assert_equal "modal", context["turbo_frame"]
    end

    # Calculation Tests

    test "a referrer from the app's own host is stored as a path" do
      context = ExceptionRequestContext.from_headers(
        { "Referer" => "https://shop.example.com:3000/posts?page=2", "Host" => "shop.example.com:3000" }
      )

      assert_equal "/posts?page=2", context["referrer"]
    end

    test "a referrer from another host keeps its full URL" do
      context = ExceptionRequestContext.from_headers(
        { "Referer" => "https://www.google.com/search?q=shop", "Host" => "shop.example.com" }
      )

      assert_equal "https://www.google.com/search?q=shop", context["referrer"]
    end

    test "a Turbo Stream Accept header makes the kind turbo_stream" do
      context = ExceptionRequestContext.from_headers({ "Accept" => TURBO_STREAM_ACCEPT }, format: :html)

      assert_equal "turbo_stream", context["kind"]
    end

    test "a turbo_stream format makes the kind turbo_stream" do
      context = ExceptionRequestContext.from_headers({}, format: :turbo_stream)

      assert_equal "turbo_stream", context["kind"]
    end

    test "a stream submitted from inside a frame is turbo_stream and keeps the frame id" do
      context = ExceptionRequestContext.from_headers(
        { "Accept" => TURBO_STREAM_ACCEPT, "Turbo-Frame" => "new_comment" },
        format: :turbo_stream
      )

      assert_equal "turbo_stream", context["kind"]
      assert_equal "new_comment", context["turbo_frame"]
    end

    test "a Turbo request id without a frame or stream is a Drive visit" do
      context = ExceptionRequestContext.from_headers({ "X-Turbo-Request-Id" => "abc-123" }, format: :html)

      assert_equal "turbo_drive", context["kind"]
    end

    test "X-Requested-With marks an XHR request" do
      context = ExceptionRequestContext.from_headers({ "X-Requested-With" => "XMLHttpRequest" }, format: :json)

      assert_equal "xhr", context["kind"]
    end

    test "a plain request takes its kind from the format" do
      assert_equal "html", ExceptionRequestContext.from_headers({}, format: :html)["kind"]
      assert_equal "json", ExceptionRequestContext.from_headers({}, format: Mime[:json])["kind"]
    end

    test "sanitize filters sensitive referrer query values and keeps the rest" do
      context = ExceptionRequestContext.sanitize(
        "referrer" => "https://example.com/reset?reset_token=abc123&page=2"
      )

      assert_equal "https://example.com/reset?reset_token=[FILTERED]&page=2", context["referrer"]
    end

    test "sanitize drops the referrer query when capture_exception_params is false" do
      RailsPulse.configuration.capture_exception_params = false

      context = ExceptionRequestContext.sanitize("referrer" => "https://example.com/search?q=private")

      assert_equal "https://example.com/search", context["referrer"]
    end

    test "sanitize masks credentials in the referrer and drops its fragment" do
      context = ExceptionRequestContext.sanitize("referrer" => "https://user:pass@example.com/a#section")

      assert_equal "https://[FILTERED]@example.com/a", context["referrer"]
    end

    test "sanitize accepts symbol keys and drops unknown ones" do
      context = ExceptionRequestContext.sanitize(kind: "html", user_agent: "curl")

      assert_equal({ "kind" => "html" }, context)
    end

    test "kind_label names Turbo kinds and upcases formats" do
      assert_equal "Turbo Frame", ExceptionRequestContext.kind_label("turbo_frame")
      assert_equal "Turbo Stream", ExceptionRequestContext.kind_label("turbo_stream")
      assert_equal "Turbo Drive visit", ExceptionRequestContext.kind_label("turbo_drive")
      assert_equal "HTML", ExceptionRequestContext.kind_label("html")
    end

    # Edge Cases

    test "from_headers returns an empty hash for nil headers" do
      assert_equal({}, ExceptionRequestContext.from_headers(nil))
    end

    test "from_headers leaves out blank headers and a nil format" do
      context = ExceptionRequestContext.from_headers({ "Referer" => "  ", "Turbo-Frame" => "" }, format: nil)

      assert_equal({}, context)
    end

    test "a same-host referrer to the root is stored as a slash" do
      context = ExceptionRequestContext.from_headers({ "Referer" => "https://example.com", "Host" => "EXAMPLE.com" })

      assert_equal "/", context["referrer"]
    end

    test "from_headers ignores a wildcard format" do
      context = ExceptionRequestContext.from_headers({}, format: Mime::ALL)

      assert_nil context["kind"]
    end

    test "sanitize returns nil for nil, empty and all-blank contexts" do
      assert_nil ExceptionRequestContext.sanitize(nil)
      assert_nil ExceptionRequestContext.sanitize({})
      assert_nil ExceptionRequestContext.sanitize("referrer" => "", "kind" => nil)
    end

    test "sanitize caps the referrer at its maximum length" do
      long = "https://example.com/#{"a" * 3000}"

      context = ExceptionRequestContext.sanitize("referrer" => long)

      assert_equal ExceptionRequestContext::MAX_REFERRER_LENGTH, context["referrer"].length
    end

    test "sanitize caps the frame id at its maximum length" do
      context = ExceptionRequestContext.sanitize("turbo_frame" => "f" * 300)

      assert_equal ExceptionRequestContext::MAX_FIELD_LENGTH, context["turbo_frame"].length
    end

    test "kind_label is nil for a blank kind" do
      assert_nil ExceptionRequestContext.kind_label(nil)
      assert_nil ExceptionRequestContext.kind_label("")
    end
  end
end
