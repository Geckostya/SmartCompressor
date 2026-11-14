import java.io.File;

/** Reads the actual compiled application parser; no copying or decoding media. */
public class TrackCountProbe {
  public static void main(String[] args) throws Exception {
    File file = new File(args[0]);
    if (!file.isFile()) throw new IllegalArgumentException("Missing fixture");
    Class<?> parser = Class.forName("com.example.smart_compressor.media.Mp4Tracks");
    Object instance = parser.getField("INSTANCE").get(null);
    long start = System.nanoTime();
    int tracks = (Integer) parser.getMethod("count", File.class).invoke(instance, file);
    if (tracks != 2 || file.length() <= 4L * 1024 * 1024 * 1024) throw new AssertionError();
    System.out.println("{\"bytes\":" + file.length() + ",\"tracks\":" + tracks +
      ",\"elapsedMs\":" + ((System.nanoTime()-start)/1_000_000.0) + "}");
  }
}
