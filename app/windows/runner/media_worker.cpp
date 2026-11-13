#include <windows.h>
#include <psapi.h>
#include <bcrypt.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <ncrypt.h>
#include <wincrypt.h>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.MediaProperties.h>
#include <winrt/Windows.Media.Transcoding.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.FileProperties.h>

#include <algorithm>
#include <array>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <utility>
#include <vector>
#include <limits>
#include <chrono>
#include <mutex>

namespace {
namespace fs = std::filesystem;
using namespace winrt;
using namespace Windows::Foundation;
using namespace Windows::Graphics::Imaging;
using namespace Windows::Media::MediaProperties;
using namespace Windows::Media::Transcoding;
using namespace Windows::Storage;

constexpr uint64_t kMaxBytes = static_cast<uint64_t>(INT64_MAX);
constexpr uint64_t kReserve = 32ULL * 1024 * 1024;
constexpr int64_t kTicksPerMillisecond = 10000;  // Media Foundation uses 100 ns ticks.
constexpr int64_t kAudioTolerance = 150 * kTicksPerMillisecond;

struct MediaFailure : std::runtime_error {
  using std::runtime_error::runtime_error;
};

struct ProcessMemoryReport {
  ~ProcessMemoryReport() {
    PROCESS_MEMORY_COUNTERS_EX memory{};
    memory.cb = sizeof(memory);
    if (K32GetProcessMemoryInfo(GetCurrentProcess(),
        reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&memory), sizeof(memory))) {
      // Read-only OS high-water counters, not sampled approximations. No media
      // names/paths or diagnostic data leave this local worker stderr channel.
      std::cerr << "SC_MEMORY {\"peakWorkingSetBytes\":" << memory.PeakWorkingSetSize
          << ",\"peakCommitBytes\":" << memory.PeakPagefileUsage << "}\n" << std::flush;
    }
  }
};

void progress(std::string_view phase, uint64_t completed) {
  static std::mutex mutex;
  static std::string previous_phase;
  static uint64_t previous_completed = 0;
  static auto last = std::chrono::steady_clock::time_point{};
  const std::lock_guard lock(mutex);
  const auto now = std::chrono::steady_clock::now();
  if (phase == previous_phase && completed == previous_completed) return;
  if (phase == previous_phase && now - last < std::chrono::seconds(1)) return;
  previous_phase = phase;
  previous_completed = completed;
  last = now;
  std::cerr << "SC_PROGRESS " << phase << ' ' << completed << '\n' << std::flush;
}

void require_photo_memory(uint32_t width, uint32_t height) {
  const uint64_t pixels = uint64_t{width} * height;
  MEMORYSTATUSEX memory{sizeof(memory)};
  if (!GlobalMemoryStatusEx(&memory) || pixels > UINT64_MAX / 16) {
    throw MediaFailure("resource_limit");
  }
  // WIC can retain the decoded raster, color-managed pixels and encoder copy.
  const uint64_t available = std::min(memory.ullAvailPhys, memory.ullAvailPageFile);
  if (pixels * 16 > available - available / 4) throw MediaFailure("resource_limit");
}

void apply_media_process_limits() {
  const winrt::handle job{CreateJobObjectW(nullptr, nullptr)};
  if (!job) throw MediaFailure("worker_limits_unavailable");

  JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
  limits.BasicLimitInformation.LimitFlags =
      JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
  limits.BasicLimitInformation.ActiveProcessLimit = 1;
  MEMORYSTATUSEX memory{sizeof(memory)};
  if (!GlobalMemoryStatusEx(&memory)) throw MediaFailure("resource_limit");
  const uint64_t available = std::min(memory.ullAvailPhys, memory.ullAvailPageFile);
  // A live budget leaves headroom for Windows and other applications. It is
  // deliberately independent of file size or a fixed 1 GiB process ceiling.
  limits.ProcessMemoryLimit = static_cast<SIZE_T>(available - available / 4);
  // The job remains active until the associated process exits.
  if (!SetInformationJobObject(job.get(), JobObjectExtendedLimitInformation, &limits, sizeof(limits)) ||
      !AssignProcessToJobObject(job.get(), GetCurrentProcess())) {
    throw MediaFailure("worker_limits_unavailable");
  }
}

struct MediaFoundation {
  MediaFoundation() { check_hresult(MFStartup(MF_VERSION)); }
  ~MediaFoundation() { MFShutdown(); }
};

