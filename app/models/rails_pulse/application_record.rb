module RailsPulse
  class ApplicationRecord < ActiveRecord::Base
    self.abstract_class = true

    if RailsPulse.connects_to
      begin
        connects_to(**RailsPulse.connects_to)
      rescue ActiveRecord::AdapterNotSpecified => e
        raise e.class, <<~MESSAGE.chomp
          #{e.message}

          Rails Pulse: config.connects_to in config/initializers/rails_pulse.rb points at a database that
          config/database.yml does not define for the #{Rails.env} environment. Add it under every environment
          (rails generate rails_pulse:install --database=separate prints the entry), or remove
          config.connects_to to keep Rails Pulse in your primary database.
        MESSAGE
      end
    end
  end
end
