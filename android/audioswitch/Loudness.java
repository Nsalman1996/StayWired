package audioswitch;

/** Brings quiet callers up to a comfortable level, and backs off at once when they get loud. */
final class Loudness {
    private static final double TARGET = 16000, LIMIT = 30000, MAX_GAIN = 5, RELEASE = 0.99;
    private double envelope = TARGET / MAX_GAIN;
    private double gain = MAX_GAIN;

    /** Adjusts 16-bit little-endian samples in place. */
    void apply(byte[] pcm, int length) {
        int peak = 0;
        for (int i = 0; i + 1 < length; i += 2) peak = Math.max(peak, Math.abs(sample(pcm, i)));
        envelope = Math.max(peak, Math.max(TARGET / MAX_GAIN, envelope * RELEASE));
        double next = Math.max(1, TARGET / envelope);
        if (peak * next > LIMIT) next = LIMIT / peak;
        // Moving to the new level across the block avoids clicks.
        double from = peak * gain > LIMIT ? next : gain;
        int samples = length / 2;
        for (int i = 0; i < samples; i++) {
            int value = (int) Math.round(sample(pcm, i * 2) * (from + (next - from) * i / samples));
            value = Math.max(-32768, Math.min(32767, value));
            pcm[i * 2] = (byte) value;
            pcm[i * 2 + 1] = (byte) (value >> 8);
        }
        gain = next;
    }

    private static int sample(byte[] pcm, int i) { return (short) ((pcm[i] & 0xff) | (pcm[i + 1] << 8)); }
}