bool has_transform(const GUID& category, const MFT_REGISTER_TYPE_INFO& type, bool encoder) {
  IMFActivate** transforms = nullptr;
  UINT32 count = 0;
  constexpr UINT32 flags = MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_ASYNCMFT |
      MFT_ENUM_FLAG_HARDWARE | MFT_ENUM_FLAG_TRANSCODE_ONLY | MFT_ENUM_FLAG_SORTANDFILTER;
  const auto status = MFTEnumEx(category, flags, encoder ? nullptr : &type,
                               encoder ? &type : nullptr, &transforms, &count);
  for (UINT32 i = 0; i < count; ++i) transforms[i]->Release();
  CoTaskMemFree(transforms);
  return SUCCEEDED(status) && count != 0;
}

void emit_capabilities() {
  bool jpeg = false, h264 = false, aac = false;
  try {
    const MediaFoundation foundation;
    const MFT_REGISTER_TYPE_INFO video{MFMediaType_Video, MFVideoFormat_H264};
    const MFT_REGISTER_TYPE_INFO audio{MFMediaType_Audio, MFAudioFormat_AAC};
    h264 = has_transform(MFT_CATEGORY_VIDEO_DECODER, video, false) &&
        has_transform(MFT_CATEGORY_VIDEO_ENCODER, video, true);
    aac = has_transform(MFT_CATEGORY_AUDIO_DECODER, audio, false) &&
        has_transform(MFT_CATEGORY_AUDIO_ENCODER, audio, true);
    bool decoder = false, encoder = false;
    for (const auto& info : BitmapDecoder::GetDecoderInformationEnumerator()) {
      decoder |= info.CodecId() == BitmapDecoder::JpegDecoderId();
    }
    for (const auto& info : BitmapEncoder::GetEncoderInformationEnumerator()) {
      encoder |= info.CodecId() == BitmapEncoder::JpegEncoderId();
    }
    jpeg = decoder && encoder;
  } catch (const hresult_error&) {
    // Features that could not be queried stay unavailable.
  }
  std::cout << std::boolalpha << "{\"jpeg\":" << jpeg << ",\"h264\":" << h264
            << ",\"aac\":" << aac << "}\n";
}

struct AudioTiming {
  using Span = std::pair<int64_t, int64_t>;
  Span span{};
  std::vector<Span> gaps;

  bool preserved_by(const AudioTiming& copy) const {
    const auto close = [](const Span& original, const Span& result) {
      return std::llabs(original.first - result.first) <= kAudioTolerance &&
             std::llabs(original.second - result.second) <= kAudioTolerance;
    };
    return close(span, copy.span) &&
           std::equal(gaps.begin(), gaps.end(), copy.gaps.begin(), copy.gaps.end(), close);
  }
};

struct Media {
  bool video = false;
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t rotation = 0;
  uint32_t bitrate = 0;
  uint32_t rate_n = 30;
  uint32_t rate_d = 1;
  uint32_t pixel_width = 1;
  uint32_t pixel_height = 1;
  uint32_t primaries = 0;
  uint32_t transfer = 0;
  uint32_t matrix = 0;
  uint32_t nominal_range = 0;
  int64_t duration = 0;
  uint32_t channels = 0;
  uint32_t audio_rate = 48000;
  AudioTiming audio_timing;

  uint32_t display_width() const { return rotation % 180 ? height : width; }
  uint32_t display_height() const { return rotation % 180 ? width : height; }
  uint32_t display_pixel_width() const { return rotation % 180 ? pixel_height : pixel_width; }
  uint32_t display_pixel_height() const { return rotation % 180 ? pixel_width : pixel_height; }
};

uint64_t checked_size(const fs::path& path) {
  const uint64_t bytes = fs::file_size(path);
  if (bytes == 0 || bytes > kMaxBytes) throw MediaFailure("file_limit");
  return bytes;
}

uint32_t attr(IMFMediaType* type, const GUID& key, uint32_t fallback = 0) {
  UINT32 value;
  return SUCCEEDED(type->GetUINT32(key, &value)) ? value : fallback;
}

StorageFile storage_file(const fs::path& path) {
  return StorageFile::GetFileFromPathAsync(fs::absolute(path).wstring()).get();
}

struct Mp4Box {
  std::array<char, 4> type{};
  uint64_t payload = 0;
  uint64_t end = 0;

  bool is(std::string_view name) const {
    return std::string_view(type.data(), type.size()) == name;
  }
};

uint64_t read_be(std::istream& source, unsigned count) {
  uint64_t value = 0;
  for (unsigned i = 0; i < count; ++i) {
    const int byte = source.get();
    if (byte == std::char_traits<char>::eof()) throw MediaFailure("invalid_media");
    value = (value << 8) | static_cast<unsigned>(byte);
  }
  return value;
}

