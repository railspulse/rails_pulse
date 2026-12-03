require "test_helper"
require "capybara/rails"
require "capybara/minitest"

# Explicitly require support modules
require_relative "database_helpers"
require_relative "factory_helpers"
require_relative "smoke_test_helpers"

# Chrome throws UnknownError (CDP -32000, "Node with given id does not belong to the
# document") when a DOM node is detached mid-query — e.g. a form submit replacing the page
# while Capybara is reading a dialog it already matched. Capybara only auto-retries on
# StaleElementReferenceError, so without this patch the suite crashes.
#
# visible? returning false excludes the detached node from selector results.
# visible_text/all_text returning "" lets assert_no_selector finish building its
# ExpectationNotMet message (which maps .text over matches) so synchronize can retry.
#
# click hits the same detached-node error when the element is found right as a prior
# navigation/re-render swaps it out (e.g. clicking the global-filters button right after a
# page reload). Capybara::Node::Element#click already wraps the driver call in
# `synchronize`, which reloads the element and retries — but only for errors in
# `driver.invalid_element_errors` (StaleElementReferenceError et al), not this UnknownError.
# Re-raising as StaleElementReferenceError routes it into that existing retry path.
module CapybaraDetachedNodeFix
  DETACHED_NODE_MSG = "Node with given id does not belong to the document"

  def visible?
    super
  rescue Selenium::WebDriver::Error::UnknownError => e
    raise unless detached_node_error?(e)
    false
  end

  def visible_text
    super
  rescue Selenium::WebDriver::Error::UnknownError => e
    raise unless detached_node_error?(e)
    ""
  end

  def all_text
    super
  rescue Selenium::WebDriver::Error::UnknownError => e
    raise unless detached_node_error?(e)
    ""
  end

  def click(...)
    super
  rescue Selenium::WebDriver::Error::UnknownError => e
    raise unless detached_node_error?(e)
    raise Selenium::WebDriver::Error::StaleElementReferenceError, e.message
  end

  private

  def detached_node_error?(error)
    error.message.include?(DETACHED_NODE_MSG)
  end
end

Capybara::Selenium::ChromeNode.prepend(CapybaraDetachedNodeFix)

# Capybara resets Chrome between tests with the CDP command Storage.clearDataForOrigin
# and origin "*". Chrome 158 validates that argument as a URL and answers "invalid
# argument: * is not a valid URL", which errors every system test at teardown.
#
# Storage.clearCookies takes no origin and clears cookies everywhere. Local storage has no
# all-origins command, so it is cleared for the Capybara server's origin, the only one the
# suite visits.
module CapybaraChromeWildcardOriginFix
  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    types = params[:storageTypes].to_s.split(",") - [ "cookies" ]
    origin = Capybara.current_session.server&.base_url
    super("Storage.clearCookies")
    super(cmd, origin: origin, storageTypes: types.join(",")) if origin && types.any?
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(CapybaraChromeWildcardOriginFix)

# Mocha 2.7.1 bug: ActionDispatch::SystemTestCase's after_teardown fires mocha_teardown
# even when mocha_setup never ran. Mockery.teardown calls @instances.pop but @instances
# is nil when setup was skipped, crashing with NoMethodError. Guard the class-level teardown.
if defined?(Mocha::Mockery)
  module MochaNilSafeTeardown
    def teardown(origin = nil)
      return unless @instances&.any?
      super
    end
  end
  Mocha::Mockery.singleton_class.prepend(MochaNilSafeTeardown)
end

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  Capybara.server = :puma, { Silent: true }

  # A visible Chrome on Linux needs a display. Without one Chrome exits at
  # launch and Selenium reports only "session not created: Chrome instance
  # exited", which hides the cause. Terminal multiplexers whose server started
  # outside the desktop session commonly lack these variables.
  if ENV["BROWSER"] == "true" && RUBY_PLATFORM.include?("linux") && ENV["WAYLAND_DISPLAY"].to_s.empty? && ENV["DISPLAY"].to_s.empty?
    abort "BROWSER=true opens a visible Chrome window, but neither WAYLAND_DISPLAY nor DISPLAY is set in this shell. " \
          "Set the one your desktop uses (for example WAYLAND_DISPLAY=wayland-1), or drop BROWSER=true to run headless."
  end

  driven_by :selenium, using: :chrome, screen_size: [ 1400, 1400 ] do |options|
    options.add_argument("--headless") unless ENV["BROWSER"] == "true"
    options.add_argument("--disable-dev-shm-usage")
    options.add_argument("--no-sandbox")
    options.add_argument("--disable-gpu")
    options.add_argument("--disable-web-security")
    options.add_argument("--disable-features=VizDisplayCompositor")
    options.add_argument("--ignore-certificate-errors")
    options.add_argument("--disable-extensions")
  end

  # Include test helpers
  include DatabaseHelpers
  include FactoryHelpers
  include SmokeTestHelpers

  def setup
    setup_test_database
    super
  end

  # The dashboard leaves storage record counts out on SQLite.
  def sqlite_adapter?
    RailsPulse::ApplicationRecord.connection.adapter_name.downcase.include?("sqlite")
  end

  def teardown
    super
    teardown_test_database if respond_to?(:teardown_test_database)
  end

  # Override to handle background errors
  def run(*)
    result = super
    # Clear any background JavaScript errors that don't affect the main test
    if page.driver.respond_to?(:browser) && page.driver.browser.respond_to?(:logs)
      begin
        page.driver.browser.logs.get(:browser)
      rescue
        # Ignore any log access errors
      end
    end
    result
  end

  private

  # Helper to visit RailsPulse routes
  def visit_rails_pulse_path(path)
    visit "/rails_pulse#{path}"
  end
end
