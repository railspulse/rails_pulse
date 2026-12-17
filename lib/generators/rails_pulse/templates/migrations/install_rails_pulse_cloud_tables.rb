# Creates the Rails Pulse Cloud tables that do not exist yet.
class InstallRailsPulseCloudTables < ActiveRecord::Migration[<%= Rails::VERSION::MAJOR %>.<%= Rails::VERSION::MINOR %>]
  def up
<%= table_definitions("rails_pulse_cloud_schema.rb", "RailsPulse::CloudSchema") %>
  end

  def down
    drop_table :rails_pulse_cloud_batches, if_exists: true
    drop_table :rails_pulse_cloud_installations, if_exists: true
  end
end
