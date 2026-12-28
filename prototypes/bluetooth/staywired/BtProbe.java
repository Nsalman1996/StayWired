package staywired;

import android.app.Application;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothServerSocket;
import android.bluetooth.BluetoothSocket;
import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.os.Looper;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.util.UUID;

/** Prototype: measures a private Bluetooth data link. 'T' sends data for 6 s; any other byte is echoed. */
public final class BtProbe {
    static final UUID SERVICE = UUID.fromString("7b1d5c1e-6f3a-4c59-9a57-53746179576a");

    static final class ShellContext extends ContextWrapper {
        ShellContext(Context base) { super(base); }
        @Override public String getPackageName() { return "com.android.shell"; }
        @Override public String getOpPackageName() { return "com.android.shell"; }
        @Override public Context getApplicationContext() { return this; }
        @Override public AttributionSource getAttributionSource() {
            return new AttributionSource.Builder(2000).setPackageName("com.android.shell").build();
        }
    }

    public static void main(String[] args) {
        try {
            Looper.prepareMainLooper();
            Class<?> type = Class.forName("android.app.ActivityThread");
            java.lang.reflect.Method modules = type.getDeclaredMethod("initializeMainlineModules");
            modules.setAccessible(true);
            modules.invoke(null);
            Object thread = type.getMethod("systemMain").invoke(null);
            Context context = new ShellContext((Context) type.getMethod("getSystemContext").invoke(thread));
            Application app = new Application();
            Field base = ContextWrapper.class.getDeclaredField("mBase");
            base.setAccessible(true);
            base.set(app, context);
            Field initial = type.getDeclaredField("mInitialApplication");
            initial.setAccessible(true);
            initial.set(thread, app);
            Constructor<BluetoothManager> constructor = BluetoothManager.class.getDeclaredConstructor(Context.class);
            constructor.setAccessible(true);
            BluetoothAdapter adapter = constructor.newInstance(context).getAdapter();
            System.out.println("bluetooth on: " + adapter.isEnabled());
            new Thread(() -> {
                try { serve(adapter); } catch (Throwable error) { error.printStackTrace(System.out); }
                System.exit(0);
            }).start();
            Looper.loop();
        } catch (Throwable error) {
            error.printStackTrace(System.out);
            System.exit(1);
        }
    }

    static void serve(BluetoothAdapter adapter) throws Exception {
        // Only a paired computer can connect, over an encrypted link.
        BluetoothServerSocket server = adapter.listenUsingRfcommWithServiceRecord("StayWired", SERVICE);
        System.out.println("listening on " + BluetoothServerSocket.class.getMethod("getChannel").invoke(server));
        BluetoothSocket socket = server.accept();
        System.out.println("connected, max packet " + socket.getMaxTransmitPacketSize());
        InputStream in = socket.getInputStream();
        OutputStream out = socket.getOutputStream();
        int command;
        while ((command = in.read()) >= 0) {
            if (command == 'T') {
                byte[] block = new byte[900];
                long end = System.nanoTime() + 6_000_000_000L, sent = 0;
                while (System.nanoTime() < end) { out.write(block); sent += block.length; }
                System.out.println("sent " + sent * 8 / 6000 + " kbit/s");
            } else {
                out.write(command);
            }
        }
    }
}
