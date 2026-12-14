#pragma once

// XeGTAO ambient occlusion at full resolution, replacing the game's AO chain (7 pixel shader draws, see "main.cpp").
// Shaders: Shaders/Batman The Telltale Series/Luma_Batman_XeGTAO.hlsl (native compute shaders registered in "main.cpp").
// Passes: prefilter (raw depth -> 5 linear depth mips), main (visibility + edges, one variant per quality),
// denoise FA0 (intermediate), denoise FA1 (final, RGBA16F, the game AO replacement). All 8x8 threads.
// Constants: cbuffer "BatmanXeGTAO" at b10 (80 bytes), filled per run from the scene's view constants (see "constant_capture.h").
// Must be included after "core.hpp" and "motion_vectors.h" (uses ComPtr, DeviceData, DrawStateStack, BatmanMotionVectors::CreatingOwnObjects).
// Every failure logs its reason once (see "Fail()"), with the values that decided it.

#include <cmath>
#include <cstring>
#include <format>
#include <string>

namespace BatmanXeGTAO
{
   // Matches the "BatmanXeGTAO" cbuffer (b10) of Luma_Batman_XeGTAO.hlsl
   struct Constants
   {
      uint32_t viewport_size[2] = {};
      float viewport_pixel_size[2] = {};
      float depth_a = 0.f;
      float depth_b = 0.f;
      float camera_tan_half_fov[2] = {};
      float ndc_to_view_mul[2] = {};
      float ndc_to_view_add[2] = {};
      float ao_strength = 1.f;
      float final_value_power = 1.f;
      float radius_override = 0.f;
      float debug_view = 0.f; // DEVELOPMENT only (0 = off)
      uint32_t frame_index = 0;
      uint32_t padding[3] = {};
   };
   static_assert(sizeof(Constants) == 80, "The BatmanXeGTAO cbuffer is 5 float4");

   // Native compute shader names (native_compute_shaders are keyed by CompileTimeStringHash of these)
   constexpr const char* kPrefilterName = "Batman XeGTAO Prefilter CS";
   constexpr const char* kMainNames[4] = {"Batman XeGTAO Main CS Q0", "Batman XeGTAO Main CS Q1", "Batman XeGTAO Main CS Q2", "Batman XeGTAO Main CS Q3"};
   constexpr const char* kDenoiseFA0Name = "Batman XeGTAO Denoise FA0 CS";
   constexpr const char* kDenoiseFA1Name = "Batman XeGTAO Denoise FA1 CS";

   constexpr UINT kDepthMips = 5;
   constexpr UINT kMinDimension = 16;

   // A failure reason, logged once per distinct text (see "BatmanMotionVectors::LogOnce()")
   inline void Fail(const std::string& reason)
   {
      BatmanMotionVectors::LogOnce(reshade::log::level::warning, "Batman XeGTAO: " + reason);
   }

   // The mod's XeGTAO resources (resolution dependent, recreated on a size change) and per run state
   struct State
   {
      ComPtr<ID3D11Buffer> constant_buffer; // dynamic, Constants
      ComPtr<ID3D11Texture2D> depth_texture; // R32_FLOAT, kDepthMips mips (linear view depth)
      ComPtr<ID3D11ShaderResourceView> depth_srv;
      ComPtr<ID3D11UnorderedAccessView> depth_uavs[kDepthMips];
      ComPtr<ID3D11Texture2D> working_texture; // R8G8_UNORM, main pass output (visibility + edges)
      ComPtr<ID3D11ShaderResourceView> working_srv;
      ComPtr<ID3D11UnorderedAccessView> working_uav;
      ComPtr<ID3D11Texture2D> denoised_texture; // R8G8_UNORM, denoise FA0 output
      ComPtr<ID3D11ShaderResourceView> denoised_srv;
      ComPtr<ID3D11UnorderedAccessView> denoised_uav;
      ComPtr<ID3D11Texture2D> output_texture; // R16G16B16A16_FLOAT, full resolution final AO (the game AO replacement)
      ComPtr<ID3D11ShaderResourceView> output_srv;
      ComPtr<ID3D11UnorderedAccessView> output_uav;
      UINT width = 0;
      UINT height = 0;

