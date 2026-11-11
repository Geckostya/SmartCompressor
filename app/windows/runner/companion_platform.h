#ifndef RUNNER_COMPANION_PLATFORM_H_
#define RUNNER_COMPANION_PLATFORM_H_
#include <windows.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>
#include <memory>
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
CreateCompanionPlatformChannel(flutter::BinaryMessenger* messenger, HWND window);
void ReleaseCompanionPower();
#endif
