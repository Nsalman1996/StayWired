package audioswitch;

import android.app.Application;
import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Looper;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;

/**
 * Carries a phone call's audio over adb: the caller's voice to stdout, and stdin to the caller.
 * Both are 16 kHz mono 16-bit PCM. Ends when stdin closes, so a lost cable or app also ends it.
 */
public final class CallBridge {
    private static final int RATE = 16000, CHUNK = 640, SHELL_UID = 2000;
    private static final String SHELL = "com.android.shell";

    private static final class ShellContext extends ContextWrapper {
        ShellContext(Context base) { super(base); }
        @Override public String getPackageName() { return SHELL; }
        @Override public String getOpPackageName() { return SHELL; }
        @Override public Context getApplicationContext() { return this; }
        @Override public AttributionSource getAttributionSource() {
            return new AttributionSource.Builder(SHELL_UID).setPackageName(SHELL).build();
        }
    }

    public static void main(String[] args) {
        try {
            AudioManager audio = audioManager();
            if (args.length > 0 && args[0].equals("probe")) {
                System.err.println("mode=" + audio.getMode() + " callAudioSupported="
                        + AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(audio));
            } else if (args.length > 0 && args[0].equals("watch")) {
                watch(audio);
            } else {
                bridge(audio);
            }
            System.exit(0);
        } catch (InvocationTargetException error) {
            System.err.println("error: " + error.getCause());
        } catch (Throwable error) {
            System.err.println("error: " + error);
        }
        System.exit(1);
    }

    private static AudioManager audioManager() throws Exception {
        Looper.prepareMainLooper();
        Class<?> threadClass = Class.forName("android.app.ActivityThread");
        Object thread = threadClass.getMethod("systemMain").invoke(null);
        Context context = new ShellContext((Context) threadClass.getMethod("getSystemContext").invoke(thread));
        Application application = new Application();
        Field base = ContextWrapper.class.getDeclaredField("mBase");
        base.setAccessible(true);
        base.set(application, context);
        Field initial = threadClass.getDeclaredField("mInitialApplication");
        initial.setAccessible(true);
        initial.set(thread, application);
        Constructor<AudioManager> constructor = AudioManager.class.getDeclaredConstructor(Context.class);
        constructor.setAccessible(true);
        return constructor.newInstance(context);
    }

    /** Prints whether calls are supported, then the audio mode each time it changes: 1 ringing, 2 phone call, 3 app call. */
    private static void watch(AudioManager audio) throws Exception {
        System.out.println("supported " + AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(audio));
        Thread ending = new Thread(() -> {
            try { while (System.in.read() >= 0) { } } catch (IOException closed) { }
            System.exit(0);
        });
        ending.start();
        int last = -1;
        while (true) {
            int mode = audio.getMode();
            if (mode != last) System.out.println("mode " + mode);
            if (System.out.checkError()) System.exit(0);
            last = mode;
            Thread.sleep(200);
        }
    }

    private static AudioFormat format(int channel) {
        return new AudioFormat.Builder().setSampleRate(RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(channel).build();
    }

    private static volatile AudioTrack voice;

    /** Started while the phone rings, so that everything is loaded by the time the call connects. */
    private static void bridge(AudioManager audio) throws Exception {
        new Thread(() -> {
            try {
                while (audio.getMode() != AudioManager.MODE_IN_CALL && audio.getMode() != AudioManager.MODE_IN_COMMUNICATION) Thread.sleep(20);
                carryCaller(audio);
            } catch (InvocationTargetException error) {
                System.err.println("error: " + error.getCause());
            } catch (Exception error) {
                System.err.println("error: " + error);
            }
            System.exit(1);
        }).start();
        byte[] buffer = new byte[CHUNK];
        try (FileInputStream in = new FileInputStream(FileDescriptor.in)) {
            int count;
            // Anything said before the call connects is dropped.
            while ((count = in.read(buffer)) > 0) {
                AudioTrack track = voice;
                if (track != null && track.write(buffer, 0, count) < 0) break;
            }
        } catch (IllegalStateException callEnded) {
            // Android releases the track by itself when the call ends.
        }
    }

    private static void carryCaller(AudioManager audio) throws Exception {
        AudioRecord caller = (AudioRecord) AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class)
                .invoke(audio, format(AudioFormat.CHANNEL_IN_MONO));
        AudioTrack track = (AudioTrack) AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class)
                .invoke(audio, format(AudioFormat.CHANNEL_OUT_MONO));
        caller.startRecording();
        track.play();
        voice = track;
        System.err.println("ready");
        Loudness loudness = new Loudness();
        byte[] buffer = new byte[CHUNK];
        try (FileOutputStream out = new FileOutputStream(FileDescriptor.out)) {
            int count;
            while ((count = caller.read(buffer, 0, buffer.length)) > 0) {
                loudness.apply(buffer, count);
                out.write(buffer, 0, count);
            }
        } catch (IOException linkClosed) {
            System.exit(0);
        }
        System.err.println("ended");
        System.exit(0);
    }
}
