namespace CreditShow;

internal static class DockMotion
{
    internal static double LerpAxisDegrees(double current, double target, double t)
    {
        // Stretch has an axis, so opposite directions represent the same ellipse.
        return current + Math.IEEERemainder(target - current, 180.0) * t;
    }

    internal static void StepSpring(ref double value, ref double velocity, double target, double stiffness, double damping, double dt)
    {
        // Exact step for the dock's underdamped springs, independent of how a frame is subdivided.
        var decay = damping * 0.5;
        var frequency = Math.Sqrt(stiffness - decay * decay);
        var (sin, cos) = Math.SinCos(frequency * dt);
        var envelope = Math.Exp(-decay * dt);
        var offset = value - target;
        value = target + envelope * (offset * cos + (velocity + decay * offset) * sin / frequency);
        velocity = envelope * (velocity * cos - (stiffness * offset + decay * velocity) * sin / frequency);
    }
}
