/// Keep signed motion so small reversals cancel instead of firing wheel steps.
class TouchScroll {
  double _remainder = 0;

  void reset() => _remainder = 0;

  int add(double dy) {
    if (!dy.isFinite) return 0;
    const pixelsPerStep = 4.0;
    // Fractional deltas can add up to just below a whole step.
    const epsilon = 1e-9;
    // The host clamps wheel messages to MAX_WHEEL_DELTA in input_service.rs.
    const maxSteps = 10000.0;
    _remainder += (dy / pixelsPerStep).clamp(-maxSteps, maxSteps);
    final steps = (_remainder + _remainder.sign * epsilon).truncate();
    _remainder -= steps;
    return steps;
  }
}
