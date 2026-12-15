module RailsPulse
  module Api
    module V1
      class ExceptionOccurrenceSerializer
        def self.serialize(occurrence)
          {
            id:             occurrence.id,
            exception_class: occurrence.exception_class,
            message:        FreeText.call(occurrence.message),
            occurred_at:    occurrence.occurred_at,
            request_method: occurrence.request_method,
            request_url:    FreeText.call(occurrence.request_url),
            request_params: FreeText.call(occurrence.request_params.presence),
            request_headers: FreeText.call(occurrence.request_headers.presence),
            request_kind:   occurrence.request_kind,
            turbo_frame:    occurrence.turbo_frame,
            referrer:       FreeText.call(occurrence.referrer),
            context:        FreeText.call(occurrence.context.presence),
            environment:    occurrence.environment,
            deploy_sha:     occurrence.deploy_sha,
            backtrace:      Array(occurrence.backtrace)
          }
        end
      end
    end
  end
end
