package staywired;

import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothServerSocket;
import android.bluetooth.BluetoothSocket;
import android.content.Context;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Looper;
import android.os.SystemClock;
import android.telecom.TelecomManager;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.interfaces.ECPublicKey;
import java.util.ArrayDeque;
import java.util.Arrays;

/**
 * Serves the phone's music and calls over a private Bluetooth link. Started once over the cable, it keeps running after
 * the cable is removed. A computer must be paired and must also know the key set up over the cable.
 *
 * Frames are a type byte, a 16-bit length and a payload. The connection opens with K (public key) and A (proof), and
 * everything after that travels encrypted inside E frames.
 * To the computer: S call status, L volume now, B a bundle of Opus music, Q drop the music sent so far,
 * C caller's voice, P still here. Volumes are sent apart from the music so that a change is heard at once.
 * To the phone: X command, V your voice, P still here.
 */
public final class Agent {
    /** A short fixed list, because macOS answers lookups from an old one. Other apps may already hold some of them. */
    private static final int[] CHANNELS = {29, 28, 27, 26, 25, 24};
    private static final int REMOTE_SUBMIX = 8, MUSIC_RATE = 48000, MUSIC_BLOCK = 960 * 4, VOICE_BLOCK = 640;
    private static final int LOST_AFTER_MS = 4000;
    /** Three packets share one Bluetooth transmission, which leaves far more room on the air than one each. */
    private static final int PACKETS_PER_BUNDLE = 3, MAX_QUEUED_BUNDLES = 50;

    private static AudioManager audio;
    private static TelecomManager telecom;
    private static byte[] key;

    public static void main(String[] args) {
        try {
            key = hex(System.getenv("STAYWIRED_KEY"));
            if (key.length != 32) throw new IllegalArgumentException("missing key");
            audio = CallBridge.audioManager();
            telecom = CallBridge.telecom();
            Constructor<BluetoothManager> constructor = BluetoothManager.class.getDeclaredConstructor(Context.class);
            constructor.setAccessible(true);
            BluetoothAdapter adapter = constructor.newInstance(CallBridge.context()).getAdapter();
            new Thread(() -> serve(adapter)).start();
            Looper.loop();
        } catch (Throwable error) {
            log("error: " + error);
            System.exit(1);
        }
    }

    private static void serve(BluetoothAdapter adapter) {
        while (true) {
            // Reopened each time, because turning Bluetooth off and on closes it.
            try (BluetoothServerSocket server = listen(adapter)) {
                while (true) {
                    BluetoothSocket socket = server.accept();
                    try {
                        new Session(socket).run();
                    } catch (Exception error) {
                        log("session ended: " + error);
                    }
                }
            } catch (Exception error) {
                log("bluetooth: " + error);
                sleep(5000);
            }
        }
    }

    private static BluetoothServerSocket listen(BluetoothAdapter adapter) throws Exception {
        Exception last = null;
        for (int channel : CHANNELS) {
            try {
                // Pairing and encryption are required on this kind of socket.
                Constructor<BluetoothServerSocket> constructor = BluetoothServerSocket.class
                        .getDeclaredConstructor(BluetoothAdapter.class, int.class, boolean.class, boolean.class, int.class);
                constructor.setAccessible(true);
                BluetoothServerSocket server = constructor.newInstance(adapter, BluetoothSocket.TYPE_RFCOMM, true, true, channel);
                Field inner = BluetoothServerSocket.class.getDeclaredField("mSocket");
                inner.setAccessible(true);
                Method bind = BluetoothSocket.class.getDeclaredMethod("bindListen");
                bind.setAccessible(true);
                int error = (int) bind.invoke(inner.get(server));
                if (error == 0) {
                    log("listening on " + channel);
                    return server;
                }
                last = new IOException("error " + error);
                log("channel " + channel + " is taken");
                // Closing a socket that never opened reports an error of its own.
                try { server.close(); } catch (IOException neverOpened) { }
            } catch (InvocationTargetException error) {
                last = (Exception) error.getCause();
                log("channel " + channel + ": " + last);
            }
        }
        throw last;
    }