      // The scene depth read by the prefilter (R32_FLOAT view of the scene DSV), cached by resource
      ComPtr<ID3D11Resource> raw_depth_source;
      ComPtr<ID3D11ShaderResourceView> raw_depth_srv;

      // The last valid view constants (the fallback when this frame has none): depth_a / depth_b / tan half FOV
      bool has_view = false;
      float view_depth_a = 0.f;
      float view_depth_b = 0.f;
      float view_tan_x = 0.f;
      float view_tan_y = 0.f;

      // Set once the output was produced at least once (the lit scene reads it from then on)
      bool produced = false;

      // This frame's chain: the first game AO draw runs XeGTAO. "ran" is set then, "ok" if it produced the output.
      bool chain_ran = false;
      bool chain_ok = false;
      // The game's final AO texture (the RT0 of the blur 0x599DE4AE), remembered before its draws are cancelled
      ComPtr<ID3D11Resource> game_ao_resource;
   };

   // The view constants of the scene (see "constant_capture.h" g_view_rows): row5 = (?, 2 * tanY, near, far), row6.w = aspect, row7 = (x, y).
   // Normalized linear depth = y / (d - x). Returns false if the values are not sane.
   inline bool ComputeView(const float rows[12], float& depth_a, float& depth_b, float& tan_x, float& tan_y)
   {
      const float near_plane = rows[2];
      const float far_plane = rows[3];
      const float aspect = rows[7];
      const float tanY = rows[1] * 0.5f;
      if (!(near_plane > 0.f) || !(far_plane > near_plane) || !(aspect > 0.f) || !(tanY > 0.05f && tanY < 5.f))
      {
         Fail(std::format("view constants not sane (near {}, far {}, aspect {}, tanY {}, row5 {} {} {} {}, row6.w {}, row7 {} {})", near_plane, far_plane, aspect, tanY, rows[0], rows[1], rows[2], rows[3], rows[7], rows[8], rows[9]));
         return false;
      }
      tan_y = tanY;
      tan_x = tanY * aspect;
      depth_a = rows[9] * far_plane;
      depth_b = -rows[8];
      if (!std::isfinite(depth_a) || !std::isfinite(depth_b))
      {
         Fail(std::format("view depth constants not finite (depth_a {}, depth_b {})", depth_a, depth_b));
         return false;
      }
      return true;
   }

   // A 2D texture of the given format (SRV on all mips; UAV only with one mip). Returns false on failure, with the reason logged.
   inline bool CreateTexture2D(ID3D11Device* device, UINT width, UINT height, DXGI_FORMAT format, UINT mip_count, bool with_uav, ComPtr<ID3D11Texture2D>& texture, ComPtr<ID3D11ShaderResourceView>& srv, ComPtr<ID3D11UnorderedAccessView>& uav, const char* what)
   {
      D3D11_TEXTURE2D_DESC desc = {};
      desc.Width = width;
      desc.Height = height;
      desc.MipLevels = mip_count;
      desc.ArraySize = 1;
      desc.Format = format;
      desc.SampleDesc.Count = 1;
      desc.Usage = D3D11_USAGE_DEFAULT;
      desc.BindFlags = D3D11_BIND_SHADER_RESOURCE | (with_uav ? D3D11_BIND_UNORDERED_ACCESS : 0u);
      HRESULT hr = device->CreateTexture2D(&desc, nullptr, texture.put());
      if (FAILED(hr))
      {
         Fail(std::format("CreateTexture2D {} failed (HRESULT 0x{:08X}, {}x{}, format {}, mips {}, uav {})", what, uint32_t(hr), width, height, int(format), mip_count, with_uav));
         return false;
      }
      hr = device->CreateShaderResourceView(texture.get(), nullptr, srv.put());
      if (FAILED(hr))
      {
         Fail(std::format("CreateShaderResourceView {} failed (HRESULT 0x{:08X}, format {})", what, uint32_t(hr), int(format)));
         return false;
      }
      if (with_uav && mip_count == 1)
      {
         hr = device->CreateUnorderedAccessView(texture.get(), nullptr, uav.put());
         if (FAILED(hr))
         {
            Fail(std::format("CreateUnorderedAccessView {} failed (HRESULT 0x{:08X}, format {})", what, uint32_t(hr), int(format)));
            return false;
         }
      }
      return true;
   }

