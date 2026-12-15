; Vertex stage for air_metal_test --draw-resolve-yinvert. It emits the same four
; triangle-strip corners as the library's generated full-screen quad and forwards clip
; x/y as the coord varying. The fragment stage maps that varying into pixel coordinates,
; so this probe does not depend on the host rasterizer's fragment-position system value.

source_filename = "resolve_probe_vertex"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64-apple-ios16.5.0"

define <{ <4 x float>, <4 x float> }> @resolveProbeVertex(i32 %vertex_id) local_unnamed_addr {
  %low = and i32 %vertex_id, 1
  %highbit = and i32 %vertex_id, 2
  %hasx = icmp ne i32 %low, 0
  %hasy = icmp ne i32 %highbit, 0
  %x = select i1 %hasx, float 1.000000e+00, float -1.000000e+00
  %y = select i1 %hasy, float 1.000000e+00, float -1.000000e+00
  %p0 = insertelement <4 x float> undef, float %x, i32 0
  %p1 = insertelement <4 x float> %p0, float %y, i32 1
  %p2 = insertelement <4 x float> %p1, float 0.000000e+00, i32 2
  %p3 = insertelement <4 x float> %p2, float 1.000000e+00, i32 3
  %out0 = insertvalue <{ <4 x float>, <4 x float> }> undef, <4 x float> %p3, 0
  %out1 = insertvalue <{ <4 x float>, <4 x float> }> %out0, <4 x float> %p3, 1
  ret <{ <4 x float>, <4 x float> }> %out1
}

!air.version = !{!0}
!air.language_version = !{!1}
!air.vertex = !{!2}

!0 = !{i32 2, i32 5, i32 0}
!1 = !{!"Metal", i32 3, i32 0, i32 0}
!2 = !{ptr @resolveProbeVertex, !3, !6}
!3 = !{!4, !5}
!4 = !{!"air.position", !"air.arg_type_name", !"float4", !"air.arg_name", !"position"}
!5 = !{!"air.vertex_output", !"generated(5coordDv4_f)", !"air.arg_type_name", !"float4", !"air.arg_name", !"coord"}
!6 = !{!7}
!7 = !{i32 0, !"air.vertex_id", !"air.arg_type_name", !"uint", !"air.arg_name", !"vertex_id"}
