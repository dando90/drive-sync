package it.drivesync.drivesync;

import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.util.UUID;

/**
 * One app-private advisory lock shared by cooperating app processes. The lock
 * file must never be replaced or deleted while the app is running. Unknown I/O
 * states fail closed; an abandoned in-process owner is not expired by time.
 */
public final class ProcessFileLock {
    private ProcessFileLock() {}
    private static Held held;
    private static RandomAccessFile quarantined;

    private static final class Held {
        final RandomAccessFile file;
        final FileLock lock;
        final String token;
        boolean active;
        Held(RandomAccessFile file, FileLock lock, String token) {
            this.file = file;
            this.lock = lock;
            this.token = token;
        }
    }

    @FunctionalInterface
    public interface LeaseWork<T> {
        T run() throws Exception;
    }

    /** Pins an owned lease for one native operation without blocking the UI.
     * A concurrent release fails closed and must be retried after work ends. */
    public static <T> T runWithLease(String token, LeaseWork<T> work) throws Exception {
        synchronized (ProcessFileLock.class) {
            if (held == null || token == null || !held.token.equals(token) ||
                    !held.lock.isValid() || held.active) {
                throw new IllegalStateException("Run lease unavailable");
            }
            held.active = true;
        }
        try {
            return work.run();
        } finally {
            synchronized (ProcessFileLock.class) {
                held.active = false;
            }
        }
    }

    public static synchronized String tryAcquire(File lockFile) throws IOException {
        // Do not open a second descriptor when held: on some systems closing a
        // second channel in the same process releases the first channel's lock.
        if (held != null || quarantined != null) return null;
        String token = UUID.randomUUID().toString();
        RandomAccessFile file = new RandomAccessFile(lockFile, "rw");
        try {
            FileChannel channel = file.getChannel();
            FileLock lock = channel.tryLock();
            if (lock == null) {
                file.close();
                return null;
            }
            held = new Held(file, lock, token);
            return token;
        } catch (OverlappingFileLockException e) {
            // An unexpected in-process owner might hold a kernel lock on this
            // inode. Closing this descriptor could release it; retain it and
            // fail closed until process exit instead of guessing ownership.
            quarantined = file;
            return null;
        } catch (IOException | RuntimeException e) {
            quarantined = file;
            throw e;
        }
    }

    public static synchronized boolean release(String token) throws IOException {
        if (held == null || token == null || !held.token.equals(token) || held.active) return false;
        // If a release or close fails, retain the in-process owner and block new
        // runs. Retrying is safe even if release already invalidated the lock.
        if (held.lock.isValid()) held.lock.release();
        held.file.close();
        held = null;
        return true;
    }
}
