#pragma once

#include "cursor_style.h"
#include <atomic>
#include <charconv>
#include <string_view>

namespace yuan::stream_cursor {
  inline bool parse(std::string_view percent, std::string_view color, style &out) {
    if (percent.empty() || percent.size() > 3 || color.empty()) return false;
    int scale = 0;
    const auto n = std::from_chars(percent.data(), percent.data() + percent.size(), scale);
    if (n.ec != std::errc{} || n.ptr != percent.data() + percent.size()) return false;
    std::uint32_t rgb = 0;
    if (color != "original") {
      if (color.size() != 6) return false;
      const auto c = std::from_chars(color.data(), color.data() + color.size(), rgb, 16);
      if (c.ec != std::errc{} || c.ptr != color.data() + color.size()) return false;
      rgb |= 0x01000000u;
    }
    const style candidate{scale, rgb};
    if (!valid(candidate)) return false;
    out = candidate;
    return true;
  }


  // 24 tint bits plus the tint flag need 25 bits. The scale takes 8 more bits;
  // pack into 64 to publish one coherent setting to the capture thread.
  constexpr std::uint64_t pack(style s) {
    return (static_cast<std::uint64_t>(s.rgb) << 8)
        | static_cast<unsigned>(s.percent - min_scale);
  }

  constexpr style unpack(std::uint64_t value) {
    return {static_cast<int>(value & 0xffu) + min_scale,
            static_cast<std::uint32_t>(value >> 8)};
  }

  inline std::atomic<std::uint64_t> current{pack({})};
  inline std::atomic<int> active_duplication_backends{0};
  inline std::atomic<bool> enabled{false};

  inline void reset() {
    current.store(pack({}));
  }

  struct capture_support {
    capture_support() { active_duplication_backends.fetch_add(1); }
    capture_support(const capture_support &) = delete;
    capture_support &operator=(const capture_support &) = delete;
    ~capture_support() { active_duplication_backends.fetch_sub(1); }
  };
}
