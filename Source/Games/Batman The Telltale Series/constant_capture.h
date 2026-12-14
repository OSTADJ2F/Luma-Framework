#pragma once

// Motion vectors, stage a: the vertex shader constants of every scene draw, captured per frame and matched to the same draw of the last frame.
// Nothing rendered changes: the constant buffers are only copied (the game's writes are redirected into our staging memory and copied on to the real buffer at its Unmap).
// Development builds only (see "main.cpp").

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <mutex>
#include <unordered_map>
#include <utility>
#include <vector>

namespace ConstantCapture
{
   // The bloom prefilter pixel shader: the scene draws are the ones before it in the frame
   constexpr uint32_t kBloomPrefilterPixelShader = 0x82CC606A;
   // Constant buffers kept per draw (the vertex shader's slots 0..3)
   constexpr UINT kVertexSlots = 4;
   // A shadow not written for this many frames is dropped
   constexpr uint32_t kShadowPruneFrames = 300;

   // The "mv.*" counters (MCP): the last finished frame's values
   inline uint32_t g_cb_shadows_last_frame = 0; // buffers with shadow data (sampled at present)
   inline uint32_t g_records_last_frame = 0;    // scene draws recorded
   inline uint32_t g_prev_found_last_frame = 0; // draws with a record at the same occurrence index last frame
   inline uint32_t g_no_shadow_last_frame[kVertexSlots] = {}; // per slot: bound dynamic constant buffers without shadow data
   inline uint32_t g_cb_static_bound_last_frame = 0;          // bound non-dynamic constant buffers without shadow data
   inline uint32_t g_map_write_only_last_frame = 0;           // constant buffer maps with write_only (NO_OVERWRITE)
   inline uint32_t g_map_discard_last_frame = 0;              // constant buffer maps with write_discard

   // This frame's accumulators
   inline uint32_t g_records_frame = 0;
   inline uint32_t g_prev_found_frame = 0;
   inline uint32_t g_no_shadow_frame[kVertexSlots] = {};
   inline uint32_t g_cb_static_bound_frame = 0;
   inline uint32_t g_map_write_only_frame = 0;
   inline uint32_t g_map_discard_frame = 0;
   // XeGTAO (see "xegtao.h"): AO constant rewrites this frame / last frame (counted at the unmap, under g_shadows_mutex)
   inline uint32_t g_cb_rewrites_frame = 0;
   inline uint32_t g_cb_rewrites_last_frame = 0;
   // XeGTAO output size, and whether the lit scene should read it (enabled and produced at least once): set from the render thread once per frame
   inline std::atomic<bool> g_xegtao_rewrite_enabled = false;
   inline std::atomic<uint32_t> g_xegtao_output_width = 0;
   inline std::atomic<uint32_t> g_xegtao_output_height = 0;
   // The latest scene view constants with rows 5..7 (see "xegtao.h" ComputeView): row5, row6, row7 as 12 floats. Set by the recorded draws.
   inline float g_view_rows[12] = {};
   inline bool g_view_rows_valid = false;
   // Set by the bloom prefilter draw: the draws after it are not scene draws
   inline bool g_bloom_prefilter_seen = false;
   inline uint32_t g_frame = 0;

   // The last draw given to "OnDrawOrDispatch()": whether it was recorded (a scene draw), and its key and occurrence index
   inline bool g_last_recorded = false;
   inline uint64_t g_last_key = 0;
   inline size_t g_last_occurrence = 0;

