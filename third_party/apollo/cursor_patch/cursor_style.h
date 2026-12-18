#pragma once

#include <algorithm>
#include <cstddef>
#include <cstdint>

namespace yuan::stream_cursor {
  constexpr int default_scale = 100;
  constexpr int min_scale = 50;
  constexpr int max_scale = 200;
  constexpr int max_source_dimension = 512;

  // rgb == 0 leaves the original colors alone; the high byte is a tint flag.
  struct style {
    int percent = default_scale;
    std::uint32_t rgb = 0;
  };

  constexpr bool valid(style s) {
    return s.percent >= min_scale && s.percent <= max_scale
        && (s.rgb == 0 || (s.rgb & 0xff000000u) == 0x01000000u);
  }

  struct area {
    int x;
    int y;
    int width;
    int height;
    int hotspot_x;
    int hotspot_y;
  };

  constexpr int scaled(int value, int percent) {
    return (value * percent + 50) / 100;
  }

  // The drawing rectangle moves, not the input position. Keep the original
  // hotspot at (x + hotspot_x, y + hotspot_y), including for negative origins.
  constexpr area geometry(area source, style s) {
    if (!valid(s) || source.width < 1 || source.height < 1 ||
        source.width > max_source_dimension || source.height > max_source_dimension) {
      return source;
    }
    const int width = std::max(1, scaled(source.width, s.percent));
    const int height = std::max(1, scaled(source.height, s.percent));
    const int hx = std::clamp(scaled(source.hotspot_x, s.percent), 0, width - 1);
    const int hy = std::clamp(scaled(source.hotspot_y, s.percent), 0, height - 1);
    return {source.x + source.hotspot_x - hx, source.y + source.hotspot_y - hy,
            width, height, hx, hy};
  }

  constexpr int nearest(int coordinate, int source_size, int result_size) {
    return ((2 * coordinate + 1) * source_size) / (2 * result_size);
  }

  // BGRA pixel; transparent pixels and XOR/inversion layers keep original data.
  constexpr std::uint32_t tint_pixel(std::uint32_t bgra, style s, bool alpha_layer) {
    if (!valid(s) || !alpha_layer || s.rgb == 0 || (bgra >> 24) == 0) {
      return bgra;
    }
    return (bgra & 0xff000000u) | (s.rgb & 0x00ffffffu);
  }

  enum class pixel_kind { color, masked_color, monochrome };

  // Raster layout for the DXGI pointer shape. The monochrome planes are
  // bit-packed and stored one after another, each with logical height rows.
  constexpr bool raster_fits(pixel_kind kind, int width, int height,
                             std::size_t pitch, std::size_t bytes) {
    if (width < 1 || height < 1 || width > max_source_dimension ||
        height > max_source_dimension || pitch == 0) return false;
    const auto min_pitch = static_cast<std::size_t>(
        kind == pixel_kind::monochrome ? (width + 7) / 8 : width * 4);
    const auto rows = static_cast<std::size_t>(
        kind == pixel_kind::monochrome ? height * 2 : height);
    return pitch >= min_pitch && pitch <= bytes / rows;
  }

  // Composites a single captured pointer pixel into the outgoing frame only.
  // Monochrome XOR/invert pixels must retain the native invert operation.
  inline std::uint32_t composite(std::uint32_t frame, std::uint32_t pointer,
                                 pixel_kind kind, bool and_bit, bool xor_bit,
                                 style s) {
    if (kind == pixel_kind::monochrome) {
      if (and_bit) return xor_bit ? frame ^ 0x00ffffffu : frame;
      return (frame & 0xff000000u) |
             (tint_pixel(xor_bit ? 0xffffffffu : 0xff000000u, s, true) & 0x00ffffffu);
    }
    if (kind == pixel_kind::masked_color) {
      if ((pointer & 0xff000000u) != 0) return frame ^ (pointer & 0x00ffffffu);
      return (frame & 0xff000000u) |
             (tint_pixel(pointer | 0xff000000u, s, true) & 0x00ffffffu);
    }
    const unsigned alpha = pointer >> 24;
    pointer = tint_pixel(pointer, s, true);
    std::uint32_t result = frame & 0xff000000u;
    for (int shift = 0; shift < 24; shift += 8) {
      const unsigned base = (frame >> shift) & 255u;
      const unsigned over = (pointer >> shift) & 255u;
      result |= ((base * (255 - alpha) + over * alpha + 127) / 255) << shift;
    }
    return result;
  }
}
