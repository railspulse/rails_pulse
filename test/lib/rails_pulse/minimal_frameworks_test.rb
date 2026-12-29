require "test_helper"
require "open3"

# The dummy app loads rails/all, whose frameworks bring in ActiveSupport extensions
# the gem could come to rely on by accident. `rails new --minimal` loads far fewer.
class RailsPulse::MinimalFrameworksTest < ActiveSupport::TestCase
  MINIMAL_FRAMEWORKS = %w[
    rails active_model/railtie active_record/railtie action_controller/railtie action_view/railtie
  ].freeze

  test "the gem loads in an app with only the frameworks of rails new --minimal" do
    requires = (MINIMAL_FRAMEWORKS + %w[rails_pulse]).map { |name| "require #{name.inspect}" }
    script = (requires + [ "puts RailsPulse::DetailCapture::REFRESH_INTERVAL.to_i" ]).join("; ")

    output, status = Open3.capture2e(RbConfig.ruby, "-I", RailsPulse::Engine.root.join("lib").to_s, "-rbundler/setup", "-e", script)

    assert_predicate status, :success?, output
    assert_equal "600", output.lines.last.chomp
  end
end