Mp4Box read_mp4_box(std::istream& source, uint64_t start, uint64_t limit) {
  if (limit - start < 8 || !source.seekg(static_cast<std::streamoff>(start))) {
    throw MediaFailure("invalid_media");
  }
  Mp4Box box;
  auto size = read_be(source, 4);
  if (!source.read(box.type.data(), box.type.size())) throw MediaFailure("invalid_media");
  uint64_t header = 8;
  if (size == 1) {
    header += 8;
    if (limit - start < header) throw MediaFailure("invalid_media");
    size = read_be(source, 8);
  } else if (size == 0) {
    size = limit - start;
  }
  if (box.is("uuid")) header += 16;
  if (size < header || size > limit - start) throw MediaFailure("invalid_media");
  box.payload = start + header;
  box.end = start + size;
  return box;
}

DWORD mp4_track_count(std::istream& source, uint64_t bytes) {
  DWORD tracks = 0;
  bool found_movie = false;
  for (uint64_t position = 0; position < bytes;) {
    const auto box = read_mp4_box(source, position, bytes);
    position = box.end;
    if (!box.is("moov")) continue;
    if (found_movie) throw MediaFailure("invalid_media");
    found_movie = true;
    for (auto child = box.payload; child < box.end;) {
      const auto entry = read_mp4_box(source, child, box.end);
      child = entry.end;
      if (entry.is("trak") && ++tracks > 2) throw MediaFailure("unsupported_tracks");
    }
  }
  if (tracks == 0) throw MediaFailure("invalid_media");
  return tracks;
}

AudioTiming read_audio_timing(IMFSourceReader* reader, DWORD index, IMFMediaType* type) {
  check_hresult(reader->SetStreamSelection(static_cast<DWORD>(MF_SOURCE_READER_ALL_STREAMS), FALSE));
  check_hresult(reader->SetStreamSelection(index, TRUE));
  check_hresult(reader->SetCurrentMediaType(index, nullptr, type));
  AudioTiming timing;
  bool seen_sample = false;
  uint64_t samples = 0;
  for (;;) {
    DWORD flags = 0;
    LONGLONG pts = 0;
    com_ptr<IMFSample> sample;
    check_hresult(reader->ReadSample(index, 0, nullptr, &flags, &pts, sample.put()));
    if (flags & (MF_SOURCE_READERF_ERROR | MF_SOURCE_READERF_NATIVEMEDIATYPECHANGED |
                 MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED)) {
      throw MediaFailure("invalid_media");
    }
    if (sample) {
      if ((++samples & 2047) == 0) progress("audio_scan", samples);
      if (pts < -kAudioTolerance ||
          (seen_sample && pts < timing.span.second)) {
        throw MediaFailure("invalid_media");
      }
      if (!seen_sample) {
        timing.span.first = pts;
        seen_sample = true;
      } else if (pts - timing.span.second > kAudioTolerance) {
        timing.gaps.emplace_back(timing.span.second, pts);
      }
      timing.span.second = pts;
    }
    if (flags & MF_SOURCE_READERF_ENDOFSTREAM) break;
  }
  if (!seen_sample) throw MediaFailure("invalid_media");
  return timing;
}

