#include "../../third_party/apollo/cursor_patch/cursor_style.h"
#include "../../third_party/apollo/cursor_patch/cursor_style_state.h"
#include <cassert>

using namespace yuan::stream_cursor;

int main() {
  const area src{-4, 11, 32, 24, 5, 7};
  const auto normal = geometry(src, {});
  assert(normal.x == src.x && normal.y == src.y);
  assert(normal.width == src.width && normal.height == src.height);
  for (const int percent : {50, 75, 100, 135, 200}) {
    const auto r = geometry(src, {percent, 0});
    assert(r.x + r.hotspot_x == src.x + src.hotspot_x);
    assert(r.y + r.hotspot_y == src.y + src.hotspot_y);
    for (int x = 0; x < r.width; ++x) {
      assert(nearest(x, src.width, r.width) >= 0);
      assert(nearest(x, src.width, r.width) < src.width);
    }
  }
  const auto tiny = geometry({24, -8, 1, 1, 0, 0}, {50, 0});
  assert(tiny.width == 1 && tiny.height == 1);
  assert(tiny.x == 24 && tiny.y == -8);
  const auto invalid = geometry(src, {1000, 0});
  assert(invalid.width == src.width && invalid.x == src.x);
  assert(!valid({100, 0xff000000u}));
  assert(tint_pixel(0x80aabbccu, {100, 0x01123456u}, true) == 0x80123456u);
  assert(tint_pixel(0x00112233u, {100, 0x01123456u}, true) == 0x00112233u);
  assert(tint_pixel(0xff112233u, {100, 0x01123456u}, false) == 0xff112233u);
  assert(tint_pixel(0xff112233u, {100, 0x01000000u}, true) == 0xff000000u);
  assert(tint_pixel(0xff112233u, {}, true) == 0xff112233u);

  assert(raster_fits(pixel_kind::monochrome, 17, 5, 4, 40));
  assert(!raster_fits(pixel_kind::monochrome, 17, 5, 2, 40));
  assert(!raster_fits(pixel_kind::monochrome, 17, 5, 4, 39));
  assert(raster_fits(pixel_kind::color, 32, 24, 128, 3072));
  assert(!raster_fits(pixel_kind::color, 32, 24, 128, 3071));
  assert(!raster_fits(pixel_kind::color, 32, 24, 0, 0));
  style request;
  assert(parse("150", "0000FF", request));
  assert(request.percent == 150 && request.rgb == 0x010000ffu);
  assert(unpack(pack(request)).percent == 150 && unpack(pack(request)).rgb == request.rgb);
  assert(parse("200", "original", request) && request.rgb == 0);
  assert(!parse("0", "ffffff", request));
  assert(!parse("201", "ffffff", request));
  assert(!parse("100x", "ffffff", request));
  assert(!parse("100", "badbad!", request));
  assert(!parse("100", "", request));
  assert(active_duplication_backends == 0);
  {
    capture_support backend;
    assert(active_duplication_backends == 1);
  }
  assert(active_duplication_backends == 0);
  const style blue{150, 0x010000ffu};
  const std::uint32_t base = 0xff123456u;
  assert(composite(base, 0, pixel_kind::monochrome, true, false, blue) == base);
  assert(composite(base, 0, pixel_kind::monochrome, true, true, blue) == 0xffedcba9u);
  assert(composite(base, 0, pixel_kind::monochrome, false, false, blue) == 0xff0000ffu);
  assert(composite(base, 0xff00ffffu, pixel_kind::masked_color, false, false, blue) == 0xff12cba9u);
  assert(composite(base, 0, pixel_kind::color, false, false, blue) == base);
  assert(composite(0xff000000u, 0x80ffffffu, pixel_kind::color, false, false, blue) == 0xff000080u);
}
