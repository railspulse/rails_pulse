require "test_helper"

module RailsPulse
  module Api
    module V1
      class ExceptionOccurrenceSerializerTest < ActiveSupport::TestCase
        fixtures :rails_pulse_exception_groups, :rails_pulse_exception_occurrences

        teardown do
          RailsPulse.configuration.api_free_text = :include
        end

        test "serializes occurrence fields including the parsed backtrace and params" do
          occurrence = rails_pulse_exception_occurrences(:occurrence_one)
          result = ExceptionOccurrenceSerializer.serialize(occurrence)

          assert_equal occurrence.id, result[:id]
          assert_equal "ActiveRecord::RecordNotFound", result[:exception_class]
          assert_equal "GET", result[:request_method]
          assert_equal "/posts/999", result[:request_url]
          assert_equal({ "id" => "999", "controller" => "posts", "action" => "show" }, result[:request_params])
          assert_equal "abc1234", result[:deploy_sha]
          assert_equal "turbo_frame", result[:request_kind]
          assert_equal "post_preview", result[:turbo_frame]
          assert_equal({ "HTTP_ACCEPT" => "text/html", "SERVER_NAME" => "example.com" }, result[:request_headers])
          assert_equal "https://example.com/posts?page=2", result[:referrer]
          assert_equal({ "user_id" => 42, "account" => "acme" }, result[:context])
          assert_equal 2, result[:backtrace].size
          assert_equal "app/controllers/posts_controller.rb", result[:backtrace].first["file"]
        end

        test "returns nil params for an occurrence without any and exactly the expected keys" do
          result = ExceptionOccurrenceSerializer.serialize(rails_pulse_exception_occurrences(:occurrence_zero_division))

          assert_nil result[:request_params]
          assert_nil result[:request_url]
          assert_nil result[:referrer]
          assert_nil result[:request_kind]
          assert_nil result[:request_headers]
          assert_nil result[:context]
          assert_equal %i[id exception_class message occurred_at request_method request_url request_params request_headers
                          request_kind turbo_frame referrer context environment deploy_sha backtrace], result.keys
        end

        # Free Text Tests

        test "replaces the message, URL and params with the marker when free text is redacted" do
          RailsPulse.configuration.api_free_text = :redact
          result = ExceptionOccurrenceSerializer.serialize(rails_pulse_exception_occurrences(:occurrence_one))

          assert_equal FreeText::MARKER, result[:message]
          assert_equal FreeText::MARKER, result[:request_url]
          assert_equal FreeText::MARKER, result[:request_params]
          assert_equal FreeText::MARKER, result[:referrer]
          assert_equal FreeText::MARKER, result[:request_headers]
          assert_equal FreeText::MARKER, result[:context]
          assert_equal "GET", result[:request_method]
          assert_equal "turbo_frame", result[:request_kind]
          assert_equal "app/controllers/posts_controller.rb", result[:backtrace].first["file"]
        end

        test "leaves fields with nothing recorded nil when free text is redacted" do
          RailsPulse.configuration.api_free_text = :redact
          result = ExceptionOccurrenceSerializer.serialize(rails_pulse_exception_occurrences(:occurrence_zero_division))

          assert_nil result[:request_params]
          assert_nil result[:request_url]
        end
      end
    end
  end
end