Media inspect_video(const fs::path& path, DWORD container_tracks, bool check_audio_timing) {
  com_ptr<IMFSourceReader> reader;
  check_hresult(MFCreateSourceReaderFromURL(path.c_str(), nullptr, reader.put()));
  Media result;
  result.video = true;
  bool found_video = false;
  DWORD audio_index = 0;
  com_ptr<IMFMediaType> audio_type;
  for (DWORD index = 0; index <= container_tracks; ++index) {
    com_ptr<IMFMediaType> type;
    const HRESULT hr = reader->GetNativeMediaType(index, 0, type.put());
    if (hr == MF_E_INVALIDSTREAMNUMBER) {
      if (index != container_tracks) throw MediaFailure("unsupported_tracks");
      break;
    }
    check_hresult(hr);
    if (index == container_tracks) throw MediaFailure("unsupported_tracks");
    GUID major, subtype;
    check_hresult(type->GetGUID(MF_MT_MAJOR_TYPE, &major));
    check_hresult(type->GetGUID(MF_MT_SUBTYPE, &subtype));
    if (major == MFMediaType_Video && subtype == MFVideoFormat_H264 && !found_video) {
      found_video = true;
      check_hresult(MFGetAttributeSize(type.get(), MF_MT_FRAME_SIZE, &result.width, &result.height));
      result.rotation = attr(type.get(), MF_MT_VIDEO_ROTATION);
      result.bitrate = attr(type.get(), MF_MT_AVG_BITRATE);
      MFGetAttributeRatio(type.get(), MF_MT_FRAME_RATE, &result.rate_n, &result.rate_d);
      uint32_t pixel_width = 0, pixel_height = 0;
      if (SUCCEEDED(MFGetAttributeRatio(type.get(), MF_MT_PIXEL_ASPECT_RATIO,
                                        &pixel_width, &pixel_height)) &&
          pixel_width && pixel_height) {
        result.pixel_width = pixel_width;
        result.pixel_height = pixel_height;
      }
      result.primaries = attr(type.get(), MF_MT_VIDEO_PRIMARIES);
      result.transfer = attr(type.get(), MF_MT_TRANSFER_FUNCTION);
      result.matrix = attr(type.get(), MF_MT_YUV_MATRIX);
      result.nominal_range = attr(type.get(), MF_MT_VIDEO_NOMINAL_RANGE);
      if (result.transfer == MFVideoTransFunc_2084 || result.transfer == MFVideoTransFunc_HLG ||
          result.primaries == MFVideoPrimaries_BT2020) {
        throw MediaFailure("unsupported_hdr");
      }
    } else if (major == MFMediaType_Audio && subtype == MFAudioFormat_AAC && !result.channels) {
      result.channels = attr(type.get(), MF_MT_AUDIO_NUM_CHANNELS);
      result.audio_rate = attr(type.get(), MF_MT_AUDIO_SAMPLES_PER_SECOND, 48000);
      if (result.channels < 1 || result.channels > 2) throw MediaFailure("unsupported_audio");
      if (check_audio_timing) {
        audio_index = index;
        audio_type = type;
      }
    } else {
      throw MediaFailure("unsupported_tracks");
    }
  }
  if (!found_video || !result.width || !result.height || !result.rate_n || !result.rate_d ||
      result.rotation % 90 != 0 || result.rotation > 270) {
    throw MediaFailure("unsupported_video");
  }
  PROPVARIANT duration{};
  check_hresult(reader->GetPresentationAttribute(static_cast<DWORD>(MF_SOURCE_READER_MEDIASOURCE),
                                                  MF_PD_DURATION, &duration));
  if (duration.vt == VT_UI8) result.duration = static_cast<int64_t>(duration.uhVal.QuadPart / kTicksPerMillisecond);
  PropVariantClear(&duration);
  if (result.duration < 1) throw MediaFailure("invalid_media");
  if (audio_type) result.audio_timing = read_audio_timing(reader.get(), audio_index, audio_type.get());
  return result;
}

void require_single_jpeg(std::istream& source, uint64_t bytes) {
  source.seekg(2);  // The caller has checked the SOI marker.
  bool in_scan = false;
  auto& buffer = *source.rdbuf();
  uint64_t visited = 0;
  while (true) {
    if ((++visited & 0xfffff) == 0) progress("jpeg_scan", static_cast<uint64_t>(source.tellg()));
    const int byte = buffer.sbumpc();
    if (byte == std::char_traits<char>::eof()) throw MediaFailure("unsupported_jpeg");
    if (byte != 0xff) {
      if (!in_scan) throw MediaFailure("invalid_media");
      continue;
    }

    int marker;
    do { marker = static_cast<int>(read_be(source, 1)); } while (marker == 0xff);
    if (in_scan && (marker == 0x00 || (marker >= 0xd0 && marker <= 0xd7))) continue;
    if (marker == 0xd9) {
      if (source.tellg() != static_cast<std::streamoff>(bytes)) throw MediaFailure("unsupported_jpeg");
      return;
    }
    if (marker == 0x01) continue;  // TEM is a standalone marker.
    if (marker == 0x00 || (marker >= 0xd0 && marker <= 0xd8)) throw MediaFailure("invalid_media");

    const auto length = read_be(source, 2);
    if (length < 2 || !source.seekg(static_cast<std::streamoff>(length - 2), std::ios::cur)) {
      throw MediaFailure("invalid_media");
    }
    in_scan = marker == 0xda;
  }
}

Media inspect(const fs::path& path, bool check_audio_timing = false) {
  const auto bytes = checked_size(path);
  std::ifstream source(path, std::ios::binary);
  std::array<unsigned char, 12> header{};
  if (!source.read(reinterpret_cast<char*>(header.data()), header.size())) {
    throw MediaFailure("invalid_media");
  }
  if (header[0] == 0xff && header[1] == 0xd8) {
    require_single_jpeg(source, bytes);
    const auto stream = storage_file(path).OpenAsync(FileAccessMode::Read).get();
    const auto decoder = BitmapDecoder::CreateAsync(BitmapDecoder::JpegDecoderId(), stream).get();
    Media media;
    media.width = decoder.OrientedPixelWidth();
    media.height = decoder.OrientedPixelHeight();
    if (!media.width || !media.height) {
      throw MediaFailure("image_limit");
    }
    return media;
  }
  const auto raw = reinterpret_cast<const char*>(header.data());
  if (std::string_view(raw + 4, 4) == "ftyp" && std::string_view(raw + 8, 4) != "qt  ") {
    // The source reader can omit MP4 tracks that it cannot decode.
    return inspect_video(path, mp4_track_count(source, bytes), check_audio_timing);
  }
  throw MediaFailure("unsupported_media");
}

