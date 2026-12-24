module RailsPulse
  class ApplicationRecord < ActiveRecord::Base
    self.abstract_class = true

    # connects_to, with the fix spelled out when config/database.yml has no
    # such database: Rails' own error names the database but not the setting
    # that asked for it.
    def self.connect_to_configured_database(target)
      connects_to(**target)
    rescue ActiveRecord::AdapterNotSpecified => e
      raise e.class, <<~MESSAGE.chomp
        #{e.message}

        Rails Pulse: config.connects_to in config/initializers/rails_pulse.rb points at a database that
        config/database.yml does not define for the #{Rails.env} environment. Add it under every environment
        (rails generate rails_pulse:install --database=separate prints the entry), or remove
        config.connects_to to keep Rails Pulse in your primary database.
      MESSAGE
    end

    connect_to_configured_database(RailsPulse.connects_to) if RailsPulse.connects_to
  end
end
