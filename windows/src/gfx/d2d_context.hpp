#pragma once

#include <d2d1_1.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dwrite_1.h>
#include <dxgi1_2.h>
#include <wincodec.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>

namespace muziko {

using Microsoft::WRL::ComPtr;

/// 封装 D3D11 + DXGI SwapChain + DirectComposition + Direct2D 1.1 + DirectWrite + WIC。
class D2DContext {
 public:
  bool init(HWND hwnd, UINT width_px, UINT height_px, float dpi);
  void shutdown();

  bool resize(UINT width_px, UINT height_px, float dpi);
  void set_dpi(float dpi);

  bool begin_draw();
  /// 结束绘制并呈现；若发生设备丢失并完成重建，*recreated_out 置为 true。
  bool end_draw(bool* recreated_out = nullptr);

  ID2D1DeviceContext* dc() const { return d2d_dc_.Get(); }
  IDWriteFactory1* dwrite() const { return dwrite_factory_.Get(); }
  IWICImagingFactory* wic() const { return wic_factory_.Get(); }
  uint64_t device_generation() const { return device_gen_; }
  float dpi() const { return dpi_; }
  float dip_width() const { return width_px_ * 96.0f / dpi_; }
  float dip_height() const { return height_px_ * 96.0f / dpi_; }

 private:
  bool create_device_resources();
  bool create_swapchain_target();
  void release_device_resources();

  HWND hwnd_ = nullptr;
  UINT width_px_ = 1;
  UINT height_px_ = 1;
  float dpi_ = 96.0f;
  uint64_t device_gen_ = 0;

  ComPtr<ID3D11Device> d3d_device_;
  ComPtr<IDXGIDevice> dxgi_device_;
  ComPtr<IDXGISwapChain1> swap_chain_;
  ComPtr<IDCompositionDevice> dcomp_device_;
  ComPtr<IDCompositionTarget> dcomp_target_;
  ComPtr<IDCompositionVisual> dcomp_visual_;

  ComPtr<ID2D1Factory1> d2d_factory_;
  ComPtr<ID2D1Device> d2d_device_;
  ComPtr<ID2D1DeviceContext> d2d_dc_;
  ComPtr<ID2D1Bitmap1> target_bitmap_;

  ComPtr<IDWriteFactory1> dwrite_factory_;
  ComPtr<IWICImagingFactory> wic_factory_;
};

}  // namespace muziko
