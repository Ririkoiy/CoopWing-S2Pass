#include "win32_window.h"

#include <algorithm>
#include <dwmapi.h>
#include <uxtheme.h>
#include <windowsx.h>
#include <flutter_windows.h>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

int ResizeBorder(HWND window) {
  const UINT dpi = GetDpiForWindow(window);
  return GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
         GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
}

POINT ClientPoint(HWND window, LPARAM coords) {
  POINT pt = {GET_X_LPARAM(coords), GET_Y_LPARAM(coords)};
  ScreenToClient(window, &pt);
  return pt;
}

// The maximized outer frame starts above the work area. Keep that overhang
// inside the client rect: changing its top in WM_NCCALCSIZE disables native
// caption hit testing on maximized windows.
int CaptionHeight(HWND window) {
  const int strip = MulDiv(32, GetDpiForWindow(window), USER_DEFAULT_SCREEN_DPI);
  return strip + (IsZoomed(window) ? ResizeBorder(window) : 0);
}

// Same warm scrim as Concentric.scrim. System controls retain their own
// hover, contrast and hit testing.
COLORREF Shade(COLORREF base, int alpha) {
  const auto blend = [alpha](int channel, int tint) {
    return (channel * (255 - alpha) + tint * alpha + 127) / 255;
  };
  return RGB(blend(GetRValue(base), 48), blend(GetGValue(base), 43),
             blend(GetBValue(base), 39));
}

