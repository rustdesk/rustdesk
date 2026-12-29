#pragma once

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <commctrl.h>
#include <ole2.h>
#include <shellapi.h>

#include <iostream>
#include <memory>
#include <vector>

#include "utils.h"

#pragma comment(lib, "comctl32.lib")

namespace {

// Use the desktop_drop channel, but report COPY explicitly and query each path's
// actual size. A remote drop must never tell the local shell to remove a file.
class FileDropTarget final : public IDropTarget {
 public:
  FileDropTarget(HWND view, flutter::BinaryMessenger* messenger)
      : view_(view),
        channel_(messenger, "desktop_drop",
                 &flutter::StandardMethodCodec::GetInstance()) {}

  void SetEnabled(bool enabled) {
    if (!enabled && accepting_) DragLeave();
    enabled_ = enabled;
  }

  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID iid, void** out) override {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (iid != IID_IUnknown && iid != IID_IDropTarget) return E_NOINTERFACE;
    *out = static_cast<IDropTarget*>(this);
    AddRef();
    return S_OK;
  }

  ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs_); }

  ULONG STDMETHODCALLTYPE Release() override {
    const auto remaining = InterlockedDecrement(&refs_);
    if (!remaining) delete this;
    return remaining;
  }

  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data, DWORD, POINTL point,
                                      DWORD* effect) override {
    accepting_ = enabled_ && (*effect & DROPEFFECT_COPY) &&
                 data->QueryGetData(&format_) == S_OK;
    return Update("entered", point, effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL point, DWORD* effect) override {
    return Update("updated", point, effect);
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    if (accepting_) channel_.InvokeMethod("exited", nullptr);
    accepting_ = false;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data, DWORD, POINTL point,
                                 DWORD* effect) override {
    if (FAILED(Update("updated", point, effect)) || !*effect) return DragLeave();
    STGMEDIUM medium{};
    const HRESULT status = data->GetData(&format_, &medium);
    if (FAILED(status)) {
      *effect = DROPEFFECT_NONE;
      DragLeave();
      return status;
    }
    auto paths = Paths(static_cast<HDROP>(medium.hGlobal));
    ReleaseStgMedium(&medium);
    if (paths.empty()) {
      *effect = DROPEFFECT_NONE;
      return DragLeave();
    }
    channel_.InvokeMethod("performOperation",
                          std::make_unique<flutter::EncodableValue>(std::move(paths)));
    accepting_ = false;
    return S_OK;
  }

 private:
  HRESULT Update(const char* method, POINTL location, DWORD* effect) {
    *effect = accepting_ ? (*effect & DROPEFFECT_COPY) : DROPEFFECT_NONE;
    if (!*effect) return S_OK;
    POINT point{location.x, location.y};
    if (!ScreenToClient(view_, &point)) {
      *effect = DROPEFFECT_NONE;
      return E_FAIL;
    }
    flutter::EncodableList position{flutter::EncodableValue(double(point.x)),
                                    flutter::EncodableValue(double(point.y))};
    channel_.InvokeMethod(method,
                          std::make_unique<flutter::EncodableValue>(std::move(position)));
    return S_OK;
  }

  static flutter::EncodableList Paths(HDROP drop) {
    flutter::EncodableList paths;
    const auto count = DragQueryFileW(drop, UINT_MAX, nullptr, 0);
    for (UINT i = 0; i < count; ++i) {
      const UINT length = DragQueryFileW(drop, i, nullptr, 0);
      if (!length || length == UINT_MAX) return {};
      std::vector<wchar_t> buffer(length + 1);
      if (DragQueryFileW(drop, i, buffer.data(), length + 1) != length) return {};
      auto path = Utf8FromUtf16(buffer.data());
      if (path.empty()) return {};
      if (path.back() == '\0') path.pop_back();
      paths.emplace_back(std::move(path));
    }
    return paths;
  }

  HWND view_;
  flutter::MethodChannel<> channel_;
  FORMATETC format_{CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  LONG refs_ = 1;
  bool enabled_ = true;
  bool accepting_ = false;
};

LRESULT CALLBACK FileDropWindowProc(HWND view, UINT message, WPARAM wparam,
                                    LPARAM lparam, UINT_PTR id, DWORD_PTR) {
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(view, FileDropWindowProc, id);
    RevokeDragDrop(view);
    OleUninitialize();
  }
  return DefSubclassProc(view, message, wparam, lparam);
}

bool SetFileDropEnabled(HWND view, flutter::BinaryMessenger* messenger, bool enabled) {
  DWORD_PTR data = 0;
  if (GetWindowSubclass(view, FileDropWindowProc, 0, &data)) {
    reinterpret_cast<FileDropTarget*>(data)->SetEnabled(enabled);
    return true;
  }
  if (!enabled) return true;
  const HRESULT ole = OleInitialize(nullptr);
  if (FAILED(ole)) {
    std::cerr << "Could not initialize OLE for file drops: " << ole << '\n';
    return false;
  }
  auto* target = new FileDropTarget(view, messenger);
  const HRESULT status = RegisterDragDrop(view, target);
  // OLE keeps the target alive until the subclass revokes it at WM_NCDESTROY.
  const bool registered = SUCCEEDED(status) &&
      SetWindowSubclass(view, FileDropWindowProc, 0, reinterpret_cast<DWORD_PTR>(target));
  target->Release();
  if (!registered) {
    if (SUCCEEDED(status)) RevokeDragDrop(view);
    OleUninitialize();
    std::cerr << "Could not register file drop target: " << status << '\n';
  }
  return registered;
}

}  // namespace
