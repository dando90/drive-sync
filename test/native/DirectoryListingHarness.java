import it.drivesync.drivesync.DirectoryListing;

public final class DirectoryListingHarness {
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
    private static DirectoryListing listing(String... entries) {
        DirectoryListing result = new DirectoryListing();
        for (int i = 0; i < entries.length; i += 3) {
            result.add(entries[i], entries[i + 1], entries[i + 2], 0);
        }
        return result;
    }
    private static void rejects(String... entries) {
        try {
            listing(entries);
            throw new AssertionError("Invalid listing was accepted");
        } catch (IllegalArgumentException | IllegalStateException expected) { }
    }
    public static void main(String[] args) {
        DirectoryListing original = listing("1", "a", "file", "2", "b", "folder");
        check(original.sameContents(listing("2", "b", "folder", "1", "a", "file")), "Order changed result");
        check(!original.sameContents(listing("1", "a", "file")), "Removal ignored");
        check(!original.sameContents(listing("1", "a", "file", "2", "b", "folder", "3", "c", "file")), "Addition ignored");
        check(!original.sameContents(listing("1", "a", "file", "2", "renamed", "folder")), "Rename ignored");
        check(!original.sameContents(listing("1", "a", "file", "3", "b", "folder")), "Replacement ignored");
        check(!original.sameContents(listing("1", "a", "file", "2", "b", "file")), "Type change ignored");
        DirectoryListing changedFlags = new DirectoryListing();
        changedFlags.add("1", "a", "file", 1);
        changedFlags.add("2", "b", "folder", 0);
        check(!original.sameContents(changedFlags), "Partial or virtual flag change ignored");
        rejects("1", "a", "file", "2", "a", "folder");
        rejects("1", "a", "file", "1", "b", "file");
        rejects("1", "../bad", "file");
        rejects("", "a", "file");
        System.out.println("Directory listing checks passed");
    }
}
