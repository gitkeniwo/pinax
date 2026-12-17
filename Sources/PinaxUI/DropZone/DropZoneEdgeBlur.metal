#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The drop zone's progressive blur at the panel's top and bottom edges, one
// axis per pass (`DropZoneEdgeBlur`). A Gaussian whose σ follows the pixel's
// height in the list's visible frame: `sigma` at the edge, easing to 0 at
// the band's inner end, so there is no step anywhere. The layer is sampled
// as it is, premultiplied, and summed in float: colours and highlights keep
// their strength and nothing fades or darkens.
//
// edges: the top band, the bottom band, the visible height, and the layer's
// top in the visible frame. axis: (1, 0) or (0, 1). saturation: what the
// strongest blur adds, 0 for none.
[[ stitchable ]] half4 dropZoneEdgeBlur(
  float2 position, SwiftUI::Layer layer, float4 edges, float2 axis, float sigma,
  float step, float reach, float saturation
) {
  float y = edges.w + position.y;
  float t = 0;
  if (edges.x > 0) {
    t = max(t, saturate((edges.x - y) / edges.x));
  }
  if (edges.y > 0) {
    t = max(t, saturate((y - (edges.z - edges.y)) / edges.y));
  }
  // Eased in, so the blur builds slowly from the clear middle.
  float s = sigma * t * t;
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
    color.rgb = mix(float3(luma), color.rgb, 1 + saturation * t * t);
    color.rgb = clamp(color.rgb, float3(0), float3(color.a));
  }
  return half4(color);
}
