using System.Diagnostics;

namespace CreditShow;

internal struct AnimationFrameClock
{
    private long _start;
    private TimeSpan? _previous;

    public void Start()
    {
        _start = Stopwatch.GetTimestamp();
        _previous = null;
    }

    public bool TryAdvance(TimeSpan renderingTime, out double seconds)
    {
        // Follow the compositor timeline, not the jitter between UI thread callbacks.
        seconds = _previous is { } previous
            ? (renderingTime - previous).TotalSeconds
            : Stopwatch.GetElapsedTime(_start).TotalSeconds;
        _previous = renderingTime;
        if (seconds <= 0)
        {
            return false;
        }

        seconds = Math.Min(seconds, 1.0 / 15.0);
        return true;
    }
}
