require "test_helper"

module RailsPulse
  class ApplicationRecordTest < ActiveSupport::TestCase
    class UnconnectedRecord < RailsPulse::ApplicationRecord
      self.abstract_class = true
    end

    # Edge Cases

    test "a connects_to target missing from database.yml says which setting asked for it" do
      error = assert_raises(ActiveRecord::AdapterNotSpecified) do
        UnconnectedRecord.connect_to_configured_database(database: { writing: :no_such_database, reading: :no_such_database })
      end

      assert_includes error.message, "no_such_database"
      assert_includes error.message, "config.connects_to in config/initializers/rails_pulse.rb"
      assert_includes error.message, "for the test environment"
    end
  end
end
