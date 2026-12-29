package staywired;

import android.content.Context;
import android.media.MediaMetadata;
import android.media.session.MediaController;
import android.media.session.MediaSessionManager;
import android.media.session.PlaybackState;
import android.os.SystemClock;
import java.util.List;

/**
 * Notices when the listener pauses, skips or seeks, so that sound already sent can be dropped at once.
 * A song that ends by itself is left alone, because its last seconds may still be on their way.
 */
final class PlaybackWatcher {
    private static final long JUMP_MS = 2500, NEAR_END_MS = 4000;

    private final MediaSessionManager sessions;
    private boolean wasPlaying;
    private String track = "";
    private long position, duration, seenAt;

    PlaybackWatcher(Context context) { sessions = (MediaSessionManager) context.getSystemService(Context.MEDIA_SESSION_SERVICE); }

    /** Call often. True when what was captured until now should no longer be heard. */
    boolean wasInterrupted() {
        List<MediaController> active = sessions.getActiveSessions(null);
        PlaybackState state = active.isEmpty() ? null : active.get(0).getPlaybackState();
        if (state == null) return false;
        long now = SystemClock.elapsedRealtime();
        boolean isPlaying = state.getState() == PlaybackState.STATE_PLAYING;
        boolean isPaused = state.getState() == PlaybackState.STATE_PAUSED || state.getState() == PlaybackState.STATE_STOPPED;
        MediaMetadata song = active.get(0).getMetadata();
        String newTrack = active.get(0).getPackageName() + (song == null ? "" : song.getString(MediaMetadata.METADATA_KEY_TITLE) + song.getString(MediaMetadata.METADATA_KEY_ARTIST));
        long newPosition = state.getPosition() + (isPlaying ? (long) ((now - state.getLastPositionUpdateTime()) * state.getPlaybackSpeed()) : 0);
        long expected = position + (wasPlaying ? now - seenAt : 0);
        boolean hadTimeLeft = duration <= 0 || duration - expected > NEAR_END_MS;

        boolean interrupted = false;
        if (wasPlaying && isPaused) interrupted = hadTimeLeft;
        else if (wasPlaying && isPlaying && !newTrack.equals(track)) interrupted = hadTimeLeft;
        else if (wasPlaying && isPlaying) interrupted = Math.abs(newPosition - expected) > JUMP_MS;

        // While a song is loading, what was playing before still counts.
        if (isPlaying || isPaused) {
            wasPlaying = isPlaying;
            track = newTrack;
            position = newPosition;
            duration = song == null ? 0 : song.getLong(MediaMetadata.METADATA_KEY_DURATION);
            seenAt = now;
        }
        return interrupted;
    }
}