    private static final class Session {
        private final BluetoothSocket socket;
        private final DataInputStream in;
        private final DataOutputStream out;
        private final ArrayDeque<byte[]> urgent = new ArrayDeque<>(), music = new ArrayDeque<>();
        private volatile boolean open = true, trusted;
        private volatile long lastHeard = System.currentTimeMillis();
        private volatile Call call;
        private LinkCrypto crypto;
        /** Goes up each time the listener interrupts the music. Bundles from an earlier one are not played. */
        private volatile int epoch;
        /** Longest since the last report, in ms: one write to Bluetooth, and one wait for captured sound. */
        private volatile long slowestWrite, slowestCapture;

        Session(BluetoothSocket socket) throws IOException {
            this.socket = socket;
            in = new DataInputStream(socket.getInputStream());
            out = new DataOutputStream(socket.getOutputStream());
        }

        void run() throws Exception {
            Thread watchdog = new Thread(this::watchForLoss);
            watchdog.start();
            try {
                if (!prove()) { log("rejected a computer without the key"); return; }
                trusted = true;
                log("connected");
                start(this::writeFrames);
                start(this::sendMusic);
                start(this::reportCalls);
                start(this::watchPlayback);
                read();
            } finally {
                close("link closed");
                watchdog.join(5000);
            }
        }

        private void start(Runnable work) {
            new Thread(() -> {
                try { work.run(); } catch (Throwable error) { close("error: " + error); }
            }).start();
        }

        /** Agrees on fresh encryption keys. Each side proves it knows the shared key without sending it. */
        private boolean prove() throws Exception {
            KeyPair mine = LinkCrypto.newKeyPair();
            out.write(frame('K', LinkCrypto.encode((ECPublicKey) mine.getPublic())));
            if (in.readUnsignedByte() != 'A' || in.readUnsignedShort() != LinkCrypto.PUBLIC_KEY_BYTES + 32) return false;
            byte[] theirs = new byte[LinkCrypto.PUBLIC_KEY_BYTES], proof = new byte[32];
            in.readFully(theirs);
            in.readFully(proof);
            crypto = new LinkCrypto(key, mine, theirs);
            if (!crypto.isProof(proof, "computer")) return false;
            out.write(frame('A', crypto.proof("phone")));
            return true;
        }

        private void watchForLoss() {
            while (open) {
                sleep(500);
                if (System.currentTimeMillis() - lastHeard > LOST_AFTER_MS) close("computer out of reach");
                else if (trusted) {
                    int waiting;
                    synchronized (urgent) { waiting = music.size(); }
                    send('P', new byte[] {(byte) waiting, tens(slowestWrite), tens(slowestCapture)});
                    slowestWrite = slowestCapture = 0;
                }
            }
        }

        /** Music is paused while the speaker is still silenced, so it never comes out loud. */
        private void close(String reason) {
            synchronized (this) {
                if (!open) return;
                open = false;
            }
            log(reason);
            if (trusted) {
                shell("cmd media_session dispatch pause");
                sleep(300);
            }
            Call current = call;
            if (current != null) current.stop();
            synchronized (urgent) { urgent.notifyAll(); }
            try { socket.close(); } catch (IOException ignored) { }
        }

        void send(char type, byte[] payload) {
            synchronized (urgent) {
                if (type == 'B') {
                    // Dropping late music keeps it from drifting further and further behind.
                    if (music.size() >= MAX_QUEUED_BUNDLES) music.removeFirst();
                    music.add(message(type, payload));
                } else if (urgent.size() < 100) {
                    urgent.add(message(type, payload));
                }
                urgent.notifyAll();
            }
        }

