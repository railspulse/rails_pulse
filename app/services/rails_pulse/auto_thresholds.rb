module RailsPulse
  # The slow, very slow and critical lines of one route, query or job, drawn
  # from its own baseline P95: slow is over what is normal for it, very slow
  # twice that and critical four times. A 3s report and a 40ms API endpoint
  # are each judged by their own standard.
  #
  # The floor keeps the lines of very fast subjects out of jitter: a health
  # check with a 2ms P95 would otherwise be critical at 8ms.
  module AutoThresholds
    FLOORS = { route: 50.0, query: 5.0, job: 100.0 }.freeze
    MULTIPLES = { slow: 1, very_slow: 2, critical: 4 }.freeze

    # nil when there is no baseline P95 to draw from.
    def self.for(kind, p95)
      floor = FLOORS.fetch(kind)
      return if p95.nil?

      slow = [ p95.to_f, floor ].max
      MULTIPLES.transform_values { |multiple| slow * multiple }
    end
  end
end
