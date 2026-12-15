module RailsPulse
  class ExceptionOccurrence < RailsPulse::ApplicationRecord
    self.table_name = "rails_pulse_exception_occurrences"

    belongs_to :exception_group, class_name: "RailsPulse::ExceptionGroup"

    serialize :backtrace, type: Array, coder: JSON
    serialize :request_params, type: Hash, coder: JSON
    serialize :request_context, type: Hash, coder: JSON
    serialize :context, type: Hash, coder: JSON

    # The request_url column is a 255-character string, and MySQL rejects a
    # longer value instead of cutting it.
    MAX_REQUEST_URL_LENGTH = 255

    validates :exception_class, presence: true
    validates :occurred_at, presence: true

    scope :recent, -> { order(occurred_at: :desc) }

    def self.ransackable_attributes(auth_object = nil)
      %w[id exception_class message occurred_at request_url environment]
    end

    def self.ransackable_associations(auth_object = nil)
      %w[exception_group]
    end

    def referrer
      request_context["referrer"]
    end

    def request_kind
      request_context["kind"]
    end

    def turbo_frame
      request_context["turbo_frame"]
    end

    # Header values by Rack env name ("HTTP_ACCEPT" => "text/html"); empty
    # when none were recorded.
    def request_headers
      headers = request_context["headers"]
      headers.is_a?(Hash) ? headers : {}
    end

    # "Turbo Frame #comments", "Turbo Stream", "HTML"; nil when nothing was recorded.
    def request_kind_label
      label = RailsPulse::ExceptionRequestContext.kind_label(request_kind)
      return label if turbo_frame.blank?

      [ label, "##{turbo_frame}" ].compact.join(" ")
    end

    def to_breadcrumb
      occurred_at.strftime("%b %d, %Y %l:%M %p")
    end
  end
end