        private void writeFrames() {
            try {
                while (true) {
                    byte[] next;
                    synchronized (urgent) {
                        while (open && urgent.isEmpty() && music.isEmpty()) urgent.wait();
                        if (!open) return;
                        next = urgent.isEmpty() ? music.removeFirst() : urgent.removeFirst();
                    }
                    long started = SystemClock.elapsedRealtime();
                    out.write(frame('E', crypto.seal(next)));
                    slowestWrite = Math.max(slowestWrite, SystemClock.elapsedRealtime() - started);
                }
            } catch (IOException | InterruptedException | GeneralSecurityException error) {
                close("link lost");
            }
        }

        private void read() throws IOException, GeneralSecurityException {
            while (open) {
                if (in.readUnsignedByte() != 'E') throw new IOException("unprotected message");
                byte[] sealed = new byte[in.readUnsignedShort()];
                in.readFully(sealed);
                // Fails, and ends the session, if anything about the message was changed.
                byte[] message = crypto.open(sealed), payload = Arrays.copyOfRange(message, 1, message.length);
                int type = message[0];
                lastHeard = System.currentTimeMillis();
                if (type == 'V') {
                    Call current = call;
                    if (current != null) current.speak(payload);
                } else if (type == 'X') {
                    command(new String(payload, StandardCharsets.UTF_8));
                }
            }
        }

        private void command(String name) {
            switch (name) {
                case "pause": start(() -> shell("cmd media_session dispatch pause")); break;
                case "answer": start(() -> shell("input keyevent KEYCODE_CALL")); break;
                // Outside a call this key would turn the screen off.
                case "end": start(() -> { if (audio.getMode() != AudioManager.MODE_NORMAL) shell("input keyevent KEYCODE_ENDCALL"); }); break;
                case "keep-paused": start(this::keepPaused); break;
                case "call-start":
                    if (call == null) {
                        call = new Call(this);
                        start(call::run);
                    }
                    break;
                case "call-stop":
                    Call current = call;
                    if (current != null) current.stop();
                    break;
                default: log("unknown command");
            }
        }

        /** Waits for the music app to resume after a call, then pauses it once. */
        private void keepPaused() {
            shell("for i in $(seq 1 15); do if dumpsys media_session | grep -q state=PLAYING; then cmd media_session dispatch pause; break; fi; sleep 0.2; done");
        }

