#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The drop zone's progressive blur at the panel's top and bottom edges, one
// axis per pass (`DropZoneEdgeBlur`). A Gaussian whose σ follows the pixel's
// height in the list's visible frame: `sigma` from the edge to the bar's
// centre line, then easing to 0 by the line where the list begins, so there
// is no step anywhere and a card resting below that line is untouched. The
// layer is sampled as it is, premultiplied, and summed in float: colours and
// highlights keep their strength and nothing fades or darkens.
//
// bands: where the top band's full blur ends and where it is clear, and the
// same for the bottom, each from its edge; 0 and 0 for none. frame: the
// visible height, and the layer's top in the visible frame. axis: (1, 0) or
// (0, 1). saturation: what the strongest blur adds, 0 for none.
static float dropZoneBand(float inset, float full, float clear) {
  if (clear <= 0) {
    return 0;
  }
  float t = saturate((clear - inset) / max(clear - full, 0.001));
  return t * t * (3 - 2 * t);
}

[[ stitchable ]] half4 dropZoneEdgeBlur(
  float2 position, SwiftUI::Layer layer, float4 bands, float2 frame, float2 axis,
  float sigma, float step, float reach, float saturation
) {
  float y = frame.y + position.y;
  float e = max(dropZoneBand(y, bands.x, bands.y), dropZoneBand(frame.x - y, bands.z, bands.w));
  float s = sigma * e;
  if (s < 0.05) {
    return layer.sample(position);
  }

  float extent = reach * s;
  int taps = int(ceil(extent / step));
  float spacing = extent / float(taps);
  float falloff = -0.5 / (s * s);
  float4 sum = float4(0);
  float total = 0;
  for (int i = -taps; i <= taps; i++) {
    float d = float(i) * spacing;
    float w = exp(d * d * falloff);
    sum += float4(layer.sample(position + axis * d)) * w;
    total += w;
  }
  float4 color = sum / total;

  if (saturation > 0) {
    float luma = dot(color.rgb, float3(0.2126, 0.7152, 0.0722));
    color.rgb = mix(float3(luma), color.rgb, 1 + saturation * e);
    color.rgb = clamp(color.rgb, float3(0), float3(color.a));
  }
  return half4(color);
}
