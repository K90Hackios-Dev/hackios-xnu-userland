; Vertex stage for air_metal_test --draw-windowspace. It emits the four corners of
; rectangle x=[8,48], y=[0,32] as Metal window coordinates, with w=2. Metal does not
; divide the position by w in this mode, so the x range stays [8,48]; an implementation
; that divides would instead draw x=[4,24]. In a normal clip-space draw every interior
; point is outside x=[-1,1], so the control draw is empty.

source_filename = "windowspace_vertex"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64-apple-ios16.5.0"

define <{ <4 x float> }> @windowspaceVertex(i16 %vertex_id) {
  %id = zext i16 %vertex_id to i32
  %low = and i32 %id, 1
  %highbit = and i32 %id, 2
  %hasx = icmp ne i32 %low, 0
  %hasy = icmp ne i32 %highbit, 0
  %x = select i1 %hasx, float 4.800000e+01, float 8.000000e+00
  %y = select i1 %hasy, float 3.200000e+01, float 0.000000e+00
  %v0 = insertelement <4 x float> undef, float %x, i32 0
  %v1 = insertelement <4 x float> %v0, float %y, i32 1
  %v2 = insertelement <4 x float> %v1, float 0.000000e+00, i32 2
  %v3 = insertelement <4 x float> %v2, float 2.000000e+00, i32 3
  %result = insertvalue <{ <4 x float> }> undef, <4 x float> %v3, 0
  ret <{ <4 x float> }> %result
}

!air.version = !{!0}
!air.language_version = !{!1}
!air.vertex = !{!2}

!0 = !{i32 2, i32 5, i32 0}
!1 = !{!"Metal", i32 2, i32 5, i32 0}
!2 = !{ptr @windowspaceVertex, !3, !5}
!3 = !{!4}
!4 = !{!"air.position"}
!5 = !{!6}
!6 = !{i32 0, !"air.vertex_id"}
