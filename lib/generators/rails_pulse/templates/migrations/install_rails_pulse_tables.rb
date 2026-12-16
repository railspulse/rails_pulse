# Creates every Rails Pulse table that does not exist yet. Later schema changes
# arrive as their own migrations from `rails generate rails_pulse:upgrade`.
class InstallRailsPulseTables < ActiveRecord::Migration[<%= Rails::VERSION::MAJOR %>.<%= Rails::VERSION::MINOR %>]
  def up
<%= table_definitions("rails_pulse_schema.rb", "RailsPulse::Schema") %>
  end

  def down
    # Children before the tables they reference
<% %w[operations job_runs jobs summaries rollups exception_occurrences exception_groups requests routes queries deployments events].each do |table| -%>
    drop_table :rails_pulse_<%= table %>, if_exists: true
<% end -%>
  end
end
