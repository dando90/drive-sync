package it.drivesync.drivesync;

import java.io.EOFException;
import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;

/** Read-only preparation for an append. No output stream is opened here. */
public final class AppendPrefix {
    private AppendPrefix() {}
    public static final int CHUNK_SIZE = 256 * 1024;

    public static final class Result {
        public final byte[] chunk;
        public final byte[] prefixHash;
        private Result(byte[] chunk, byte[] prefixHash) {
            this.chunk = chunk;
            this.prefixHash = prefixHash;
        }
    }

    public static Result prepare(InputStream source, InputStream target, long offset, long sourceSize)
            throws IOException, NoSuchAlgorithmException {
        if (offset < 0 || sourceSize < offset) throw new IllegalArgumentException("Invalid offset");
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        byte[] left = new byte[64 * 1024];
        byte[] right = new byte[left.length];
        long remaining = offset;
        while (remaining > 0) {
            int count = (int) Math.min(left.length, remaining);
            readExactly(source, left, count);
            readExactly(target, right, count);
            for (int i = 0; i < count; i++) {
                if (left[i] != right[i]) throw new IOException("Prefix mismatch");
            }
            digest.update(left, 0, count);
            remaining -= count;
        }
        if (target.read() != -1) throw new IOException("Target has extra bytes");
        byte[] chunk = new byte[(int) Math.min(CHUNK_SIZE, sourceSize - offset)];
        readExactly(source, chunk, chunk.length);
        digest.update(chunk);
        return new Result(chunk, digest.digest());
    }

    private static void readExactly(InputStream input, byte[] bytes, int length) throws IOException {
        int offset = 0;
        while (offset < length) {
            int n = input.read(bytes, offset, length - offset);
            if (n <= 0) throw new EOFException("Incomplete read");
            offset += n;
        }
    }
}
