module RailsPulse
  module DetailCaptureHelper
    # The panel info (see components/_panel) for a panel built from
    # individual requests under store_full_details = :auto: those rows are the
    # kept subset, but every aggregate still counts all traffic (decision
    # 0022). nil under :all.
    def detail_capture_info(text)
      return unless RailsPulse.configuration.sampled_detail?

      { heading: "Full details", lines: [ text, "Rails Pulse keeps #{RailsPulse.configuration.full_details_description}." ] }
    end
  end
end