const char* resource_error(HRESULT code) {
  if (code == STG_E_MEDIUMFULL || code == HRESULT_FROM_WIN32(ERROR_DISK_FULL) ||
      code == HRESULT_FROM_WIN32(ERROR_HANDLE_DISK_FULL)) return "no_space";
  if (code == E_OUTOFMEMORY || code == STG_E_INSUFFICIENTMEMORY ||
      code == HRESULT_FROM_WIN32(ERROR_NOT_ENOUGH_MEMORY) ||
      code == HRESULT_FROM_WIN32(ERROR_COMMITMENT_LIMIT)) return "resource_limit";
  if (code == STG_E_PATHNOTFOUND || code == HRESULT_FROM_WIN32(ERROR_NOT_READY) ||
      code == HRESULT_FROM_WIN32(ERROR_DEVICE_NOT_CONNECTED) ||
      code == HRESULT_FROM_WIN32(ERROR_PATH_NOT_FOUND)) return "storage_error";
  return nullptr;
}

class OutputFile {
 public:
  explicit OutputFile(const fs::path& path) : path_(path) {
    const HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                                    FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) {
      const auto code = resource_error(HRESULT_FROM_WIN32(GetLastError()));
      throw MediaFailure(code ? code : "output_unavailable");
    }
    CloseHandle(file);
  }
  ~OutputFile() {
    if (!keep) DeleteFileW(path_.c_str());
  }
  bool keep = false;

 private:
  fs::path path_;
};

struct CngHandles {
  NCRYPT_PROV_HANDLE provider = 0;
  NCRYPT_KEY_HANDLE key = 0;
  ~CngHandles() {
    if (key) NCryptFreeObject(key);
    if (provider) NCryptFreeObject(provider);
  }
};

struct Certificate {
  PCCERT_CONTEXT context;
  ~Certificate() { if (context) CertFreeCertificateContext(context); }
};

void write_bytes(const fs::path& path, const unsigned char* data, size_t size) {
  std::ofstream output(path, std::ios::binary | std::ios::trunc);
  output.exceptions(std::ios::badbit | std::ios::failbit);
  output.write(reinterpret_cast<const char*>(data), static_cast<std::streamsize>(size));
  output.close();
}

struct DpapiBlob {
  DATA_BLOB data{};
  ~DpapiBlob() {
    if (data.pbData) {
      SecureZeroMemory(data.pbData, data.cbData);
      LocalFree(data.pbData);
    }
  }
};

void unlock_identity(const fs::path& directory) {
  const auto path = directory / L"key.dpapi";
  if (fs::file_size(path) > 16384) throw MediaFailure("invalid_identity");
  std::ifstream input(path, std::ios::binary);
  std::vector<BYTE> bytes((std::istreambuf_iterator<char>(input)), {});
  DATA_BLOB wrapped{static_cast<DWORD>(bytes.size()), bytes.data()};
  DpapiBlob key;
  check_bool(CryptUnprotectData(&wrapped, nullptr, nullptr, nullptr, nullptr,
                                CRYPTPROTECT_UI_FORBIDDEN, &key.data));
  DWORD count = 0;
  constexpr DWORD format = CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF;
  check_bool(CryptBinaryToStringA(key.data.pbData, key.data.cbData, format, nullptr, &count));
  std::string encoded(count, '\0');
  check_bool(CryptBinaryToStringA(key.data.pbData, key.data.cbData, format, encoded.data(), &count));
  std::cout << "{\"key\":\"" << encoded.c_str() << "\"}\n";
  SecureZeroMemory(encoded.data(), encoded.size());
}