   // A constant buffer's CPU copy. "bytes" is its last known contents (ByteWidth long); "staging" is the memory the game writes
   // while it is mapped (a pointer into it is handed to the game, the real mapped pointer is never read).
   struct Shadow
   {
      std::vector<uint8_t> bytes;
      std::vector<uint8_t> staging;
      void* mapped = nullptr; // the real mapped pointer while the game has the buffer mapped
      uint64_t mapped_offset = 0; // the mapped range: "staging" is its copy, at "bytes[mapped_offset...]"
      size_t mapped_length = 0;
      bool valid = false;     // "bytes" hold an upload (or a complete map cycle) since the entry was created
      uint32_t last_written = 0;
      uint32_t last_used = 0; // last frame a recorded draw bound it
   };
   inline std::mutex g_shadows_mutex;
   inline std::unordered_map<uint64_t, Shadow> g_shadows; // by raw ID3D11Buffer*

   // One bound vertex shader constant buffer slot of a draw
   struct Slot
   {
      uint64_t buffer = 0; // raw ID3D11Buffer*, 0 if the slot is empty
      uint32_t first_constant = 0;
      uint32_t num_constants = 0;
      std::vector<uint8_t> rows; // copy of the bound range (empty without shadow data)
   };
   struct Record
   {
      std::array<Slot, kVertexSlots> slots;
   };
   inline std::mutex g_records_mutex;
   inline std::unordered_map<uint64_t, std::vector<Record>> g_records;          // this frame, by key, in order of appearance
   inline std::unordered_map<uint64_t, std::vector<Record>> g_previous_records; // last frame

   // The buffer behind a resource handle if it is a constant buffer (nullptr otherwise)
   inline ID3D11Buffer* AsConstantBuffer(uint64_t handle, uint32_t& byte_width)
   {
      if (handle == 0)
         return nullptr;
      ID3D11Resource* const resource = reinterpret_cast<ID3D11Resource*>(uintptr_t(handle));
      D3D11_RESOURCE_DIMENSION dimension = D3D11_RESOURCE_DIMENSION_UNKNOWN;
      resource->GetType(&dimension);
      if (dimension != D3D11_RESOURCE_DIMENSION_BUFFER)
         return nullptr;
      ID3D11Buffer* const buffer = reinterpret_cast<ID3D11Buffer*>(resource);
      D3D11_BUFFER_DESC desc = {};
      buffer->GetDesc(&desc);
      if ((desc.BindFlags & D3D11_BIND_CONSTANT_BUFFER) == 0)
         return nullptr;
      byte_width = desc.ByteWidth;
      return buffer;
   }

   // The "map_buffer_region" event, before the game's Map returns: a write_discard or write_only (NO_OVERWRITE) map of a constant buffer is
   // redirected to a staging copy of the mapped range, seeded from the shadow (so the bytes the game leaves alone keep their value). The
   // real mapped pointer is only written at Unmap, never read. Discard maps are whole rewrites (offset 0); write_only maps can be ranges.
   inline void OnMapBufferRegion(reshade::api::device* /*device*/, reshade::api::resource resource, uint64_t offset, uint64_t size, reshade::api::map_access access, void** data)
   {
      if (!data || !*data)
         return;
      const bool discard = access == reshade::api::map_access::write_discard;
      const bool write_only = access == reshade::api::map_access::write_only;
      if (!discard && !write_only)
         return;
      if (discard && offset != 0)
         return;
      uint32_t byte_width = 0;
      if (!AsConstantBuffer(resource.handle, byte_width) || offset >= byte_width)
         return;
      const std::lock_guard lock(g_shadows_mutex);
      Shadow& shadow = g_shadows[resource.handle];
      if (shadow.bytes.size() != byte_width)
      {
         // A destroyed buffer's address can come back for another size: start over
         shadow.bytes.assign(byte_width, 0);
         shadow.valid = false;
      }
      if (shadow.mapped)
         return; // Not expected (a buffer can't be mapped twice): leave the game's pointer alone
      if (discard)
         g_map_discard_frame++;
      else
         g_map_write_only_frame++;
      // Discard maps are whole rewrites; write_only maps cover "size" bytes from "offset" (0 or the rest of the buffer if unknown)
      const uint64_t remaining = uint64_t(byte_width) - offset;
      const uint64_t length = discard || size == 0 ? (discard ? byte_width : remaining) : (std::min)(size, remaining);
      shadow.mapped_offset = offset;
      shadow.mapped_length = size_t(length);
      shadow.staging.assign(shadow.bytes.begin() + size_t(offset), shadow.bytes.begin() + size_t(offset + length));
      shadow.mapped = *data;
      *data = shadow.staging.data();
   }

