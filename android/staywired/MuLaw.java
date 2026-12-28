package staywired;

/** Halves speech from 16 to 8 bits a sample (G.711), so both voices fit on a Bluetooth link. */
final class MuLaw {
    private static final int BIAS = 0x84, CLIP = 32635;

    static byte[] encode(byte[] pcm, int length) {
        byte[] out = new byte[length / 2];
        for (int i = 0; i < out.length; i++) {
            int sample = (short) ((pcm[i * 2] & 0xff) | (pcm[i * 2 + 1] << 8));
            int sign = sample < 0 ? 0x80 : 0;
            int size = Math.min(Math.abs(sample), CLIP) + BIAS;
            int exponent = 31 - Integer.numberOfLeadingZeros(size) - 7;
            out[i] = (byte) ~(sign | (exponent << 4) | ((size >> (exponent + 3)) & 0x0f));
        }
        return out;
    }

    static byte[] decode(byte[] coded) {
        byte[] out = new byte[coded.length * 2];
        for (int i = 0; i < coded.length; i++) {
            int value = ~coded[i] & 0xff;
            int size = ((((value & 0x0f) << 3) + BIAS) << ((value >> 4) & 7)) - BIAS;
            int sample = (value & 0x80) != 0 ? -size : size;
            out[i * 2] = (byte) sample;
            out[i * 2 + 1] = (byte) (sample >> 8);
        }
        return out;
    }
}
