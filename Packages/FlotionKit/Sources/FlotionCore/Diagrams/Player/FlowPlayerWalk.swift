extension DiagramTemplate {
    /// Walk playback for figures with `lens.walk`. Implemented in P3.
    static let flowPlayerWalk = #"""
          const walkApi = {
            stop() {},
            isPlaying() { return false; },
          };
        """#
}