   // XeGTAO (see "xegtao.h"): the lit scene's AO texel mapping. The game maps screen position to its AO texture with two rows of the
   // constants: R = (1/W, 1/H, 1/W, -1/H) and R+1 = (W/2, H/2, -1, -1), for the output size W,H (the game's AO is half size). Once our
   // full resolution AO replaces it, R+1.xy becomes (W, H). Works on the bytes about to be uploaded (the staging copy), 16 byte aligned rows.
   // Called under g_shadows_mutex. Returns the number of rows rewritten.
   inline uint32_t RewriteXeGTAOConstants(uint8_t* data, size_t size)
   {
      if (!g_xegtao_rewrite_enabled.load())
         return 0;
      const uint32_t width = g_xegtao_output_width.load();
      const uint32_t height = g_xegtao_output_height.load();
      if (width == 0 || height == 0 || !data)
         return 0;
      const float w = float(width);
      const float h = float(height);
      const float expected_r[4] = {1.f / w, 1.f / h, 1.f / w, -1.f / h};
      const float expected_r1[4] = {w / 2.f, h / 2.f, -1.f, -1.f};
      auto near_equal = [](float value, float expected) { return std::fabs(value - expected) <= 1e-6f * std::fabs(expected); };
      uint32_t rewrites = 0;
      for (size_t offset = 0; offset + 32 <= size; offset += 16)
      {
         float r[4];
         float r1[4];
         std::memcpy(r, data + offset, 16);
         std::memcpy(r1, data + offset + 16, 16);
         bool match = true;
         for (int i = 0; i < 4 && match; i++)
            match = near_equal(r[i], expected_r[i]);
         for (int i = 0; i < 4 && match; i++)
            match = near_equal(r1[i], expected_r1[i]);
         if (!match)
            continue;
         const float new_xy[2] = {w, h};
         std::memcpy(data + offset + 16, new_xy, sizeof(new_xy));
         rewrites++;
         offset += 16; // The pair is done
      }
      return rewrites;
   }

   // The "unmap_buffer_region" event, before the game's Unmap: the staging copy goes to the real mapping and to the shadow.
   inline void OnUnmapBufferRegion(reshade::api::device* /*device*/, reshade::api::resource resource)
   {
      const std::lock_guard lock(g_shadows_mutex);
      const auto it = g_shadows.find(resource.handle);
      if (it == g_shadows.end() || !it->second.mapped)
         return;
      Shadow& shadow = it->second;
      // XeGTAO: the AO texel mapping rows of the upload (see "RewriteXeGTAOConstants()"); the rewritten bytes go to the GPU and the shadow
      g_cb_rewrites_frame += RewriteXeGTAOConstants(shadow.staging.data(), shadow.mapped_length);
      std::memcpy(std::exchange(shadow.mapped, nullptr), shadow.staging.data(), shadow.mapped_length);
      std::memcpy(shadow.bytes.data() + shadow.mapped_offset, shadow.staging.data(), shadow.mapped_length);
      if (shadow.mapped_offset == 0 && shadow.mapped_length == shadow.bytes.size())
         shadow.valid = true; // A whole rewrite: the shadow is the game's view of the buffer
      shadow.last_written = g_frame;
   }