void generate_identity(const fs::path& directory) {
  CngHandles cng;
  check_hresult(NCryptOpenStorageProvider(&cng.provider, MS_KEY_STORAGE_PROVIDER, 0));
  check_hresult(NCryptCreatePersistedKey(cng.provider, &cng.key, NCRYPT_RSA_ALGORITHM,
                                         nullptr, 0, 0));
  DWORD bits = 2048;
  DWORD policy = NCRYPT_ALLOW_EXPORT_FLAG | NCRYPT_ALLOW_PLAINTEXT_EXPORT_FLAG;
  check_hresult(NCryptSetProperty(cng.key, NCRYPT_LENGTH_PROPERTY,
                                   reinterpret_cast<PBYTE>(&bits), sizeof(bits), 0));
  check_hresult(NCryptSetProperty(cng.key, NCRYPT_EXPORT_POLICY_PROPERTY,
                                   reinterpret_cast<PBYTE>(&policy), sizeof(policy), 0));
  check_hresult(NCryptFinalizeKey(cng.key, 0));

  DWORD name_size = 0;
  constexpr auto name = L"CN=SmartCompressor Companion";
  check_bool(CertStrToNameW(X509_ASN_ENCODING, name, CERT_X500_NAME_STR, nullptr,
                           nullptr, &name_size, nullptr));
  std::vector<BYTE> name_data(name_size);
  check_bool(CertStrToNameW(X509_ASN_ENCODING, name, CERT_X500_NAME_STR, nullptr,
                           name_data.data(), &name_size, nullptr));
  CERT_NAME_BLOB subject{name_size, name_data.data()};
  char oid[] = szOID_RSA_SHA256RSA;
  CRYPT_ALGORITHM_IDENTIFIER signing{oid, {0, nullptr}};
  Certificate certificate{CertCreateSelfSignCertificate(cng.key, &subject,
      CERT_CREATE_SELFSIGN_NO_KEY_INFO, nullptr, &signing, nullptr, nullptr, nullptr)};
  check_bool(certificate.context != nullptr);
  DWORD key_size = 0;
  check_hresult(NCryptExportKey(cng.key, 0, NCRYPT_PKCS8_PRIVATE_KEY_BLOB,
                                 nullptr, nullptr, 0, &key_size, NCRYPT_SILENT_FLAG));
  std::vector<BYTE> key(key_size);
  check_hresult(NCryptExportKey(cng.key, 0, NCRYPT_PKCS8_PRIVATE_KEY_BLOB,
                                 nullptr, key.data(), key_size, &key_size, NCRYPT_SILENT_FLAG));
  DATA_BLOB secret{key_size, key.data()};
  DpapiBlob wrapped;
  const BOOL protected_key = CryptProtectData(&secret, L"SmartCompressor", nullptr,
      nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &wrapped.data);
  SecureZeroMemory(key.data(), key.size());
  check_bool(protected_key);
  OutputFile cert_file(directory / L"cert.der");
  OutputFile key_file(directory / L"key.dpapi");
  write_bytes(directory / L"cert.der", certificate.context->pbCertEncoded,
              certificate.context->cbCertEncoded);
  write_bytes(directory / L"key.dpapi", wrapped.data.pbData, wrapped.data.cbData);
  cert_file.keep = true;
  key_file.keep = true;
}

void encode_photo(const fs::path& source, const fs::path& target, bool compact) {
  progress("photo_open", 0);
  const auto input = storage_file(source).OpenAsync(FileAccessMode::Read).get();
  const auto decoder = BitmapDecoder::CreateAsync(BitmapDecoder::JpegDecoderId(), input).get();
  require_photo_memory(decoder.OrientedPixelWidth(), decoder.OrientedPixelHeight());
  const auto pixels = decoder.GetPixelDataAsync(
      BitmapPixelFormat::Bgra8, BitmapAlphaMode::Ignore, BitmapTransform(),
      ExifOrientationMode::RespectExifOrientation, ColorManagementMode::ColorManageToSRgb).get();
  progress("photo_decoded", uint64_t{decoder.OrientedPixelWidth()} * decoder.OrientedPixelHeight());
  const auto output = storage_file(target).OpenAsync(FileAccessMode::ReadWrite).get();
  BitmapPropertySet settings;
  settings.Insert(L"ImageQuality", BitmapTypedValue(box_value(compact ? 0.65f : 0.82f),
                                                     PropertyType::Single));
  const auto encoder = BitmapEncoder::CreateAsync(BitmapEncoder::JpegEncoderId(), output, settings).get();
  const auto bytes = pixels.DetachPixelData();
  encoder.SetPixelData(BitmapPixelFormat::Bgra8, BitmapAlphaMode::Ignore,
                       decoder.OrientedPixelWidth(), decoder.OrientedPixelHeight(),
                       96, 96, bytes);
  encoder.FlushAsync().get();
  progress("photo_encoded", output.Size());
  output.Close();
}

