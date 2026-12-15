#include "gfx/d2d_context.hpp"

#include <algorithm>

namespace muziko {

bool D2DContext::init(HWND hwnd, UINT width_px, UINT height_px, float dpi) {
  hwnd_ = hwnd;
  width_px_ = std::max<UINT>(1, width_px);
  height_px_ = std::max<UINT>(1, height_px);
  dpi_ = std::max(96.0f, dpi);

  if (!d2d_factory_) {
    D2D1_FACTORY_OPTIONS opts{};
    if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED,
                                 __uuidof(ID2D1Factory1), &opts,
                                 reinterpret_cast<void**>(d2d_factory_.GetAddressOf())))) {
      return false;
    }
  }
  if (!dwrite_factory_) {
    if (FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory1),
                                   reinterpret_cast<IUnknown**>(dwrite_factory_.GetAddressOf())))) {
      return false;
    }
  }
  if (!wic_factory_) {
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(wic_factory_.GetAddressOf())))) {
      return false;
    }
  }
  if (!create_device_resources()) return false;
  if (!create_swapchain_target()) return false;
  return true;
}

void D2DContext::release_device_resources() {
  target_bitmap_.Reset();
  if (d2d_dc_) d2d_dc_->SetTarget(nullptr);
  dcomp_visual_.Reset();
  dcomp_target_.Reset();
  dcomp_device_.Reset();
  swap_chain_.Reset();
  d2d_dc_.Reset();
  d2d_device_.Reset();
  dxgi_device_.Reset();
  d3d_device_.Reset();
}

void D2DContext::shutdown() {
  release_device_resources();
  wic_factory_.Reset();
  dwrite_factory_.Reset();
  d2d_factory_.Reset();
}

bool D2DContext::create_device_resources() {
  release_device_resources();

  UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
  D3D_FEATURE_LEVEL levels[] = {
      D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0,
      D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0,
  };
  HRESULT hr = D3D11CreateDevice(
      nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, flags, levels, ARRAYSIZE(levels),
      D3D11_SDK_VERSION, d3d_device_.GetAddressOf(), nullptr, nullptr);
  if (FAILED(hr)) {
    hr = D3D11CreateDevice(
        nullptr, D3D_DRIVER_TYPE_WARP, nullptr, flags, levels, ARRAYSIZE(levels),
        D3D11_SDK_VERSION, d3d_device_.GetAddressOf(), nullptr, nullptr);
  }
  if (FAILED(hr)) return false;

  if (FAILED(d3d_device_.As(&dxgi_device_))) return false;
  if (FAILED(d2d_factory_->CreateDevice(dxgi_device_.Get(), d2d_device_.GetAddressOf()))) {
    return false;
  }
  if (FAILED(d2d_device_->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE,
                                              d2d_dc_.GetAddressOf()))) {
    return false;
  }
  d2d_dc_->SetDpi(dpi_, dpi_);

  ComPtr<IDXGIDevice> dxgi_dev = dxgi_device_;
  ComPtr<IDXGIAdapter> adapter;
  ComPtr<IDXGIFactory2> factory;
  if (FAILED(dxgi_dev->GetAdapter(adapter.GetAddressOf()))) return false;
  if (FAILED(adapter->GetParent(IID_PPV_ARGS(factory.GetAddressOf())))) return false;

  DXGI_SWAP_CHAIN_DESC1 sc_desc{};
  sc_desc.Width = width_px_;
  sc_desc.Height = height_px_;
  sc_desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
  sc_desc.SampleDesc.Count = 1;
  sc_desc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
  sc_desc.BufferCount = 2;
  sc_desc.Scaling = DXGI_SCALING_STRETCH;
  sc_desc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL;
  sc_desc.AlphaMode = DXGI_ALPHA_MODE_PREMULTIPLIED;

  if (FAILED(factory->CreateSwapChainForComposition(
          d3d_device_.Get(), &sc_desc, nullptr, swap_chain_.GetAddressOf()))) {
    return false;
  }

  if (FAILED(DCompositionCreateDevice(dxgi_device_.Get(),
                                    IID_PPV_ARGS(dcomp_device_.GetAddressOf())))) {
    return false;
  }
  if (FAILED(dcomp_device_->CreateTargetForHwnd(hwnd_, FALSE, dcomp_target_.GetAddressOf()))) {
    return false;
  }
  if (FAILED(dcomp_device_->CreateVisual(dcomp_visual_.GetAddressOf()))) return false;
  if (FAILED(dcomp_visual_->SetContent(swap_chain_.Get()))) return false;
  if (FAILED(dcomp_target_->SetRoot(dcomp_visual_.Get()))) return false;
  if (FAILED(dcomp_device_->Commit())) return false;

  ++device_gen_;
  return true;
}

bool D2DContext::create_swapchain_target() {
  if (!swap_chain_ || !d2d_dc_) return false;
  ComPtr<IDXGISurface> surface;
  if (FAILED(swap_chain_->GetBuffer(0, IID_PPV_ARGS(surface.GetAddressOf())))) return false;

  D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(
      D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED),
      dpi_, dpi_);

  target_bitmap_.Reset();
  if (FAILED(d2d_dc_->CreateBitmapFromDxgiSurface(surface.Get(), &props,
                                                  target_bitmap_.GetAddressOf()))) {
    return false;
  }
  d2d_dc_->SetTarget(target_bitmap_.Get());
  d2d_dc_->SetDpi(dpi_, dpi_);
  return true;
}

bool D2DContext::resize(UINT width_px, UINT height_px, float dpi) {
  width_px_ = std::max<UINT>(1, width_px);
  height_px_ = std::max<UINT>(1, height_px);
  dpi_ = std::max(96.0f, dpi);

  if (!swap_chain_ || !d2d_dc_) {
    return create_device_resources() && create_swapchain_target();
  }
  d2d_dc_->SetTarget(nullptr);
  target_bitmap_.Reset();

  HRESULT hr = swap_chain_->ResizeBuffers(
      2, width_px_, height_px_, DXGI_FORMAT_B8G8R8A8_UNORM, 0);
  if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) {
    return create_device_resources() && create_swapchain_target();
  }
  if (FAILED(hr)) return false;
  return create_swapchain_target();
}

void D2DContext::set_dpi(float dpi) {
  dpi_ = std::max(96.0f, dpi);
  if (d2d_dc_) d2d_dc_->SetDpi(dpi_, dpi_);
}

bool D2DContext::begin_draw() {
  if (!d2d_dc_ || !swap_chain_) {
    if (!hwnd_ || !d2d_factory_ || !create_device_resources() || !create_swapchain_target()) {
      return false;
    }
  }
  d2d_dc_->BeginDraw();
  return true;
}

bool D2DContext::end_draw(bool* recreated_out) {
  if (recreated_out) *recreated_out = false;
  if (!d2d_dc_ || !swap_chain_) return false;
  HRESULT hr = d2d_dc_->EndDraw();
  if (hr == D2DERR_RECREATE_TARGET) {
    bool ok = create_device_resources() && create_swapchain_target();
    if (ok && recreated_out) *recreated_out = true;
    return ok;
  }
  if (FAILED(hr)) return false;
  hr = swap_chain_->Present(1, 0);
  if (hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_RESET) {
    bool ok = create_device_resources() && create_swapchain_target();
    if (ok && recreated_out) *recreated_out = true;
    return ok;
  }
  return SUCCEEDED(hr);
}

}  // namespace muziko
