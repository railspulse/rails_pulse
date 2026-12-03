module RailsPulse
  module Api
    module V1
      # Fields a caller could read a customer value out of pass through here,
      # so config.api_free_text = :redact holds back what was stored whatever
      # the write-time sanitizer let through. Nothing recorded stays nil, so a
      # caller can tell "no message" from "a message it is not shown".
      module FreeText
        MARKER = "[redacted: config.api_free_text is :redact]".freeze

        def self.redact?
          RailsPulse.configuration.api_free_text == :redact
        end

        def self.call(value)
          return value if value.blank? || !redact?

          MARKER
        end
      end
    end
  end
end
