#include "companion_platform.h"
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <shellapi.h>
#include <wrl/client.h>
#include <string>
#include <vector>

namespace {
bool keep_awake = false;
std::string Utf8(const std::wstring& text) {
  int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  if (size <= 0) return {};
  std::string result(size, '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), result.data(), size, nullptr, nullptr);
  return result;
}

bool StartupCommand(std::wstring& command) {
  std::vector<wchar_t> path(32768);
  const DWORD size = GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (!size || size >= path.size()) return false;
  command = L"\"" + std::wstring(path.data(), size) + L"\"";
  return command.size() <= 260;
}

void Startup(const flutter::MethodCall<flutter::EncodableValue>& call,
             flutter::MethodResult<flutter::EncodableValue>* result) {
  const bool setting = call.method_name() == "setStartup";
  const auto* enabled = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
  if (setting && !enabled) { result->Error("invalid_argument"); return; }
  std::wstring command;
  if (!StartupCommand(command)) { result->Error("startup_path"); return; }
  HKEY key = nullptr;
  const wchar_t* key_path = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
  LSTATUS status = setting && *enabled
      ? RegCreateKeyExW(HKEY_CURRENT_USER, key_path, 0, nullptr, 0,
          KEY_QUERY_VALUE | KEY_SET_VALUE, nullptr, &key, nullptr)
      : RegOpenKeyExW(HKEY_CURRENT_USER, key_path, 0,
          KEY_QUERY_VALUE | (setting ? KEY_SET_VALUE : 0), &key);
  if (status == ERROR_FILE_NOT_FOUND) {
    result->Success(flutter::EncodableValue(flutter::EncodableMap{
        {flutter::EncodableValue("enabled"), flutter::EncodableValue(false)},
        {flutter::EncodableValue("conflict"), flutter::EncodableValue(false)}}));
    return;
  }
  if (status != ERROR_SUCCESS) { result->Error("startup_access"); return; }
  DWORD type = 0, bytes = 0;
  status = RegQueryValueExW(key, L"SmartCompressor", nullptr, &type, nullptr, &bytes);
  bool conflict = false;
  std::wstring stored;
  if (status == ERROR_SUCCESS) {
    if (type != REG_SZ || bytes < sizeof(wchar_t) || bytes > 65536 || bytes % sizeof(wchar_t)) {
      conflict = true;
    } else {
      std::vector<wchar_t> value(bytes / sizeof(wchar_t) + 1, L'\0');
      status = RegQueryValueExW(key, L"SmartCompressor", nullptr, &type,
          reinterpret_cast<BYTE*>(value.data()), &bytes);
      if (status == ERROR_SUCCESS) stored = value.data();
      else conflict = true;
      conflict = conflict || stored != command;
    }
  } else if (status != ERROR_FILE_NOT_FOUND) conflict = true;
  if (setting && conflict) {
    RegCloseKey(key); result->Error("startup_conflict"); return;
  }
  if (setting) {
    status = *enabled
        ? RegSetValueExW(key, L"SmartCompressor", 0, REG_SZ,
            reinterpret_cast<const BYTE*>(command.c_str()),
            static_cast<DWORD>((command.size() + 1) * sizeof(wchar_t)))
        : RegDeleteValueW(key, L"SmartCompressor");
    if (status != ERROR_SUCCESS && status != ERROR_FILE_NOT_FOUND) {
      RegCloseKey(key); result->Error("startup_access"); return;
    }
  }
  RegCloseKey(key);
  result->Success(flutter::EncodableValue(flutter::EncodableMap{
      {flutter::EncodableValue("enabled"), flutter::EncodableValue(setting ? *enabled : stored == command)},
      {flutter::EncodableValue("conflict"), flutter::EncodableValue(conflict)}}));
}
}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateCompanionPlatformChannel(flutter::BinaryMessenger* messenger, HWND window) {
  auto channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "smartcompressor/companion", &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler([window](const auto& call, auto result) {
    if (call.method_name() == "chooseStorageFolder") {
      Microsoft::WRL::ComPtr<IFileOpenDialog> dialog;
      HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
          IID_PPV_ARGS(&dialog));
      DWORD options = 0;
      if (SUCCEEDED(hr)) hr = dialog->GetOptions(&options);
      if (SUCCEEDED(hr)) hr = dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
      if (SUCCEEDED(hr)) hr = dialog->SetTitle(L"Выберите папку хранилища SmartCompressor");
      if (SUCCEEDED(hr)) hr = dialog->Show(window);
      if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) { result->Success(); return; }
      Microsoft::WRL::ComPtr<IShellItem> item;
      if (SUCCEEDED(hr)) hr = dialog->GetResult(&item);
      PWSTR path = nullptr;
      if (SUCCEEDED(hr)) hr = item->GetDisplayName(SIGDN_FILESYSPATH, &path);
      if (FAILED(hr)) { result->Error("folder_unavailable"); return; }
      const std::string utf8 = Utf8(path);
      CoTaskMemFree(path);
      if (utf8.empty()) result->Error("folder_unavailable");
      else result->Success(flutter::EncodableValue(utf8));
    } else if (call.method_name() == "previewMedia") {
      const auto* path = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!path || path->empty() || path->size() > 32767 || path->find('\0') != std::string::npos) {
        result->Error("invalid_argument"); return;
      }
      const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
          path->data(), static_cast<int>(path->size()), nullptr, 0);
      if (length <= 0) { result->Error("invalid_argument"); return; }
      std::wstring file(length, L'\0');
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path->data(),
          static_cast<int>(path->size()), file.data(), length);
      for (auto& ch : file) if (ch == L'/') ch = L'\\';
      // Only a local absolute media file. No URLs, shell commands or executables.
      const auto dot = file.find_last_of(L'.');
      const auto extension = dot == std::wstring::npos ? L"" : file.substr(dot);
      const DWORD attributes = GetFileAttributesW(file.c_str());
      if (file.size() < 4 || file[1] != L':' || file[2] != L'\\' ||
          (extension != L".jpg" && extension != L".mp4") ||
          attributes == INVALID_FILE_ATTRIBUTES ||
          (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
        result->Error("invalid_media"); return;
      }
      SHELLEXECUTEINFOW open{sizeof(open)};
      open.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
      open.hwnd = window;
      open.lpVerb = L"open";
      open.lpFile = file.c_str();
      open.nShow = SW_SHOWNORMAL;
      if (!ShellExecuteExW(&open)) { result->Error("viewer_unavailable"); return; }
      result->Success();
    } else if (call.method_name() == "setKeepAwake") {
      const auto* enabled = call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
      if (!enabled) { result->Error("invalid_argument"); return; }
      if (!SetThreadExecutionState(ES_CONTINUOUS | (*enabled ? ES_SYSTEM_REQUIRED : 0))) {
        result->Error("power_unavailable"); return;
      }
      keep_awake = *enabled;
      result->Success(flutter::EncodableValue(keep_awake));
    } else if (call.method_name() == "getKeepAwake") {
      result->Success(flutter::EncodableValue(keep_awake));
    } else if (call.method_name() == "getStartup" || call.method_name() == "setStartup") {
      Startup(call, result.get());
    } else result->NotImplemented();
  });
  return channel;
}

void ReleaseCompanionPower() {
  SetThreadExecutionState(ES_CONTINUOUS);
  keep_awake = false;
}
