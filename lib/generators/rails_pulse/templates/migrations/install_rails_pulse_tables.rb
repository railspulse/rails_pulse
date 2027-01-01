# Creates every Rails Pulse table that does not exist yet. Later schema changes
# arrive as their own migrations from `rails generate rails_pulse:upgrade`.
<% if @included_migrations.present? -%>
#
# The tables below already include the changes these earlier migrations made,
# so the upgrade generator does not copy them. Keep the list as it is.
<% @included_migrations.each do |name| -%>
# rails_pulse:includes <%= name %>
<% end -%>
<% end -%>
class InstallRailsPulseTables < ActiveRecord::Migration[<%= Rails::VERSION::MAJOR %>.<%= Rails::VERSION::MINOR %>]
  def up
<%= table_definitions("rails_pulse_schema.rb", "RailsPulse::Schema") %>
  end

<% if @tables_predate_migration -%>
  # The tables were already here when this migration was added, so a rollback
  # must not take them and their data with it.
  def down
    raise ActiveRecord::IrreversibleMigration,
          "This migration was added to an app that already had the Rails Pulse tables, " \
          "so it does not drop them. To remove Rails Pulse, drop the rails_pulse_* tables yourself."
  end
<% else -%>
  def down
    # Children before the tables they reference
<% %w[operations job_runs jobs summaries rollups exception_occurrences exception_groups requests routes queries deployments events].each do |table| -%>
    drop_table :rails_pulse_<%= table %>, if_exists: true
<% end -%>
  end
<% end -%>
end
