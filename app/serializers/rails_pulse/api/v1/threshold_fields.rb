module RailsPulse
  module Api
    module V1
      # What a route's, query's or job's durations are judged against, so a
      # caller can tell slow from normal without knowing the rules: its usual
      # P95 (null until it has enough history to trust) and its slow, very
      # slow and critical lines, which always apply.
      module ThresholdFields
        def self.for(kind, subject)
          lines = RailsPulse::Thresholds.lines(kind, subject)

          {
            usual_p95_ms: RailsPulse::Thresholds.usual_p95(subject)&.round(2),
            thresholds: {
              slow_ms:      lines[:slow].round(2),
              very_slow_ms: lines[:very_slow].round(2),
              critical_ms:  lines[:critical].round(2),
              source:       RailsPulse::Thresholds.source(kind, subject)
            }
          }
        end
      end
    end
  end
end
