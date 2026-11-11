import java.util.Map;
import com.example.smart_compressor.media.codec.CompressionConfig;
import com.example.smart_compressor.media.codec.SizeMath;

/** Run against the compiled Android Kotlin classes and existing Kotlin stdlib. */
public final class VerifySizeMath {
  private static void check(int sourceKbps, int percent, int expected) {
    var config = CompressionConfig.Companion.fromMap(Map.of("qualityPercent", percent));
    int actual = SizeMath.INSTANCE.videoBitrateBps(config, 10000L, sourceKbps, 1080);
    if (actual != expected) {
      throw new AssertionError(sourceKbps + " kbps at " + percent + "%: " + actual + " != " + expected);
    }
  }
  public static void main(String[] args) {
    check(100000, 65, 65000000);
    check(100000, 38, 38000000);
    check(200000, 65, 130000000);
    check(200000, 38, 76000000);
    check(1000, 65, 650000);
    check(100, 38, 100000);
    System.out.println("6 native SizeMath regression cases passed");
  }
}