   // Makes the resolution dependent resources (a complete set, replacing the previous one only on success). Creation only, no lock held.
   inline bool PrepareResources(ID3D11Device* device, State& state, UINT width, UINT height)
   {
      const BatmanMotionVectors::CreatingOwnObjects creating_own_objects;
      if (!state.constant_buffer)
      {
         D3D11_BUFFER_DESC buffer_desc = {};
         buffer_desc.ByteWidth = sizeof(Constants);
         buffer_desc.Usage = D3D11_USAGE_DYNAMIC;
         buffer_desc.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
         buffer_desc.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
         const HRESULT hr = device->CreateBuffer(&buffer_desc, nullptr, state.constant_buffer.put());
         if (FAILED(hr))
         {
            Fail(std::format("CreateBuffer constants failed (HRESULT 0x{:08X}, {} bytes)", uint32_t(hr), sizeof(Constants)));
            return false;
         }
      }
      if (state.width == width && state.height == height && state.depth_texture)
         return true;

      State next;
      next.constant_buffer = state.constant_buffer;
      next.raw_depth_source = state.raw_depth_source;
      next.raw_depth_srv = state.raw_depth_srv;
      next.has_view = state.has_view;
      next.view_depth_a = state.view_depth_a;
      next.view_depth_b = state.view_depth_b;
      next.view_tan_x = state.view_tan_x;
      next.view_tan_y = state.view_tan_y;
      next.produced = false; // the old output has another size, the swaps wait for the new one
      next.game_ao_resource = state.game_ao_resource;
      next.chain_ran = state.chain_ran;
      next.chain_ok = state.chain_ok;

      // The depth mips are written through one UAV per mip (created below), so the texture is UAV bindable
      ComPtr<ID3D11UnorderedAccessView> unused_uav;
      if (!CreateTexture2D(device, width, height, DXGI_FORMAT_R32_FLOAT, kDepthMips, true, next.depth_texture, next.depth_srv, unused_uav, "depth")
         || !CreateTexture2D(device, width, height, DXGI_FORMAT_R8G8_UNORM, 1, true, next.working_texture, next.working_srv, next.working_uav, "working")
         || !CreateTexture2D(device, width, height, DXGI_FORMAT_R8G8_UNORM, 1, true, next.denoised_texture, next.denoised_srv, next.denoised_uav, "denoised")
         || !CreateTexture2D(device, width, height, DXGI_FORMAT_R16G16B16A16_FLOAT, 1, true, next.output_texture, next.output_srv, next.output_uav, "output"))
         return false;

      // One UAV per depth mip (the prefilter writes all of them)
      D3D11_UNORDERED_ACCESS_VIEW_DESC uav_desc = {};
      uav_desc.Format = DXGI_FORMAT_R32_FLOAT;
      uav_desc.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE2D;
      for (UINT mip = 0; mip < kDepthMips; mip++)
      {
         uav_desc.Texture2D.MipSlice = mip;
         const HRESULT hr = device->CreateUnorderedAccessView(next.depth_texture.get(), &uav_desc, next.depth_uavs[mip].put());
         if (FAILED(hr))
         {
            Fail(std::format("CreateUnorderedAccessView depth mip {} failed (HRESULT 0x{:08X}, {}x{})", mip, uint32_t(hr), width, height));
            return false;
         }
      }

      next.width = width;
      next.height = height;
      state = std::move(next);
      return true;
   }

