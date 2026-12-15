; Fragment stage for air_metal_test --draw-resolve-yinvert. The coord varying arrives
; as clip x/y interpolated across the 4x4 attachment. Mapping it from [-1,1] into [0,4]
; gives the pixel coordinate plus a half-pixel centre, exactly representable in float32.

source_filename = "resolve_probe_fragment"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64-apple-ios16.5.0"

define <4 x float> @resolveProbeFragment(<4 x float> %position, <4 x float> %coord) local_unnamed_addr {
  %cx = extractelement <4 x float> %coord, i32 0
  %cy = extractelement <4 x float> %coord, i32 1
  %x1 = fadd float %cx, 1.000000e+00
  %y1 = fadd float %cy, 1.000000e+00
  %x2 = fmul float %x1, 2.000000e+00
  %y2 = fmul float %y1, 2.000000e+00
  %v0 = insertelement <4 x float> undef, float %x2, i32 0
  %v1 = insertelement <4 x float> %v0, float %y2, i32 1
  %v2 = insertelement <4 x float> %v1, float 0.000000e+00, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.000000e+00, i32 3
  ret <4 x float> %v3
}

!air.version = !{!0}
!air.language_version = !{!1}
!air.fragment = !{!2}

!0 = !{i32 2, i32 5, i32 0}
!1 = !{!"Metal", i32 3, i32 0, i32 0}
!2 = !{ptr @resolveProbeFragment, !3, !5}
!3 = !{!4}
!4 = !{!"air.render_target", i32 0, i32 0, !"air.arg_type_name", !"float4", !"air.arg_name", !"out"}
!5 = !{!6, !7}
!6 = !{i32 0, !"air.position", !"air.center", !"air.no_perspective", !"air.arg_type_name", !"float4", !"air.arg_name", !"position", !"air.arg_unused"}
!7 = !{i32 1, !"air.fragment_input", !"generated(5coordDv4_f)", !"air.center", !"air.perspective", !"air.arg_type_name", !"float4", !"air.arg_name", !"coord"}
