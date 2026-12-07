import it.drivesync.drivesync.AppendPrefix;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.concurrent.atomic.AtomicInteger;

public final class AppendPrefixHarness {
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
    private static InputStream slow(byte[] data) {
        return new ByteArrayInputStream(data) {
            @Override public synchronized int read(byte[] b, int off, int len) {
                return super.read(b, off, Math.min(len, 7));
            }
        };
    }
    private static void rejected(byte[] source, byte[] target, long offset, long size) throws Exception {
        try {
            AppendPrefix.prepare(slow(source), slow(target), offset, size);
            throw new AssertionError("Unexpectedly accepted a conflicting prefix");
        } catch (IOException expected) { /* no write occurs during preparation */ }
    }
    public static void main(String[] args) throws Exception {
        byte[] source = new byte[400000];
        for (int i = 0; i < source.length; i++) source[i] = (byte) i;
        int offset = 65539;
        byte[] target = Arrays.copyOf(source, offset);
        AppendPrefix.Result result = AppendPrefix.prepare(slow(source), slow(target), offset, source.length);
        check(result.chunk.length == AppendPrefix.CHUNK_SIZE, "Incorrect chunk bound");
        check(Arrays.equals(result.chunk, Arrays.copyOfRange(source, offset, offset + result.chunk.length)), "Wrong chunk");
        check(Arrays.equals(result.prefixHash, MessageDigest.getInstance("SHA-256").digest(
                Arrays.copyOf(source, offset + result.chunk.length))), "Wrong prefix hash");
        byte[] changed = target.clone();
        changed[changed.length - 1] ^= 1;
        rejected(source, changed, offset, source.length);
        rejected(source, Arrays.copyOf(target, offset + 1), offset, source.length);
        rejected(source, Arrays.copyOf(target, offset - 1), offset, source.length);
        rejected(Arrays.copyOf(source, offset), target, offset, source.length);
        AtomicInteger checks = new AtomicInteger();
        try {
            AppendPrefix.prepare(slow(source), slow(target), offset, source.length,
                    () -> checks.incrementAndGet() > 5);
            throw new AssertionError("Cancellation was ignored");
        } catch (IOException expected) {
            check(checks.get() > 5, "Cancellation was not checked during reads");
        }
        AppendPrefix.Result empty = AppendPrefix.prepare(slow(new byte[0]), slow(new byte[0]), 0, 0);
        check(empty.chunk.length == 0, "Empty file failed");
        try {
            AppendPrefix.prepare(slow(source), slow(target), -1, source.length);
            throw new AssertionError("Negative offset accepted");
        } catch (IllegalArgumentException expected) { }
        System.out.println("AppendPrefix checks passed");
    }
}