   // The R32_FLOAT (plane 0) view of the scene depth, cached per resource. False if the depth can't be read that way (logged).
   inline bool PrepareRawDepth(ID3D11Device* device, State& state, ID3D11Resource* depth)
   {
      if (!depth)
      {
         Fail("no scene depth resource");
         return false;
      }
      if (state.raw_depth_source.get() == depth && state.raw_depth_srv)
         return true;
      const BatmanMotionVectors::CreatingOwnObjects creating_own_objects;
      ComPtr<ID3D11Texture2D> depth_texture;
      if (FAILED(depth->QueryInterface(IID_PPV_ARGS(depth_texture.put()))) || !depth_texture)
      {
         Fail("scene depth is not a 2D texture");
         return false;
      }
      D3D11_TEXTURE2D_DESC desc = {};
      depth_texture->GetDesc(&desc);
      if (desc.Format != DXGI_FORMAT_R32G8X24_TYPELESS && desc.Format != DXGI_FORMAT_D32_FLOAT_S8X24_UINT)
      {
         Fail(std::format("scene depth format {} not supported (expected R32G8X24 typeless or D32S8, {}x{}, samples {})", int(desc.Format), desc.Width, desc.Height, desc.SampleDesc.Count));
         return false;
      }
      const D3D11_SHADER_RESOURCE_VIEW_DESC srv_desc = {.Format = DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS, .ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D, .Texture2D = {.MostDetailedMip = 0, .MipLevels = 1}};
      ComPtr<ID3D11ShaderResourceView> srv;
      const HRESULT hr = device->CreateShaderResourceView(depth, &srv_desc, srv.put());
      if (FAILED(hr))
      {
         Fail(std::format("CreateShaderResourceView scene depth R32_FLOAT failed (HRESULT 0x{:08X}, depth format {}, {}x{})", uint32_t(hr), int(desc.Format), desc.Width, desc.Height));
         return false;
      }
      state.raw_depth_source = depth;
      state.raw_depth_srv = srv;
      return true;
   }

