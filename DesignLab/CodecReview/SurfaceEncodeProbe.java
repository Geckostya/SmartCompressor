import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaFormat;
import android.media.MediaMuxer;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.opengl.EGLExt;
import android.opengl.GLES20;
import android.os.SystemClock;
import android.view.Surface;
import java.nio.ByteBuffer;
import org.json.JSONArray;
import org.json.JSONObject;

public final class SurfaceEncodeProbe {
  static JSONObject encode(int width, int height) throws Exception {
    JSONObject out = new JSONObject().put("codec", "OMX.google.h264.encoder").put("width", width).put("height", height);
    MediaCodec codec = null; Surface input = null; MediaMuxer muxer = null;
    EGLDisplay display = EGL14.EGL_NO_DISPLAY; EGLContext context = EGL14.EGL_NO_CONTEXT; EGLSurface surface = EGL14.EGL_NO_SURFACE;
    boolean codecStarted = false, muxerStarted = false, eos = false;
    int track = -1, queued = 0, encoded = 0;
    String path = "/data/local/tmp/sc-actual-" + width + "x" + height + ".mp4";
    try {
      codec = MediaCodec.createByCodecName("OMX.google.h264.encoder");
      MediaFormat format = MediaFormat.createVideoFormat("video/avc", width, height);
      format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
      format.setInteger(MediaFormat.KEY_BIT_RATE, 8000000);
      format.setInteger(MediaFormat.KEY_FRAME_RATE, 24);
      format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1);
      codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
      input = codec.createInputSurface(); codec.start(); codecStarted = true;
      display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
      if (!EGL14.eglInitialize(display, new int[2], 0, new int[2], 0)) throw new Exception("EGL initialize failed");
      EGLConfig[] configs = new EGLConfig[1];
      int[] count = new int[1];
      int[] attrs = {EGL14.EGL_RED_SIZE,8,EGL14.EGL_GREEN_SIZE,8,EGL14.EGL_BLUE_SIZE,8,EGL14.EGL_ALPHA_SIZE,8,EGL14.EGL_RENDERABLE_TYPE,EGL14.EGL_OPENGL_ES2_BIT,0x3142,1,EGL14.EGL_NONE};
      if (!EGL14.eglChooseConfig(display, attrs, 0, configs, 0, 1, count, 0) || count[0] == 0) throw new Exception("EGL config failed");
      context = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, new int[]{EGL14.EGL_CONTEXT_CLIENT_VERSION,2,EGL14.EGL_NONE}, 0);
      surface = EGL14.eglCreateWindowSurface(display, configs[0], input, new int[]{EGL14.EGL_NONE}, 0);
      if (!EGL14.eglMakeCurrent(display, surface, surface, context)) throw new Exception("EGL make current failed");
      muxer = new MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);
      MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
      long deadline = SystemClock.elapsedRealtime() + 45000;
      boolean signalled = false;
      while (!eos && SystemClock.elapsedRealtime() < deadline) {
        if (queued < 5) {
          GLES20.glViewport(0,0,width,height);
          GLES20.glClearColor(0.2f + queued * 0.1f,0.4f,0.6f,1f);
          GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
          EGLExt.eglPresentationTimeANDROID(display, surface, queued * 1000000000L / 24);
          if (!EGL14.eglSwapBuffers(display, surface)) throw new Exception("EGL swap failed: " + EGL14.eglGetError());
          queued++;
        } else if (!signalled) { codec.signalEndOfInputStream(); signalled = true; }
        int index;
        while ((index = codec.dequeueOutputBuffer(info, queued == 5 ? 10000 : 0)) != MediaCodec.INFO_TRY_AGAIN_LATER) {
          if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
            MediaFormat actual = codec.getOutputFormat();
            out.put("format", actual.toString());
            track = muxer.addTrack(actual); muxer.start(); muxerStarted = true;
          } else if (index >= 0) {
            ByteBuffer buffer = codec.getOutputBuffer(index);
            if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
              if (!muxerStarted || buffer == null) throw new Exception("No output format/buffer");
              buffer.position(info.offset); buffer.limit(info.offset + info.size);
              muxer.writeSampleData(track, buffer, info); encoded++;
            }
            eos = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
            codec.releaseOutputBuffer(index, false);
            if (eos) break;
          }
        }
      }
      out.put("eos", eos).put("success", eos && encoded == 5).put("path", path);
    } catch (Exception e) {
      out.put("success", false).put("errorClass", e.getClass().getName()).put("error", String.valueOf(e.getMessage()));
    } finally {
      out.put("queuedFrames", queued).put("encodedBuffers", encoded);
      if (codec != null) { if (codecStarted) try { codec.stop(); } catch (Exception e) {} try { codec.release(); } catch (Exception e) {} }
      if (muxer != null) { if (muxerStarted) try { muxer.stop(); } catch (Exception e) {} try { muxer.release(); } catch (Exception e) {} }
      if (display != EGL14.EGL_NO_DISPLAY) {
        EGL14.eglMakeCurrent(display,EGL14.EGL_NO_SURFACE,EGL14.EGL_NO_SURFACE,EGL14.EGL_NO_CONTEXT);
        if (surface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display,surface);
        if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display,context);
        EGL14.eglTerminate(display);
      }
      if (input != null) input.release();
    }
    return out;
  }
  public static void main(String[] args) throws Exception {
    Thread watchdog = new Thread(() -> { try { Thread.sleep(90000); System.err.println("SC_PROBE_TIMEOUT"); System.exit(3); } catch (Exception e) {} });
    watchdog.setDaemon(true); watchdog.start();
    JSONArray results = new JSONArray();
    results.put(encode(1280,720));
    results.put(encode(3840,1714));
    results.put(encode(3840,2160));
    System.out.println(new JSONObject().put("results",results));
  }
}
