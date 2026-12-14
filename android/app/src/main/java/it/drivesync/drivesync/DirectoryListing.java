package it.drivesync.drivesync;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

/** Platform-independent validation of one SAF directory listing. */
public final class DirectoryListing {
    private static final class Identity {
        final String id;
        final String mime;
        final int contentFlags;
        final Long size;
        final Long modified;
        Identity(String id, String mime, int contentFlags, Long size, Long modified) {
            this.id = id; this.mime = mime; this.contentFlags = contentFlags;
            this.size = size; this.modified = modified;
        }
        @Override public boolean equals(Object other) {
            if (!(other instanceof Identity)) return false;
            Identity value = (Identity) other;
            return id.equals(value.id) && mime.equals(value.mime) && contentFlags == value.contentFlags &&
                    Objects.equals(size, value.size) && Objects.equals(modified, value.modified);
        }
        @Override public int hashCode() { return Objects.hash(id, mime, contentFlags, size, modified); }
    }
    private final Map<String, Identity> entries = new HashMap<>();
    private final Set<String> ids = new HashSet<>();

    public void add(String id, String name, String mime, int contentFlags) {
        add(id, name, mime, contentFlags, null, null);
    }

    /** File metadata is tracked only for files actually read by the scan. */
    public void add(String id, String name, String mime, int contentFlags, Long size, Long modified) {
        if (id == null || id.isEmpty() || mime == null || mime.isEmpty() ||
                name == null || name.isEmpty() || name.equals(".") || name.equals("..") ||
                name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 ||
                ((size == null) != (modified == null)) ||
                (size != null && (size < 0 || modified <= 0))) {
            throw new IllegalArgumentException("Metadati locali non validi");
        }
        if (entries.containsKey(name) || !ids.add(id)) {
            throw new IllegalStateException("Documento locale ambiguo");
        }
        entries.put(name, new Identity(id, mime, contentFlags, size, modified));
    }

    public boolean sameContents(DirectoryListing other) {
        return other != null && entries.equals(other.entries);
    }
}
