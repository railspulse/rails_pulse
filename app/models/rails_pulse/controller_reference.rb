module RailsPulse
  # Reads a Ruby controller name (`Api::V1::ClientsController#search`) as the
  # controller action Rails Pulse records (`api/v1/clients#search`).
  #
  # The recorded value comes from the router's path parameters, so a caller
  # working from the code, where the class name is what is in front of it,
  # would otherwise match nothing.
  module ControllerReference
    # A whole constant path ending in Controller, with an optional action.
    # Anything looser (a path, a fragment, lower case) is not a class name and
    # is left to match as the text it is.
    PATTERN = /\A(?:::)?(?<controller>(?:[A-Z]\w*::)*[A-Z]\w*)Controller(?:#(?<action>\w+[?!]?))?\z/

    module_function

    # The class name is underscored with the host's inflections, the same way
    # Rails derives a controller's path from its class, so a host that declares
    # `inflect.acronym "API"` has API::ClientsController read as `api/clients`.
    # A route whose controller segment does not survive that round trip
    # (`v_1/clients`, served by V1::ClientsController) is not found this way.
    #
    # @param value [#to_s] a filter value supplied by an API caller
    # @return [String, nil] the recorded form, or nil when the value is not a
    #   controller name
    def to_controller_action(value)
      match = PATTERN.match(value.to_s.strip)
      return nil unless match

      [ match[:controller].underscore, match[:action] ].compact.join("#")
    end

    # @param value [#to_s] a filter value supplied by an API caller
    # @return [String] the recorded form of a controller name; any other value
    #   as it was given
    def normalize(value)
      to_controller_action(value) || value.to_s
    end

    # For a column that can hold either form: requests recorded by early
    # versions kept the class name.
    #
    # @param value [#to_s] a filter value supplied by an API caller
    # @return [Array<String>] the value as given, then its recorded form when
    #   it is a controller name
    def terms(value)
      [ value.to_s, to_controller_action(value) ].compact.uniq
    end
  end
end