   // The "update_buffer_region" event (before an UpdateSubresource runs): the shadow takes the written range.
   // A partial update of a buffer with no known contents leaves it invalid.
   inline bool OnUpdateBufferRegion(reshade::api::device* /*device*/, const void* data, reshade::api::resource resource, uint64_t offset, uint64_t size)
   {
      if (!data)
         return false;
      uint32_t byte_width = 0;
      if (!AsConstantBuffer(resource.handle, byte_width))
         return false;
      const std::lock_guard lock(g_shadows_mutex);
      Shadow& shadow = g_shadows[resource.handle];
      if (shadow.bytes.size() != byte_width)
      {
         shadow.bytes.assign(byte_width, 0);
         shadow.valid = false;
      }
      if (shadow.mapped || offset >= byte_width)
         return false;
      const uint64_t copy_size = (std::min)(size, uint64_t(byte_width) - offset);
      std::memcpy(shadow.bytes.data() + offset, data, size_t(copy_size));
      shadow.valid = shadow.valid || (offset == 0 && copy_size == byte_width);
      shadow.last_written = g_frame;
      return false; // Not canceled: the update still runs
   }

   inline uint64_t HashCombine(uint64_t seed, uint64_t value)
   {
      return seed ^ (value + 0x9e3779b97f4a7c15ull + (seed << 6) + (seed >> 2));
   }