void thumbnail(const fs::path& source) {
  checked_size(source);
  using namespace Windows::Storage::FileProperties;
  using namespace Windows::Storage::Streams;
  const auto preview = storage_file(source).GetThumbnailAsync(
      ThumbnailMode::SingleItem, 384, ThumbnailOptions::ResizeThumbnail).get();
  if (!preview || preview.Type() != ThumbnailType::Image) throw MediaFailure("thumbnail_unavailable");
  const auto decoder = BitmapDecoder::CreateAsync(preview).get();
  if (decoder.OrientedPixelWidth() > 384 || decoder.OrientedPixelHeight() > 384) {
    throw MediaFailure("thumbnail_unavailable");
  }
  const auto pixels = decoder.GetPixelDataAsync(BitmapPixelFormat::Bgra8,
      BitmapAlphaMode::Ignore, BitmapTransform(), ExifOrientationMode::RespectExifOrientation,
      ColorManagementMode::ColorManageToSRgb).get().DetachPixelData();
  InMemoryRandomAccessStream output;
  BitmapPropertySet settings;
  settings.Insert(L"ImageQuality", BitmapTypedValue(box_value(0.7f), PropertyType::Single));
  const auto encoder = BitmapEncoder::CreateAsync(BitmapEncoder::JpegEncoderId(), output, settings).get();
  encoder.SetPixelData(BitmapPixelFormat::Bgra8, BitmapAlphaMode::Ignore,
      decoder.OrientedPixelWidth(), decoder.OrientedPixelHeight(), 96, 96, pixels);
  encoder.FlushAsync().get();
  if (output.Size() < 4 || output.Size() > 96 * 1024) throw MediaFailure("thumbnail_unavailable");
  DataReader reader(output.GetInputStreamAt(0));
  reader.LoadAsync(static_cast<uint32_t>(output.Size())).get();
  std::vector<uint8_t> bytes(static_cast<size_t>(output.Size()));
  reader.ReadBytes(bytes);
  DWORD count = 0;
  const DWORD flags = CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF;
  check_bool(CryptBinaryToStringA(bytes.data(), static_cast<DWORD>(bytes.size()), flags, nullptr, &count));
  std::string encoded(count, '\0');
  check_bool(CryptBinaryToStringA(bytes.data(), static_cast<DWORD>(bytes.size()), flags, encoded.data(), &count));
  std::cout << "{\"thumbnail\":\"" << encoded.c_str() << "\"}\n";
}

void encode_video(const fs::path& source, const fs::path& target, const Media& media, bool compact) {
  const auto profile = MediaEncodingProfile::CreateMp4(VideoEncodingQuality::HD720p);
  auto video = profile.Video();
  video.Width(media.width);
  video.Height(media.height);
  const uint64_t requested = static_cast<uint64_t>(media.bitrate ? media.bitrate : 1800000) *
      (compact ? 38 : 65) / 100;
  video.Bitrate(static_cast<uint32_t>(std::clamp<uint64_t>(requested, 100000, 32000000)));
  video.FrameRate().Numerator(media.rate_n);
  video.FrameRate().Denominator(media.rate_d);
  // MediaTranscoder rotates the raster before encoding.
  video.PixelAspectRatio().Numerator(media.display_pixel_width());
  video.PixelAspectRatio().Denominator(media.display_pixel_height());
  const auto color = video.Properties();
  if (media.primaries) color.Insert(guid{MF_MT_VIDEO_PRIMARIES}, box_value(media.primaries));
  if (media.transfer) color.Insert(guid{MF_MT_TRANSFER_FUNCTION}, box_value(media.transfer));
  if (media.matrix) color.Insert(guid{MF_MT_YUV_MATRIX}, box_value(media.matrix));
  if (media.nominal_range) color.Insert(guid{MF_MT_VIDEO_NOMINAL_RANGE}, box_value(media.nominal_range));
  if (media.channels) {
    auto audio = profile.Audio();
    audio.ChannelCount(media.channels);
    audio.SampleRate(media.audio_rate);
    audio.Bitrate(media.channels == 1 ? 96000 : 128000);
  } else {
    profile.Audio(nullptr);
  }
  MediaTranscoder transcoder;
  transcoder.AlwaysReencode(true);
  const auto plan = transcoder.PrepareFileTranscodeAsync(storage_file(source), storage_file(target), profile).get();
  if (!plan.CanTranscode()) {
    throw MediaFailure(plan.FailureReason() == TranscodeFailureReason::CodecNotFound
                           ? "codec_unavailable" : "invalid_encoding_profile");
  }
  auto encode = plan.TranscodeAsync();
  encode.Progress([](const auto&, double percent) {
    progress("video_encode", static_cast<uint64_t>(percent * 1000));
  });
  encode.get();
}

