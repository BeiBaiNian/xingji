#include "flutter_window.h"

#include <shellapi.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project, const std::vector<std::string>& arguments)
    : project_(project), arguments_(arguments) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  desktop_bridge_ = std::make_unique<DesktopBridge>(GetHandle(), flutter_controller_->engine()->messenger(), arguments_);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (std::find(arguments_.begin(), arguments_.end(), "--background") == arguments_.end()) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  desktop_bridge_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (desktop_bridge_) {
    auto result = desktop_bridge_->HandleMessage(message, wparam, lparam);
    if (result) return *result;
  }
  if (message == WM_NCCALCSIZE && wparam == TRUE) {
    auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
    if (IsZoomed(hwnd)) {
      HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      MONITORINFO mi{};
      mi.cbSize = sizeof(mi);
      if (GetMonitorInfoW(monitor, &mi)) {
        params->rgrc[0] = mi.rcWork;
        // Preserve a 1px edge when the taskbar is auto-hidden on this monitor.
        if (EqualRect(&mi.rcWork, &mi.rcMonitor)) {
          APPBARDATA abd{};
          abd.cbSize = sizeof(abd);
          if ((SHAppBarMessage(ABM_GETSTATE, &abd) & ABS_AUTOHIDE) != 0 &&
              SHAppBarMessage(ABM_GETTASKBARPOS, &abd) != 0) {
            switch (abd.uEdge) {
              case ABE_TOP:
                params->rgrc[0].top += 1;
                break;
              case ABE_BOTTOM:
                params->rgrc[0].bottom -= 1;
                break;
              case ABE_LEFT:
                params->rgrc[0].left += 1;
                break;
              case ABE_RIGHT:
                params->rgrc[0].right -= 1;
                break;
            }
          }
        }
      }
    } else {
      // Keep native left/right/bottom resize borders and reclaim only the top
      // caption bar into the client area for Flutter's DesktopTitleBar.
      const UINT dpi = GetDpiForWindow(hwnd);
      const int frame_x = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi);
      const int frame_y = GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi);
      const int padded = GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
      params->rgrc[0].left += frame_x + padded;
      params->rgrc[0].right -= frame_x + padded;
      params->rgrc[0].bottom -= frame_y + padded;
    }
    return 0;
  }
  if (message == WM_NCHITTEST && !IsZoomed(hwnd)) {
    const LRESULT base = DefWindowProc(hwnd, message, wparam, lparam);
    if (base == HTCLIENT) {
      POINT pt = {static_cast<short>(LOWORD(lparam)),
                  static_cast<short>(HIWORD(lparam))};
      ScreenToClient(hwnd, &pt);
      RECT client{};
      GetClientRect(hwnd, &client);
      const UINT dpi = GetDpiForWindow(hwnd);
      const int border = MulDiv(6, static_cast<int>(dpi), 96);
      const int corner = MulDiv(12, static_cast<int>(dpi), 96);
      if (pt.y >= 0 && pt.y < border) {
        if (pt.x < corner) return HTTOPLEFT;
        if (pt.x >= client.right - corner) return HTTOPRIGHT;
        return HTTOP;
      }
    }
    return base;
  }
  if (message == WM_NCACTIVATE) {
    // Prevent classic non-client caption repaint flash on focus transitions.
    return DefWindowProc(hwnd, message, wparam, -1);
  }
  if (message == WM_GETMINMAXINFO) {
    auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
    const double scale = GetDpiForWindow(hwnd) / 96.0;
    limits->ptMinTrackSize.x = static_cast<LONG>(1080 * scale);
    limits->ptMinTrackSize.y = static_cast<LONG>(700 * scale);
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
