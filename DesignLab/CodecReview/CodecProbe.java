import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.os.Build;
import android.view.Surface;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;

public final class CodecProbe {
  public static void main(String[] args) throws Exception {
    String mime = "video/avc";
    Set<String> regular = new HashSet<>();
    for (MediaCodecInfo c : new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos()) regular.add(c.getName());
    JSONArray encoders = new JSONArray(), decoders = new JSONArray();
    for (MediaCodecInfo c : new MediaCodecList(MediaCodecList.ALL_CODECS).getCodecInfos()) {
      if (!c.isEncoder()) {
        JSONArray types = new JSONArray();
        for (String t : c.getSupportedTypes()) if (t.startsWith("video/") || t.startsWith("audio/")) types.put(t);
        decoders.put(new JSONObject().put("name", c.getName()).put("types", types));
        continue;
      }
      if (!Arrays.asList(c.getSupportedTypes()).contains(mime)) continue;
      MediaCodecInfo.CodecCapabilities cap = c.getCapabilitiesForType(mime);
      MediaCodecInfo.VideoCapabilities v = cap.getVideoCapabilities();
      JSONObject entry = new JSONObject().put("name", c.getName()).put("regular", regular.contains(c.getName()))
        .put("softwareOnly", c.isSoftwareOnly()).put("hardwareAccelerated", c.isHardwareAccelerated())
        .put("widths", v.getSupportedWidths().toString()).put("heights", v.getSupportedHeights().toString())
        .put("widthAlignment", v.getWidthAlignment()).put("heightAlignment", v.getHeightAlignment());
      boolean surface = false;
      for (int color : cap.colorFormats) if (color == MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface) surface = true;
      entry.put("surfaceInput", surface);
      JSONArray attempts = new JSONArray();
      for (int[] dim : new int[][]{{1280,720},{1920,1080},{3840,1714},{3840,2160}}) {
        JSONObject a = new JSONObject().put("width", dim[0]).put("height", dim[1])
          .put("sizeSupported", v.isSizeSupported(dim[0], dim[1]))
          .put("sizeAnd24fpsSupported", v.areSizeAndRateSupported(dim[0], dim[1], 24));
        MediaCodec codec = null;
        Surface input = null;
        boolean started = false;
        try {
          codec = MediaCodec.createByCodecName(c.getName());
          MediaFormat f = MediaFormat.createVideoFormat(mime, dim[0], dim[1]);
          f.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
          f.setInteger(MediaFormat.KEY_BIT_RATE, 8000000);
          f.setInteger(MediaFormat.KEY_FRAME_RATE, 24);
          f.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1);
          codec.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
          a.put("configure", "success");
          input = codec.createInputSurface();
          codec.start(); started = true;
          a.put("start", "success");
        } catch (Exception e) {
          a.put("errorClass", e.getClass().getName()).put("error", String.valueOf(e.getMessage()));
        } finally {
          if (codec != null) {
            if (started) try { codec.stop(); } catch (Exception ignored) {}
            try { codec.release(); } catch (Exception ignored) {}
          }
          if (input != null) input.release();
        }
        attempts.put(a);
      }
      encoders.put(entry.put("attempts", attempts));
    }
    System.out.println(new JSONObject().put("api", Build.VERSION.SDK_INT).put("model", Build.MODEL)
      .put("fingerprint", Build.FINGERPRINT).put("encoders", encoders).put("decoders", decoders));
  }
}
