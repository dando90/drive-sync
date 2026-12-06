import it.drivesync.drivesync.ProcessFileLock;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStreamReader;
import java.nio.file.Files;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

/** Host JVM subprocess test; it does not substitute for Android testing. */
public final class ProcessFileLockHarness {
    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    private static Process child(String action, File lock) throws Exception {
        return new ProcessBuilder(System.getProperty("java.home") + "/bin/java",
                "-cp", System.getProperty("java.class.path"),
                ProcessFileLockHarness.class.getName(), action, lock.getPath())
                .redirectErrorStream(true).start();
    }

    private static void expectChildBlocked(File lock) throws Exception {
        Process process = child("try", lock);
        try {
            check(process.waitFor(10, TimeUnit.SECONDS), "child timed out");
            check(process.exitValue() == 0, "child acquired an occupied lock");
        } finally {
            process.destroyForcibly();
        }
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 0) {
            String token = ProcessFileLock.tryAcquire(new File(args[1]));
            if (args[0].equals("try")) System.exit(token == null ? 0 : 1);
            check(token != null, "holder could not acquire lock");
            System.out.println("READY");
            System.out.flush();
            System.in.read();
            return;
        }
        File directory = Files.createTempDirectory("drivesync-lock-test-").toFile();
        File lock = new File(directory, "run.lock");
        ExecutorService executor = Executors.newSingleThreadExecutor();
        Process holder = child("hold", lock);
        try {
            BufferedReader reader = new BufferedReader(new InputStreamReader(holder.getInputStream()));
            Future<String> ready = executor.submit(reader::readLine);
            check("READY".equals(ready.get(10, TimeUnit.SECONDS)), "holder failed");
            check(ProcessFileLock.tryAcquire(lock) == null, "other process was not excluded");
            holder.destroyForcibly();
            check(holder.waitFor(10, TimeUnit.SECONDS), "holder did not terminate");
            String token = ProcessFileLock.tryAcquire(lock);
            check(token != null, "lock was not released after process death");
            check(ProcessFileLock.tryAcquire(lock) == null, "second local owner acquired lock");
            check(!ProcessFileLock.release("wrong-token"), "wrong token released lock");
            expectChildBlocked(lock);
            check(ProcessFileLock.release(token), "owner failed to release lock");
            String next = ProcessFileLock.tryAcquire(lock);
            check(next != null, "lock not reusable after release");
            check(ProcessFileLock.release(next), "second release failed");
            System.out.println("ProcessFileLock subprocess checks passed");
        } finally {
            holder.destroyForcibly();
            executor.shutdownNow();
            Files.deleteIfExists(lock.toPath());
            Files.deleteIfExists(directory.toPath());
        }
    }
}
