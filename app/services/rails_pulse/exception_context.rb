module RailsPulse
  # What the host app says about the request an exception was raised in,
  # through config.exception_context: the signed-in user, their account, the
  # plan they are on. Only the app knows which of its values identify a user,
  # and a raw session also holds CSRF tokens, Warden salts and flash messages,
  # so Rails Pulse stores what the hook returns and nothing from the session.
  #
  # Stored on an exception occurrence as a Hash with string keys, after
  # filter_parameters, so a key such as "email" or "token" is kept with its
  # value replaced by [FILTERED].
  class ExceptionContext
    MAX_BYTES = 4_096

    class << self
      # Calls config.exception_context with the controller that handled the
      # failing request. A hook that raises is logged and the occurrence is
      # stored without context, since the host is already handling an error.
      def for_controller(controller)
        hook = RailsPulse.configuration.exception_context
        return nil if hook.nil? || controller.nil?

        hook.call(controller)
      rescue => e
        warn("config.exception_context raised #{e.class}: #{e.message}")
        nil
      end

      # Filters a context before it is stored. nil when there is nothing to
      # store, when it is not a Hash, or when it is over MAX_BYTES as JSON.
      def sanitize(context)
        return nil if context.blank?

        unless context.is_a?(Hash)
          warn("config.exception_context must return a Hash, got #{context.class}; nothing stored")
          return nil
        end

        filter   = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
        filtered = filter.filter(context.as_json)

        if filtered.to_json.bytesize > MAX_BYTES
          warn("config.exception_context returned more than #{MAX_BYTES} bytes of JSON; nothing stored")
          return nil
        end

        filtered.presence
      rescue => e
        warn("config.exception_context returned a value that could not be stored (#{e.class}: #{e.message})")
        nil
      end

      private

      def warn(message)
        Rails.logger.warn("[RailsPulse] #{message}")
      end
    end
  end
end