   // Called for every draw and dispatch ("OnDrawOrDispatch()"), before anything else there. Records the draws with a depth-stencil view
   // bound that come before the bloom prefilter. Doesn't change any state (the bindings are only queried).
   inline void OnDrawOrDispatch(ID3D11DeviceContext* native_device_context, reshade::api::shader_stage stages, const ShaderHashesList<OneShaderPerPipeline>& original_shader_hashes)
   {
      g_last_recorded = false;
      if (!native_device_context)
         return;
      if (original_shader_hashes.Contains(kBloomPrefilterPixelShader, reshade::api::shader_stage::pixel))
      {
         g_bloom_prefilter_seen = true;
         return;
      }
      if (g_bloom_prefilter_seen || (stages & reshade::api::shader_stage::vertex) == 0)
         return;

      ComPtr<ID3D11DepthStencilView> dsv;
      native_device_context->OMGetRenderTargets(0, nullptr, dsv.put());
      if (!dsv)
         return;

      ComPtr<ID3D11DeviceContext1> context_1;
      if (FAILED(native_device_context->QueryInterface(IID_PPV_ARGS(context_1.put()))))
         return;

      // Bound state, queried (each returned reference is released below)
      ID3D11Buffer* cb_buffers[kVertexSlots] = {};
      UINT cb_first_constant[kVertexSlots] = {};
      UINT cb_num_constants[kVertexSlots] = {};
      context_1->VSGetConstantBuffers1(0, kVertexSlots, cb_buffers, cb_first_constant, cb_num_constants);
      ID3D11Buffer* vertex_buffer = nullptr;
      UINT vertex_stride = 0;
      UINT vertex_offset = 0;
      native_device_context->IAGetVertexBuffers(0, 1, &vertex_buffer, &vertex_stride, &vertex_offset);
      ID3D11Buffer* index_buffer = nullptr;
      DXGI_FORMAT index_format = DXGI_FORMAT_UNKNOWN;
      UINT index_offset = 0;
      native_device_context->IAGetIndexBuffer(&index_buffer, &index_format, &index_offset);

      const uint32_t vertex_shader = original_shader_hashes.vertex_shaders[0];

      // Draw args are not passed to this callback: the key is the shaders and the vertex and index buffers with their offsets, and
      // draws that share it are told apart by their order in the frame.
      uint64_t key = HashCombine(vertex_shader, uint64_t(uintptr_t(vertex_buffer)));
      key = HashCombine(key, vertex_offset);
      key = HashCombine(key, uint64_t(uintptr_t(index_buffer)));
      key = HashCombine(key, index_offset);

      // Which constant buffer slots the vertex shader declares (Luma's reflection, read-only): only those count as "no shadow"
      // Only feeds the "mv.*" counters. Release builds don't keep Core's shader cache (all false there: the counters stay 0).
      bool declared[kVertexSlots] = {};
#if DEVELOPMENT
      {
         const std::shared_lock lock(s_mutex_shader_objects);
         const auto shader_it = shader_cache.find(vertex_shader);
         if (shader_it != shader_cache.end() && shader_it->second)
         {
            for (UINT i = 0; i < kVertexSlots; i++)
               declared[i] = shader_it->second->cbs[i];
         }
      }
#endif

      Record record;
      bool slot_no_shadow[kVertexSlots] = {}; // dynamic constant buffers the shader declares, bound without shadow data
      uint32_t static_bound = 0;              // non-dynamic ones (DEFAULT/IMMUTABLE) bound without shadow data
      {
         const std::lock_guard lock(g_shadows_mutex);
         for (UINT i = 0; i < kVertexSlots; i++)
         {
            Slot& slot = record.slots[i];
            slot.buffer = uint64_t(uintptr_t(cb_buffers[i]));
            slot.first_constant = cb_first_constant[i];
            slot.num_constants = cb_num_constants[i];
            if (!cb_buffers[i])
               continue;
            const auto shadow_it = g_shadows.find(slot.buffer);
            if (shadow_it != g_shadows.end())
               shadow_it->second.last_used = g_frame;
            if (shadow_it == g_shadows.end() || !shadow_it->second.valid)
            {
               if (declared[i])
               {
                  D3D11_BUFFER_DESC desc = {};
                  cb_buffers[i]->GetDesc(&desc);
                  if (desc.Usage == D3D11_USAGE_DYNAMIC)
                     slot_no_shadow[i] = true;
                  else
                     static_bound++;
               }
               continue;
            }
            const std::vector<uint8_t>& bytes = shadow_it->second.bytes;
            const size_t begin = (std::min)(size_t(cb_first_constant[i]) * 16, bytes.size());
            const size_t end = (std::min)(begin + size_t(cb_num_constants[i]) * 16, bytes.size());
            slot.rows.assign(bytes.data() + begin, bytes.data() + end);
         }
      }

      for (UINT i = 0; i < kVertexSlots; i++)
      {
         if (cb_buffers[i])
            cb_buffers[i]->Release();
      }
      if (vertex_buffer)
         vertex_buffer->Release();
      if (index_buffer)
         index_buffer->Release();

      // XeGTAO: the view constants of this draw (rows 5..7 of its vertex constant buffer), the latest valid ones are kept (see "xegtao.h")
      if (record.slots[0].rows.size() >= 8 * 16)
      {
         std::memcpy(g_view_rows, record.slots[0].rows.data() + 5 * 16, sizeof(g_view_rows));
         g_view_rows_valid = true;
      }

      {
         const std::lock_guard lock(g_records_mutex);
         std::vector<Record>& same_key = g_records[key];
         const size_t occurrence = same_key.size();
         const auto previous_it = g_previous_records.find(key);
         if (previous_it != g_previous_records.end() && previous_it->second.size() > occurrence)
            g_prev_found_frame++;
         same_key.push_back(std::move(record));
         g_records_frame++;
         g_last_recorded = true;
         g_last_key = key;
         g_last_occurrence = occurrence;
         for (UINT i = 0; i < kVertexSlots; i++)
         {
            if (slot_no_shadow[i])
               g_no_shadow_frame[i]++;
         }
         g_cb_static_bound_frame += static_bound;
      }
   }

   // The previous frame's record of the last draw, if it was recorded and last frame had one at the same occurrence (false otherwise)
   inline bool GetPreviousRecordOfLastDraw(Record* out)
   {
      if (!g_last_recorded)
         return false;
      const std::lock_guard lock(g_records_mutex);
      const auto it = g_previous_records.find(g_last_key);
      if (it == g_previous_records.end() || it->second.size() <= g_last_occurrence)
         return false;
      *out = it->second[g_last_occurrence];
      return true;
   }