        /** Capturing the output also silences the phone's own speaker. */
        private void sendMusic() {
            AudioFormat format = new AudioFormat.Builder().setSampleRate(MUSIC_RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(AudioFormat.CHANNEL_IN_STEREO).build();
            AudioRecord record = new AudioRecord.Builder().setContext(CallBridge.context()).setAudioSource(REMOTE_SUBMIX)
                    .setAudioFormat(format).setBufferSizeInBytes(MUSIC_BLOCK * 8).build();
            MediaCodec encoder = null;
            try {
                encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS);
                MediaFormat opus = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, MUSIC_RATE, 2);
                opus.setInteger(MediaFormat.KEY_BIT_RATE, 96000);
                opus.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, MUSIC_BLOCK);
                encoder.configure(opus, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
                encoder.start();
                record.startRecording();
                MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
                byte[] block = new byte[MUSIC_BLOCK];
                long frames = 0;
                Volume volume = new Volume();
                send('L', volume.bytes());
                int quiet = 0, bundled = 0, bundleEpoch = 0;
                ByteArrayOutputStream bundle = new ByteArrayOutputStream();
                while (open) {
                    int filled = 0;
                    long waitedFrom = SystemClock.elapsedRealtime();
                    while (filled < block.length) {
                        int count = record.read(block, filled, block.length - filled);
                        if (count <= 0) throw new IOException("music capture stopped: " + count);
                        filled += count;
                    }
                    long now = SystemClock.elapsedRealtime();
                    slowestCapture = Math.max(slowestCapture, now - waitedFrom);
                    if (volume.changed()) send('L', volume.bytes());
                    quiet = isSilent(block) ? quiet + 1 : 0;
                    // Nothing is sent while nothing plays, which leaves the link to calls and saves power.
                    if (quiet > 50 || call != null) continue;
                    int input = encoder.dequeueInputBuffer(100000);
                    if (input >= 0) {
                        ByteBuffer buffer = encoder.getInputBuffer(input);
                        buffer.clear();
                        buffer.put(block);
                        encoder.queueInputBuffer(input, 0, block.length, frames * 1000000 / MUSIC_RATE, 0);
                        frames += 960;
                    }
                    int output;
                    while ((output = encoder.dequeueOutputBuffer(info, 0)) >= 0) {
                        if ((info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && info.size > 0) {
                            byte[] packet = new byte[info.size];
                            ByteBuffer buffer = encoder.getOutputBuffer(output);
                            buffer.position(info.offset);
                            buffer.get(packet);
                            if (bundled > 0 && bundleEpoch != epoch) {
                                bundle.reset();
                                bundled = 0;
                            }
                            if (bundled == 0) {
                                bundleEpoch = epoch;
                                bundle.write(bundleEpoch);
                                bundle.write((int) (now >> 8));
                                bundle.write((int) now);
                            }
                            bundle.write(packet.length >> 8);
                            bundle.write(packet.length);
                            bundle.write(volume.bytes(), 0, 2);
                            bundle.write(packet, 0, packet.length);
                            if (++bundled == PACKETS_PER_BUNDLE) {
                                send('B', bundle.toByteArray());
                                bundle.reset();
                                bundled = 0;
                            }
                        }
                        encoder.releaseOutputBuffer(output, false);
                    }
                }
            } catch (IOException error) {
                close("error: " + error);
            } finally {
                record.release();
                if (encoder != null) encoder.release();
            }
        }

        private void watchPlayback() {
            PlaybackWatcher watcher = new PlaybackWatcher(CallBridge.context());
            while (open) {
                try {
                    if (watcher.wasInterrupted()) {
                        synchronized (urgent) {
                            epoch = (epoch + 1) & 0xff;
                            music.clear();
                        }
                        send('Q', new byte[] {(byte) epoch});
                    }
                } catch (RuntimeException unavailable) {
                    // Pausing then just takes as long as the sound already on its way.
                    log("cannot watch playback: " + unavailable);
                    return;
                }
                sleep(100);
            }
        }

        private void reportCalls() {
            try {
                send('S', text("version " + System.getenv("STAYWIRED_VERSION")));
                send('S', text("supported " + AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(audio)));
                int last = -1;
                while (open) {
                    int raw = audio.getMode(), mode = CallBridge.callMode(raw);
                    // A redirected call hides its end from the audio mode.
                    if (raw != mode && !CallBridge.isInCall(telecom)) {
                        mode = AudioManager.MODE_NORMAL;
                        Call current = call;
                        if (current != null) current.stop();
                    }
                    if (mode != last) send('S', text("mode " + mode));
                    last = mode;
                    sleep(200);
                }
            } catch (Exception error) {
                close("error: " + error);
            }
        }
    }

    /** One call's audio. Created while the phone rings; it waits for the call to connect. */
    private static final class Call {
        private final Session session;
        private volatile boolean active = true;
        private volatile AudioTrack voice;

        Call(Session session) { this.session = session; }

        void stop() { active = false; }

        void speak(byte[] coded) {
            AudioTrack track = voice;
            if (track == null) return;
            byte[] pcm = MuLaw.decode(coded);
            // Never waits, so a slow call cannot hold up commands.
            try { track.write(pcm, 0, pcm.length, AudioTrack.WRITE_NON_BLOCKING); } catch (IllegalStateException callEnded) { }
        }

