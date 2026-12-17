require "test_helper"
require "generators/rails_pulse/schema_parser"

module RailsPulse
  module Generators
    class SchemaParserTest < ActiveSupport::TestCase
      def setup
        @schema_path = File.expand_path("../../db/rails_pulse_schema.rb", __dir__)
        @parser = SchemaParser.new(@schema_path)
      end

      # Schema Extraction Tests

      test "extracts expected schema with column types" do
        schema = @parser.extract_expected_schema

        assert_kind_of Hash, schema
        assert schema.key?("rails_pulse_routes")

        routes_columns = schema["rails_pulse_routes"]

        assert_includes routes_columns.keys, "http_methods"
        assert_includes routes_columns.keys, "path"
        assert_includes routes_columns.keys, "tags"
      end

      test "parses column types correctly" do
        schema = @parser.extract_expected_schema
        routes = schema["rails_pulse_routes"]

        assert_equal :text, routes["http_methods"][:type]
        assert_equal :text, routes["tags"][:type]
      end

      test "preserves column comments when present" do
        schema = @parser.extract_expected_schema
        routes = schema["rails_pulse_routes"]

        # Check that comment exists for columns that have them
        assert_predicate routes["http_methods"][:comment], :present?
        assert_match(/HTTP methods/, routes["http_methods"][:comment])
      end

      test "preserves escaped quotes inside column comments" do
        schema = @parser.extract_expected_schema
        routes = schema["rails_pulse_routes"]

        assert_equal 'JSON array of HTTP methods accepted by this route (e.g., ["GET","POST"])',
          routes["http_methods"][:comment]
      end

      test "skips timestamps columns" do
        schema = @parser.extract_expected_schema
        routes = schema["rails_pulse_routes"]

        refute_includes routes.keys, "created_at"
        refute_includes routes.keys, "updated_at"
      end

      test "skips references columns" do
        schema = @parser.extract_expected_schema

        # Check across multiple tables that have foreign keys
        schema.values.each do |table_columns|
          # Should not have column type 'references' or 'belongs_to'
          table_columns.each do |_name, definition|
            refute_equal :references, definition[:type]
            refute_equal :belongs_to, definition[:type]
          end
        end
      end

      # Edge Cases

      test "handles empty schema file" do
        Dir.mktmpdir do |dir|
          empty_schema = File.join(dir, "empty.rb")
          File.write(empty_schema, "")

          parser = SchemaParser.new(empty_schema)
          schema = parser.extract_expected_schema

          assert_empty schema
        end
      end

      test "falls back to the raw comment when the literal holds an escape undump rejects" do
        Dir.mktmpdir do |dir|
          schema_file = File.join(dir, "schema.rb")
          File.write(schema_file, <<~RUBY)
            connection.create_table :rails_pulse_routes do |t|
              t.string :path, comment: "bad escape \\x"
            end
          RUBY

          schema = SchemaParser.new(schema_file).extract_expected_schema

          assert_equal 'bad escape \\x', schema["rails_pulse_routes"]["path"][:comment]
        end
      end

      test "handles malformed schema file gracefully" do
        Dir.mktmpdir do |dir|
          bad_schema = File.join(dir, "bad.rb")
          File.write(bad_schema, "not valid ruby code {{{")

          parser = SchemaParser.new(bad_schema)

          # Should not raise, should return empty hash
          assert_nothing_raised do
            schema = parser.extract_expected_schema

            assert_kind_of Hash, schema
          end
        end
      end

      test "returns empty hash for nonexistent file" do
        parser = SchemaParser.new("/nonexistent/file.rb")
        schema = parser.extract_expected_schema

        assert_kind_of Hash, schema
        assert_empty schema
      end
    end
  end
end