   // Runs the four passes into "state.output_texture". Binds and restores the compute and graphics state it changes.
   // "depth" is the scene's depth (of the output size), "constants" the cbuffer values. False before any change on failure (logged).
   inline bool Run(ID3D11Device* device, ID3D11DeviceContext* context, DeviceData& device_data, State& state, ID3D11Resource* depth, UINT width, UINT height, uint32_t quality, const Constants& constants)
   {
      if (!device || !context)
      {
         Fail("no device or context");
         return false;
      }
      if (width < kMinDimension || height < kMinDimension || quality > 3)
      {
         Fail(std::format("output size {}x{} or quality {} out of range", width, height, quality));
         return false;
      }

      auto find_cs = [&](const char* name) -> ID3D11ComputeShader*
      {
         const auto shader = device_data.native_compute_shaders.find(CompileTimeStringHash(name));
         if (shader == device_data.native_compute_shaders.end() || !shader->second)
         {
            Fail(std::format("native compute shader '{}' is missing ({} native compute shaders loaded)", name, device_data.native_compute_shaders.size()));
            return nullptr;
         }
         return shader->second.get();
      };
      ID3D11ComputeShader* const prefilter_cs = find_cs(kPrefilterName);
      ID3D11ComputeShader* const main_cs = find_cs(kMainNames[quality]);
      ID3D11ComputeShader* const denoise_fa0_cs = find_cs(kDenoiseFA0Name);
      ID3D11ComputeShader* const denoise_fa1_cs = find_cs(kDenoiseFA1Name);
      if (!prefilter_cs || !main_cs || !denoise_fa0_cs || !denoise_fa1_cs)
         return false;
      if (!device_data.sampler_state_point)
      {
         Fail("point sampler is null");
         return false;
      }

      if (!PrepareResources(device, state, width, height) || !PrepareRawDepth(device, state, depth))
         return false;

      {
         D3D11_MAPPED_SUBRESOURCE mapped = {};
         const HRESULT hr = context->Map(state.constant_buffer.get(), 0, D3D11_MAP_WRITE_DISCARD, 0, &mapped);
         if (FAILED(hr))
         {
            Fail(std::format("Map constants failed (HRESULT 0x{:08X})", uint32_t(hr)));
            return false;
         }
         std::memcpy(mapped.pData, &constants, sizeof(Constants));
         context->Unmap(state.constant_buffer.get(), 0);
      }

      DrawStateStack<DrawStateStackType::FullGraphics> graphics_state;
      DrawStateStack<DrawStateStackType::Compute> compute_state;
      graphics_state.Cache(context, device_data.uav_max_count);
      compute_state.Cache(context, device_data.uav_max_count);

      ID3D11Buffer* const cb = state.constant_buffer.get();
      ID3D11SamplerState* const sampler = device_data.sampler_state_point.get();
      ID3D11ShaderResourceView* const null_srv = nullptr;
      ID3D11UnorderedAccessView* const null_uav = nullptr;
      ID3D11UnorderedAccessView* null_uavs[kDepthMips] = {};

      context->OMSetRenderTargets(0, nullptr, nullptr);
      context->CSSetConstantBuffers(10, 1, &cb);
      context->CSSetSamplers(0, 1, &sampler);

      // 1. Prefilter: raw depth (t0) to the linear depth mips (u0..u4)
      {
         ID3D11ShaderResourceView* const srv = state.raw_depth_srv.get();
         ID3D11UnorderedAccessView* uavs[kDepthMips];
         for (UINT mip = 0; mip < kDepthMips; mip++)
            uavs[mip] = state.depth_uavs[mip].get();
         context->CSSetShaderResources(0, 1, &srv);
         context->CSSetUnorderedAccessViews(0, kDepthMips, uavs, nullptr);
         context->CSSetShader(prefilter_cs, nullptr, 0);
         context->Dispatch((width + 15) / 16, (height + 15) / 16, 1);
         context->CSSetUnorderedAccessViews(0, kDepthMips, null_uavs, nullptr);
         context->CSSetShaderResources(0, 1, &null_srv);
      }

      // 2. Main pass: depth mips (t0) to visibility + edges (u0)
      {
         ID3D11ShaderResourceView* const srv = state.depth_srv.get();
         ID3D11UnorderedAccessView* const uav = state.working_uav.get();
         context->CSSetShaderResources(0, 1, &srv);
         context->CSSetUnorderedAccessViews(0, 1, &uav, nullptr);
         context->CSSetShader(main_cs, nullptr, 0);
         context->Dispatch((width + 7) / 8, (height + 7) / 8, 1);
         context->CSSetUnorderedAccessViews(0, 1, &null_uav, nullptr);
         context->CSSetShaderResources(0, 1, &null_srv);
      }

      // 3. Denoise FA0: visibility (t0) to the intermediate (u0), 2 pixels per thread
      {
         ID3D11ShaderResourceView* const srv = state.working_srv.get();
         ID3D11UnorderedAccessView* const uav = state.denoised_uav.get();
         context->CSSetShaderResources(0, 1, &srv);
         context->CSSetUnorderedAccessViews(0, 1, &uav, nullptr);
         context->CSSetShader(denoise_fa0_cs, nullptr, 0);
         context->Dispatch((width / 2 + 7) / 8, (height + 7) / 8, 1);
         context->CSSetUnorderedAccessViews(0, 1, &null_uav, nullptr);
         context->CSSetShaderResources(0, 1, &null_srv);
      }

      // 4. Denoise FA1: intermediate (t0) to the final full resolution AO (u0)
      {
         ID3D11ShaderResourceView* const srv = state.denoised_srv.get();
         ID3D11UnorderedAccessView* const uav = state.output_uav.get();
         context->CSSetShaderResources(0, 1, &srv);
         context->CSSetUnorderedAccessViews(0, 1, &uav, nullptr);
         context->CSSetShader(denoise_fa1_cs, nullptr, 0);
         context->Dispatch((width / 2 + 7) / 8, (height + 7) / 8, 1);
         context->CSSetUnorderedAccessViews(0, 1, &null_uav, nullptr);
         context->CSSetShaderResources(0, 1, &null_srv);
      }

      compute_state.Restore(context, device_data.uav_max_count);
      graphics_state.Restore(context, device_data.uav_max_count);

      state.produced = true;
      state.width = width;
      state.height = height;
      return true;
   }
}