        void run() {
            AudioRecord caller = null;
            AudioTrack track = null;
            boolean redirected = false;
            try {
                while (active && audio.getMode() != AudioManager.MODE_IN_CALL && audio.getMode() != AudioManager.MODE_IN_COMMUNICATION) sleep(20);
                if (!active) return;
                if (CallBridge.isInCall(telecom)) {
                    int mode = audio.getMode() == AudioManager.MODE_IN_COMMUNICATION ? CallBridge.MODE_COMMUNICATION_REDIRECT : CallBridge.MODE_CALL_REDIRECT;
                    audio.setMode(mode);
                    redirected = true;
                    for (int i = 0; i < 25 && audio.getMode() != mode; i++) sleep(20);
                    log("phone silenced: " + (audio.getMode() == mode));
                }
                caller = (AudioRecord) AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class)
                        .invoke(audio, CallBridge.format(AudioFormat.CHANNEL_IN_MONO));
                track = (AudioTrack) AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class)
                        .invoke(audio, CallBridge.format(AudioFormat.CHANNEL_OUT_MONO));
                caller.startRecording();
                track.play();
                voice = track;
                log("call audio ready");
                Loudness loudness = new Loudness();
                byte[] block = new byte[VOICE_BLOCK];
                int count;
                while (active && (count = caller.read(block, 0, block.length)) > 0) {
                    loudness.apply(block, count);
                    session.send('C', MuLaw.encode(block, count));
                }
            } catch (Exception error) {
                log("call: " + (error.getCause() != null ? error.getCause() : error));
            } finally {
                voice = null;
                if (track != null) track.release();
                if (caller != null) caller.release();
                if (redirected) audio.setMode(AudioManager.MODE_NORMAL);
                session.call = null;
                session.send('S', text("call-audio ended"));
            }
        }
    }

    /** The phone's music volume as the gain Android applies to the sound before it is captured. */
    private static final class Volume {
        private int index = -1;
        private byte[] gain = new byte[2];

        boolean changed() {
            int now = audio.isStreamMute(AudioManager.STREAM_MUSIC) ? 0 : audio.getStreamVolume(AudioManager.STREAM_MUSIC);
            if (now == index) return false;
            index = now;
            int value = (int) Math.round(gain(now) * 65535);
            gain = new byte[] {(byte) (value >> 8), (byte) value};
            return true;
        }

        byte[] bytes() {
            if (index < 0) changed();
            return gain;
        }

        private static double gain(int index) {
            if (index == 0) return 0;
            for (int device : new int[] {AudioDeviceInfo.TYPE_REMOTE_SUBMIX, AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}) {
                try {
                    return Math.min(1, Math.pow(10, audio.getStreamVolumeDb(AudioManager.STREAM_MUSIC, index, device) / 20));
                } catch (IllegalArgumentException unknownDevice) { }
            }
            return 1;
        }
    }

    private static boolean isSilent(byte[] block) {
        for (byte b : block) if (b != 0) return false;
        return true;
    }

    private static byte tens(long ms) { return (byte) Math.min(255, ms / 10); }

    private static byte[] message(char type, byte[] payload) {
        return ByteBuffer.allocate(1 + payload.length).put((byte) type).put(payload).array();
    }

    private static byte[] frame(char type, byte[] payload) {
        return ByteBuffer.allocate(3 + payload.length).put((byte) type).putShort((short) payload.length).put(payload).array();
    }

    private static byte[] hex(String text) {
        byte[] bytes = new byte[text == null ? 0 : text.length() / 2];
        for (int i = 0; i < bytes.length; i++) bytes[i] = (byte) Integer.parseInt(text.substring(i * 2, i * 2 + 2), 16);
        return bytes;
    }

    private static byte[] text(String text) { return text.getBytes(StandardCharsets.UTF_8); }

    private static void shell(String command) {
        try {
            new ProcessBuilder("sh", "-c", command).redirectErrorStream(true).start().waitFor();
        } catch (IOException | InterruptedException error) {
            log("command: " + error);
        }
    }

    private static void sleep(long ms) {
        try { Thread.sleep(ms); } catch (InterruptedException ignored) { }
    }

    private static void log(String text) { System.out.println(text); }
}
