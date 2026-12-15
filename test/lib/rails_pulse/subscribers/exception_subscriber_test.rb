require "test_helper"

module RailsPulse
  module Subscribers
    class ExceptionSubscriberTest < ActiveSupport::TestCase
      def setup
        RailsPulse::Current.reset
        RailsPulse::Current.skip_recording_rails_pulse_activity = false
      end

      def teardown
        RailsPulse.configuration.exception_context = nil
        RailsPulse::Current.reset
        ExceptionCaptureService.reset_deploy_sha_cache!
      end

      test "process captures an exception from a process_action payload" do
        exception = boom_exception

        assert_difference -> { ExceptionOccurrence.count }, 1 do
          ExceptionSubscriber.new(notification_event(exception)).process
        end

        occurrence = ExceptionOccurrence.order(:created_at).last

        assert_equal "/posts/1", occurrence.request_url
        assert_equal "GET", occurrence.request_method
      end

      test "process records the referrer and Turbo Frame from the request headers" do
        headers = ActionDispatch::Http::Headers.from_hash(
          "HTTP_REFERER" => "https://example.com/posts",
          "HTTP_HOST" => "example.com",
          "HTTP_TURBO_FRAME" => "post_1",
          "HTTP_ACCEPT" => "text/html"
        )

        ExceptionSubscriber.new(notification_event(boom_exception, headers: headers, format: :html)).process

        occurrence = ExceptionOccurrence.order(:created_at).last

        assert_equal "/posts", occurrence.referrer
        assert_equal "turbo_frame", occurrence.request_kind
        assert_equal "post_1", occurrence.turbo_frame
        assert_equal "text/html", occurrence.request_headers["HTTP_ACCEPT"]
      end

      test "process records a Turbo Stream submission" do
        headers = ActionDispatch::Http::Headers.from_hash(
          "HTTP_ACCEPT" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml"
        )

        ExceptionSubscriber.new(notification_event(boom_exception, headers: headers, format: :turbo_stream)).process

        assert_equal "turbo_stream", ExceptionOccurrence.order(:created_at).last.request_kind
      end

      test "process records what config.exception_context returns for the request's controller" do
        RailsPulse.configuration.exception_context = ->(controller) { { user_id: controller.current_user_id } }

        ExceptionSubscriber.new(notification_event(boom_exception, controller: FakeController.new(17))).process

        assert_equal({ "user_id" => 17 }, ExceptionOccurrence.order(:created_at).last.context)
      end

      test "process stores the occurrence without context when config.exception_context raises" do
        RailsPulse.configuration.exception_context = ->(_controller) { raise "no session" }

        assert_difference -> { ExceptionOccurrence.count }, 1 do
          ExceptionSubscriber.new(notification_event(boom_exception, controller: FakeController.new(17))).process
        end

        assert_empty ExceptionOccurrence.order(:created_at).last.context
      end

      test "process stores no context when config.exception_context is not set" do
        ExceptionSubscriber.new(notification_event(boom_exception, controller: FakeController.new(17))).process

        assert_empty ExceptionOccurrence.order(:created_at).last.context
      end

      test "process is a no-op without an exception object" do
        assert_no_difference -> { ExceptionOccurrence.count } do
          ExceptionSubscriber.new(notification_event(nil)).process
        end
      end

      test "process skips an exception already captured by JobRunCollector" do
        exception = boom_exception
        RailsPulse::Current.rails_pulse_captured_exception = exception

        assert_no_difference -> { ExceptionOccurrence.count } do
          ExceptionSubscriber.new(notification_event(exception)).process
        end
      end

      test "process is a no-op when track_exceptions is disabled" do
        original = RailsPulse.configuration.track_exceptions
        RailsPulse.configuration.track_exceptions = false
        exception = boom_exception

        assert_no_difference -> { ExceptionOccurrence.count } do
          ExceptionSubscriber.new(notification_event(exception)).process
        end
      ensure
        RailsPulse.configuration.track_exceptions = original
      end

      private

      FakeController = Struct.new(:current_user_id)

      def boom_exception
        error = RuntimeError.new("subscriber boom")
        error.set_backtrace([ "#{Rails.root}/app/models/post.rb:1:in 'save'" ])
        error
      end

      def notification_event(exception, headers: nil, format: nil, controller: nil)
        request = ActionDispatch::TestRequest.create
        request.controller_instance = controller
        payload = {
          request: request,
          path: "/posts/1",
          method: "GET",
          params: { "id" => "1" },
          headers: headers,
          format: format,
          exception_object: exception
        }
        ActiveSupport::Notifications::Event.new(
          "process_action.action_controller",
          Time.current,
          Time.current,
          "exception-subscriber-test",
          payload
        )
      end
    end
  end
end