void emit(const Media& media, uint64_t bytes) {
  std::cout << "{\"mime\":\"" << (media.video ? "video/mp4" : "image/jpeg")
            << "\",\"width\":" << media.display_width() << ",\"height\":" << media.display_height()
            << ",\"durationMs\":" << media.duration << ",\"hasAudio\":"
            << (media.channels ? "true" : "false") << ",\"bytes\":" << bytes << "}\n";
}

void check_copy(const Media& original, const Media& copy) {
  if (original.video != copy.video || original.display_width() != copy.display_width() ||
      original.display_height() != copy.display_height() ||
      std::llabs(original.duration - copy.duration) > 150) {
    throw MediaFailure("result_mismatch");
  }
  if (original.channels != copy.channels ||
      (original.channels && (original.audio_rate != copy.audio_rate ||
                             !original.audio_timing.preserved_by(copy.audio_timing)))) {
    throw MediaFailure("video_audio_changed");
  }
  if (static_cast<uint64_t>(original.display_pixel_width()) * copy.display_pixel_height() !=
      static_cast<uint64_t>(copy.display_pixel_width()) * original.display_pixel_height()) {
    throw MediaFailure("video_aspect_changed");
  }
  if ((original.primaries && original.primaries != copy.primaries) ||
      (original.transfer && original.transfer != copy.transfer) ||
      (original.matrix && original.matrix != copy.matrix) ||
      (original.nominal_range && original.nominal_range != copy.nominal_range)) {
    throw MediaFailure("video_color_changed");
  }
}

void encode(const fs::path& source, const fs::path& target, const std::wstring_view profile) {
  if (profile != L"quality" && profile != L"compact") throw MediaFailure("unsupported_profile");
  const Media original = inspect(source, true);
  if (fs::space(fs::absolute(target).parent_path()).available < checked_size(source) + kReserve) {
    throw MediaFailure("no_space");
  }
  OutputFile guard(target);
  if (original.video) {
    encode_video(source, target, original, profile == L"compact");
  } else {
    encode_photo(source, target, profile == L"compact");
  }
  const Media copy = inspect(target, true);
  check_copy(original, copy);
  const auto bytes = checked_size(target);
  guard.keep = true;
  emit(copy, bytes);
}
}  // namespace

int wmain(int argc, wchar_t** argv) {
  const ProcessMemoryReport memory_report;
  try {
    init_apartment();
    if (argc == 3 && std::wstring_view(argv[1]) == L"identity") {
      generate_identity(argv[2]);
      std::cout << "{\"created\":true}\n";
      return 0;
    }
    if (argc == 3 && std::wstring_view(argv[1]) == L"unlock") {
      unlock_identity(argv[2]);
      return 0;
    }
    if (argc == 3 && std::wstring_view(argv[1]) == L"space") {
      std::cout << "{\"available\":" << fs::space(argv[2]).available << "}\n";
      return 0;
    }
    if (argc == 2 && std::wstring_view(argv[1]) == L"capabilities") {
      emit_capabilities();
      return 0;
    }
    apply_media_process_limits();
    MediaFoundation foundation;
    if (argc == 3 && std::wstring_view(argv[1]) == L"thumbnail") {
      thumbnail(argv[2]);
    } else if (argc == 3 && std::wstring_view(argv[1]) == L"inspect") {
      emit(inspect(argv[2]), checked_size(argv[2]));
    } else if (argc == 4 && std::wstring_view(argv[1]) == L"verify") {
      const Media original = inspect(argv[2], true);
      const Media copy = inspect(argv[3], true);
      check_copy(original, copy);
      emit(copy, checked_size(argv[3]));
    } else if (argc == 5 && std::wstring_view(argv[1]) == L"encode") {
      encode(argv[2], argv[3], argv[4]);
    } else {
      throw MediaFailure("invalid_command");
    }
    return 0;
  } catch (const MediaFailure& error) {
    std::cout << "{\"error\":\"" << error.what() << "\"}\n";
  } catch (const hresult_error& error) {
    const auto code = resource_error(error.code().value);
    std::cout << "{\"error\":\"" << (code ? code : "windows_codec") << "\",\"hresult\":\"0x"
              << std::hex << static_cast<uint32_t>(error.code().value) << "\"}\n";
  } catch (const fs::filesystem_error& error) {
    const auto code = resource_error(HRESULT_FROM_WIN32(error.code().value()));
    std::cout << "{\"error\":\"" << (code ? code : "storage_error") << "\"}\n";
  } catch (const std::bad_alloc&) {
    std::cout << "{\"error\":\"resource_limit\"}\n";
  } catch (const std::exception&) {
    std::cout << "{\"error\":\"storage_error\"}\n";
  }
  return 1;
}
