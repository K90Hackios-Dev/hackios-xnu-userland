; A fragment shader with a dual-source output for air_metal_test --draw-blend-dual:
;
;     fragment float4 firstHalf(float4 pos [[position]],
;                               float2 texcoord [[user(texcoord)]],
;                               texture2d<float> tex [[texture(0)]],
;                               sampler smp [[sampler(0)]])
;
; written in AIR because Apple's metallibs in this tree have no fragment function with
; two outputs at the same colour index. The first output samples the same texture as
; texturedFragment2DFloat, so every ordinary blend row keeps the source colour its
; model expects -- including the eight-bit row. The second output is the constant
; probe_second in air_metal_test_blend.inc, which is enough because only the
; dual-source factor rows read it. llvm-as turns this file into the raw .bc module the
; test reads.

source_filename = "blendDualSource"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64-apple-ios16.5.0"

define <{ <4 x float>, <4 x float> }> @blendDualSource(<4 x float> %0, <2 x float> %1, ptr addrspace(1) readonly captures(none) %2, ptr addrspace(2) readonly captures(none) %3) local_unnamed_addr {
  %5 = call { <4 x float>, i8 } @air.sample_texture_2d.v4f32(ptr addrspace(1) readonly captures(none) %2, ptr addrspace(2) readonly captures(none) %3, <2 x float> %1, i1 true, <2 x i32> zeroinitializer, i1 false, float 0.000000e+00, float 0.000000e+00, i32 0)
  %6 = extractvalue { <4 x float>, i8 } %5, 0
  %7 = insertvalue <{ <4 x float>, <4 x float> }> undef, <4 x float> %6, 0
  %8 = insertvalue <{ <4 x float>, <4 x float> }> %7, <4 x float> <float 6.250000e-01, float 8.750000e-01, float 2.500000e-01, float 7.500000e-01>, 1
  ret <{ <4 x float>, <4 x float> }> %8
}

declare { <4 x float>, i8 } @air.sample_texture_2d.v4f32(ptr addrspace(1) readonly captures(none), ptr addrspace(2) readonly captures(none), <2 x float>, i1, <2 x i32>, i1, float, float, i32) local_unnamed_addr

!air.version = !{!0}
!air.language_version = !{!1}
!air.fragment = !{!2}

!0 = !{i32 2, i32 5, i32 0}
!1 = !{!"Metal", i32 3, i32 0, i32 0}
!2 = !{ptr @blendDualSource, !3, !6}
!3 = !{!4, !5}
!4 = !{!"air.render_target", i32 0, i32 0, !"air.arg_type_name", !"float4", !"air.arg_name", !"color0"}
!5 = !{!"air.render_target", i32 0, i32 1, !"air.arg_type_name", !"float4", !"air.arg_name", !"color1"}
!6 = !{!7, !8, !9, !10}
!7 = !{i32 0, !"air.position", !"air.center", !"air.no_perspective", !"air.arg_type_name", !"float4", !"air.arg_name", !"pos", !"air.arg_unused"}
!8 = !{i32 1, !"air.fragment_input", !"generated(8texcoordDv2_f)", !"air.center", !"air.perspective", !"air.arg_type_name", !"float2", !"air.arg_name", !"texcoord"}
!9 = !{i32 2, !"air.texture", !"air.location_index", i32 0, i32 1, !"air.sample", !"air.arg_type_name", !"texture2d<float, sample>", !"air.arg_name", !"tex"}
!10 = !{i32 3, !"air.sampler", !"air.location_index", i32 0, i32 1, !"air.arg_type_name", !"sampler", !"air.arg_name", !"smp"}
