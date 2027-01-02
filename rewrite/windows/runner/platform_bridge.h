#ifndef RUNNER_PLATFORM_BRIDGE_H_
#define RUNNER_PLATFORM_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <windows.h>

// Windows equivalent of the Android Kotlin platform channel
// (com.lhjyxy99.gitapps/platform). Dart side is unchanged:
// lib/engine/platform.dart. Android-only concepts (Root/Shizuku/
// Dhizuku/APK extraction/vibration) return explicit false/empty
// results instead of pretending to succeed.
// Window-message hook (tray, drag-drop, protocol forwarding)
// called from Win32Window::MessageHandler.
bool PlatformBridgeHandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                 LPARAM lparam, LRESULT* result);

class PlatformBridge {
 public:
  PlatformBridge(flutter::BinaryMessenger* messenger, HWND window);
  ~PlatformBridge();

 private:
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_ = nullptr;
};

#endif  // RUNNER_PLATFORM_BRIDGE_H_