   // The camera view projection of this frame: cb0 rows 0-3 of the scene draws as their vertex shader reads them (clip = x * row0 + y * row1 +
   // z * row2 + row3), "current" from this frame's records and "previous" from the same draw's record of the last frame. The draws don't say which
   // rows are their camera (group B draws use rows 12-15), so the 64 bytes most draws with a previous record have are taken (the camera is shared
   // by most of them). False if no draw has rows with a previous record.
   inline bool GetCameraViewProjections(float current[16], float previous[16])
   {
      constexpr size_t kBlockBytes = 64;
      // Current block -> the number of draws with it, and the previous block of the first of them
      std::map<std::vector<uint8_t>, std::pair<uint32_t, std::vector<uint8_t>>> blocks;
      {
         const std::lock_guard lock(g_records_mutex);
         for (const auto& [key, records] : g_records)
         {
            const auto previous_it = g_previous_records.find(key);
            if (previous_it == g_previous_records.end())
               continue;
            for (size_t i = 0; i < records.size() && i < previous_it->second.size(); i++)
            {
               const Slot& slot = records[i].slots[0];
               const Slot& previous_slot = previous_it->second[i].slots[0];
               if (slot.rows.size() < kBlockBytes || previous_slot.rows.size() < kBlockBytes)
                  continue;
               auto& entry = blocks[std::vector<uint8_t>(slot.rows.begin(), slot.rows.begin() + kBlockBytes)];
               if (entry.first++ == 0)
                  entry.second.assign(previous_slot.rows.begin(), previous_slot.rows.begin() + kBlockBytes);
            }
         }
      }
      const std::vector<uint8_t>* best_current = nullptr;
      const std::vector<uint8_t>* best_previous = nullptr;
      uint32_t best_count = 0;
      for (const auto& [block, entry] : blocks)
      {
         if (entry.first > best_count)
         {
            best_count = entry.first;
            best_current = &block;
            best_previous = &entry.second;
         }
      }
      if (!best_current)
         return false;
      std::memcpy(current, best_current->data(), kBlockBytes);
      std::memcpy(previous, best_previous->data(), kBlockBytes);
      return true;
   }

   // Once per frame ("OnPresent()"): this frame's records become the previous ones, shadows not written for a while are dropped.
   inline void OnPresent()
   {
      uint32_t shadows_with_data = 0;
      {
         const std::lock_guard lock(g_shadows_mutex);
         for (auto it = g_shadows.begin(); it != g_shadows.end();)
         {
            if (it->second.valid)
               shadows_with_data++;
            const uint32_t last_active = (std::max)(it->second.last_written, it->second.last_used);
            if (!it->second.mapped && g_frame - last_active > kShadowPruneFrames)
               it = g_shadows.erase(it);
            else
               ++it;
         }
      }
      {
         const std::lock_guard lock(g_records_mutex);
         g_previous_records = std::move(g_records);
         g_records.clear();
      }

      g_cb_shadows_last_frame = shadows_with_data;
      g_map_write_only_last_frame = g_map_write_only_frame;
      g_map_write_only_frame = 0;
      g_map_discard_last_frame = g_map_discard_frame;
      g_map_discard_frame = 0;
      g_cb_rewrites_last_frame = g_cb_rewrites_frame;
      g_cb_rewrites_frame = 0;
      g_cb_static_bound_last_frame = g_cb_static_bound_frame;
      g_cb_static_bound_frame = 0;
      for (UINT i = 0; i < kVertexSlots; i++)
      {
         g_no_shadow_last_frame[i] = g_no_shadow_frame[i];
         g_no_shadow_frame[i] = 0;
      }
      g_records_last_frame = g_records_frame;
      g_records_frame = 0;
      g_prev_found_last_frame = g_prev_found_frame;
      g_prev_found_frame = 0;
      g_bloom_prefilter_seen = false;
      g_frame++;
   }
}