void PaintCaption(HWND window, HDC dc, int alpha) {
  RECT strip{};
  GetClientRect(window, &strip);
  strip.bottom = CaptionHeight(window);
  // Black with zero alpha leaves the DWM frame and its buttons visible.
  FillRect(dc, &strip, static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH)));

  // Continue the Flutter sidebar above its child HWND. Keep the control
  // cluster clear even when the window is unusually narrow.
  const int dpi = GetDpiForWindow(window);
  const bool compact = strip.right * USER_DEFAULT_SCREEN_DPI < 720 * dpi;
  const int sidebar = MulDiv(compact ? 72 : 176, dpi, USER_DEFAULT_SCREEN_DPI);
  const int controls = MulDiv(150, dpi, USER_DEFAULT_SCREEN_DPI);
  if (strip.right < sidebar + controls) return;

  strip.right = sidebar;
  HDC buffer = nullptr;
  HPAINTBUFFER surface = BeginBufferedPaint(
      dc, &strip, BPBF_TOPDOWNDIB, nullptr, &buffer);
  if (surface) {
    const auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
    SetDCBrushColor(buffer, Shade(RGB(244, 241, 236), alpha));  // Concentric.canvas
    FillRect(buffer, &strip, brush);
    RECT separator = strip;
    separator.left = strip.right - 1;
    SetDCBrushColor(buffer, Shade(RGB(226, 222, 216), alpha));
    FillRect(buffer, &separator, brush);
    BufferedPaintSetAlpha(surface, nullptr, 255);
    EndBufferedPaint(surface, TRUE);
  }
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW | CS_DBLCLKS;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  BufferedPaintInit();
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
  BufferedPaintUnInit();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  UpdateCaption(window);
  SetWindowPos(window, nullptr, 0, 0, 0, 0, SWP_FRAMECHANGED | SWP_NOMOVE |
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  // Keep WS_OVERLAPPEDWINDOW and let DWM own the real caption buttons,
  // including HTMAXBUTTON for Snap Layouts and WM_NCMOUSELEAVE for hover.
  LRESULT dwm_result = 0;
  const bool handled = DwmDefWindowProc(hwnd, message, wparam, lparam, &dwm_result);
  if (message == WM_NCHITTEST) {
    const POINT pt = ClientPoint(hwnd, lparam);
    RECT client{};
    GetClientRect(hwnd, &client);
    const int border = ResizeBorder(hwnd);
    if (!IsZoomed(hwnd) && pt.y >= 0 && pt.y < border) {
      // Preserve the upper resize corners, including the tip above Close.
      if (pt.x < border) return HTTOPLEFT;
      if (pt.x >= client.right - border) return HTTOPRIGHT;
      if (!handled) return HTTOP;
    }
    if (!handled && pt.y >= 0 && pt.y < CaptionHeight(hwnd) &&
        pt.x >= 0 && pt.x < client.right) {
      return HTCAPTION;
    }
  }
  if (handled) return dwm_result;

  switch (message) {
    case WM_PAINT: {
      PAINTSTRUCT paint{};
      HDC dc = BeginPaint(hwnd, &paint);
      PaintCaption(hwnd, dc, caption_shade_);
      EndPaint(hwnd, &paint);
      return 0;
    }
    case WM_NCCALCSIZE: {
      // Keep the system's left, bottom and right resize borders. Reclaim just
      // the caption. Maximized windows extend beyond the monitor work area.
      auto rect = wparam ? &reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0]
                         : reinterpret_cast<RECT*>(lparam);
      const LONG top = rect->top;
      DefWindowProc(hwnd, message, wparam, lparam);
      rect->top = top;
      return 0;
    }
    case WM_DWMCOMPOSITIONCHANGED:
      UpdateCaption(hwnd);
      break;
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      UpdateCaption(hwnd);
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      if (wparam == SIZE_MINIMIZED) return 0;
      if (caption_height_ != CaptionHeight(hwnd)) UpdateCaption(hwnd);
      if (child_content_ != nullptr) {
        RECT rect = GetClientArea();
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
    case WM_THEMECHANGED:
    case WM_SETTINGCHANGE:
      UpdateTheme(hwnd);
      break;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();
  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, TRUE);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  frame.top = std::min<LONG>(frame.bottom, caption_height_);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateCaption(HWND window) {
  caption_height_ = CaptionHeight(window);
  const MARGINS margins = {0, 0, caption_height_, 0};
  DwmExtendFrameIntoClientArea(window, &margins);
}

void Win32Window::SetCaptionShade(int alpha) {
  alpha = std::clamp(alpha, 0, 255);
  if (!window_handle_ || alpha == caption_shade_) return;
  caption_shade_ = alpha;
  UpdateCaptionColors(window_handle_);
  RECT strip{};
  GetClientRect(window_handle_, &strip);
  strip.bottom = caption_height_;
  InvalidateRect(window_handle_, &strip, FALSE);
}

bool Win32Window::UpdateCaptionColors(HWND window) {
  // Keep native caption hit testing, Snap Layouts and WM_CLOSE handling.
  // The numeric attributes also compile against SDKs older than Windows 11.
  constexpr DWORD kBorderColor = 34;
  constexpr DWORD kCaptionColor = 35;
  constexpr DWORD kTextColor = 36;
  constexpr COLORREF kSystemColor = 0xFFFFFFFF;
  HIGHCONTRASTW contrast = {};
  contrast.cbSize = sizeof(contrast);
  const bool high_contrast =
      SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0) &&
      (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  // Concentric.surface and Concentric.ink in lib/design/concentric.dart.
  const COLORREF background = high_contrast ? kSystemColor :
      Shade(RGB(251, 250, 247), caption_shade_);
  const COLORREF foreground = high_contrast ? kSystemColor : RGB(48, 43, 39);
  if (SUCCEEDED(DwmSetWindowAttribute(window, kCaptionColor, &background,
                                      sizeof(background)))) {
    DwmSetWindowAttribute(window, kTextColor, &foreground, sizeof(foreground));
    DwmSetWindowAttribute(window, kBorderColor, &background, sizeof(background));
    return true;
  }
  return false;
}

void Win32Window::UpdateTheme(HWND window) {
  // Preserve the real window name and icon for the taskbar and Alt+Tab.
  constexpr DWORD flags = WTNCA_NODRAWICON | WTNCA_NODRAWCAPTION;
  WTA_OPTIONS options = {flags, flags};
  SetWindowThemeAttribute(window, WTA_NONCLIENT, &options, sizeof(options));
  if (UpdateCaptionColors(window)) return;

  // On older Windows releases retain the system's light/dark caption.
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
