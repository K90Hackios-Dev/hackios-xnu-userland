#!/usr/bin/env python3
"""Host regression for Metal texture-type binding decisions in air_metal_bind.inc.

The extracted production helpers are compiled with lightweight type stubs and checked
against the native matrix measured on macOS: arrays cross inside the 1D, 2D and cube
families, cross-family sampled bindings use a zero texture, and multisample reads accept
the 2D-shaped bindings in one direction only. Static checks then verify that the draw
binding path uses that decision instead of only validating it.
"""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
AIR = ROOT / "air"
BIND = AIR / "air_metal_bind.inc"
SHAPE = AIR / "air_metal_texture_shape.inc"


def cut_func(text, marker):
    start = text.index(marker)
    opening = text.index("{", start)
    depth = 0
    for pos in range(opening, len(text)):
        if text[pos] == "{":
            depth += 1
        elif text[pos] == "}":
            depth -= 1
            if depth == 0:
                return text[start:pos + 1]
    raise ValueError(marker)


HARNESS = r"""
#include <stdbool.h>
#include <stdio.h>

enum glsl_sampler_dim {
   GLSL_SAMPLER_DIM_1D,
   GLSL_SAMPLER_DIM_2D,
   GLSL_SAMPLER_DIM_3D,
   GLSL_SAMPLER_DIM_CUBE,
   GLSL_SAMPLER_DIM_MS,
   GLSL_SAMPLER_DIM_BUF,
};

enum {
   RWA_TYPE_1D = 0, RWA_TYPE_1D_ARRAY = 1,
   RWA_TYPE_2D = 2, RWA_TYPE_2D_ARRAY = 3, RWA_TYPE_2D_MULTISAMPLE = 4,
   RWA_TYPE_CUBE = 5, RWA_TYPE_CUBE_ARRAY = 6,
   RWA_TYPE_3D = 7, RWA_TYPE_2D_MULTISAMPLE_ARRAY = 8, RWA_TYPE_TEXTURE_BUFFER = 9,
};

struct rwa_texture_shape { unsigned type; };
struct rwa_texture { struct rwa_texture_shape shape; };
struct rwa_slot {
   bool shape_known;
   enum glsl_sampler_dim dim;
   bool is_array;
};

@METAL_TYPE@

@SHAPE_BLOCK@

static unsigned checks, failures;

static void
one(enum glsl_sampler_dim dim, bool is_array, unsigned bound,
    enum rwa_texture_shape_match expected, const char *label)
{
   struct rwa_texture texture = { .shape = { .type = bound } };
   struct rwa_slot slot = { .shape_known = true, .dim = dim, .is_array = is_array };
   enum rwa_texture_shape_match got = texture_shape_match(&texture, &slot);

   checks++;
   if (got != expected) {
      printf("FAIL %s: bound type %u gave %d, expected %d\n", label, bound,
             (int)got, (int)expected);
      failures++;
   }
}

int
main(void)
{
   static const struct {
      enum glsl_sampler_dim dim;
      bool array;
      unsigned type;
      const char *name;
   } decls[] = {
      { GLSL_SAMPLER_DIM_1D, false, RWA_TYPE_1D, "texture1d" },
      { GLSL_SAMPLER_DIM_1D, true, RWA_TYPE_1D_ARRAY, "texture1d_array" },
      { GLSL_SAMPLER_DIM_2D, false, RWA_TYPE_2D, "texture2d" },
      { GLSL_SAMPLER_DIM_2D, true, RWA_TYPE_2D_ARRAY, "texture2d_array" },
      { GLSL_SAMPLER_DIM_CUBE, false, RWA_TYPE_CUBE, "texturecube" },
      { GLSL_SAMPLER_DIM_CUBE, true, RWA_TYPE_CUBE_ARRAY, "texturecube_array" },
      { GLSL_SAMPLER_DIM_3D, false, RWA_TYPE_3D, "texture3d" },
   };
   static const unsigned types[] = {
      RWA_TYPE_1D, RWA_TYPE_1D_ARRAY, RWA_TYPE_2D, RWA_TYPE_2D_ARRAY,
      RWA_TYPE_CUBE, RWA_TYPE_CUBE_ARRAY, RWA_TYPE_3D,
   };
   static const unsigned families[] = { 1, 1, 2, 2, 3, 3, 0 };

   for (unsigned d = 0; d < sizeof(decls) / sizeof(decls[0]); d++) {
      for (unsigned b = 0; b < sizeof(types) / sizeof(types[0]); b++) {
         enum rwa_texture_shape_match expected = RWA_TEXTURE_SHAPE_ZERO;
         if (decls[d].type == types[b])
            expected = RWA_TEXTURE_SHAPE_EXACT;
         else if (families[d] && families[d] == families[b])
            expected = RWA_TEXTURE_SHAPE_COMPATIBLE;
         one(decls[d].dim, decls[d].array, types[b], expected, decls[d].name);
      }
   }

   /* The Genshin case and the asymmetric multisample rules measured on macOS. */
   one(GLSL_SAMPLER_DIM_CUBE, false, RWA_TYPE_2D, RWA_TEXTURE_SHAPE_ZERO,
       "texturecube bound 2d");
   one(GLSL_SAMPLER_DIM_MS, false, RWA_TYPE_2D_MULTISAMPLE, RWA_TEXTURE_SHAPE_EXACT,
       "texture2d_ms bound ms");
   one(GLSL_SAMPLER_DIM_MS, false, RWA_TYPE_2D_MULTISAMPLE_ARRAY, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms bound ms array");
   one(GLSL_SAMPLER_DIM_MS, false, RWA_TYPE_2D, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms bound 2d");
   one(GLSL_SAMPLER_DIM_MS, false, RWA_TYPE_2D_ARRAY, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms bound 2darray");
   one(GLSL_SAMPLER_DIM_MS, true, RWA_TYPE_2D_MULTISAMPLE_ARRAY, RWA_TEXTURE_SHAPE_EXACT,
       "texture2d_ms_array bound ms array");
   one(GLSL_SAMPLER_DIM_MS, true, RWA_TYPE_2D_MULTISAMPLE, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms_array bound ms");
   one(GLSL_SAMPLER_DIM_MS, true, RWA_TYPE_2D, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms_array bound 2d");
   one(GLSL_SAMPLER_DIM_MS, true, RWA_TYPE_2D_ARRAY, RWA_TEXTURE_SHAPE_COMPATIBLE,
       "texture2d_ms_array bound 2darray");
   one(GLSL_SAMPLER_DIM_2D, false, RWA_TYPE_2D_MULTISAMPLE, RWA_TEXTURE_SHAPE_ZERO,
       "texture2d bound ms");
   one(GLSL_SAMPLER_DIM_2D, true, RWA_TYPE_2D_MULTISAMPLE_ARRAY, RWA_TEXTURE_SHAPE_ZERO,
       "texture2d_array bound ms array");
   one(GLSL_SAMPLER_DIM_MS, false, RWA_TYPE_CUBE, RWA_TEXTURE_SHAPE_ZERO,
       "texture2d_ms bound cube");
   one(GLSL_SAMPLER_DIM_MS, true, RWA_TYPE_3D, RWA_TEXTURE_SHAPE_ZERO,
       "texture2d_ms_array bound 3d");
   one(GLSL_SAMPLER_DIM_BUF, false, RWA_TYPE_TEXTURE_BUFFER, RWA_TEXTURE_SHAPE_UNSUPPORTED,
       "texture_buffer bound texture buffer");

   struct rwa_texture texture = { .shape = { .type = RWA_TYPE_2D } };
   struct rwa_slot unknown = { .shape_known = false, .dim = GLSL_SAMPLER_DIM_CUBE };
   checks++;
   if (texture_shape_match(&texture, &unknown) != RWA_TEXTURE_SHAPE_EXACT) {
      printf("FAIL computed binding did not keep the original texture\n");
      failures++;
   }

   printf("texture-shape matrix: %u checks, %u failures\n", checks, failures);
   return failures ? 1 : 0;
}
"""


def shape_block(text):
    start = text.index("/* The native result of comparing two MTLTextureType numbers.")
    end = text.index("static struct rwa_texture *\nnull_texture_for_type", start)
    return text[start:end]


def static_contracts(text, shape_text):
    fit = text.index("texture_fits(const struct rwa_texture *t")
    zero = text.index("if (match == RWA_TEXTURE_SHAPE_ZERO)\n      return true;", fit)
    element = text.index("enum pipe_format sampled", fit)
    assert zero < element, "zero-texture bindings must bypass validation of the original texture"
    assert "s->shadow && !format_is_depth_stencil" not in text, \
        "colour textures under depth2d must follow the native texel result"
    assert "stored && match != RWA_TEXTURE_SHAPE_EXACT" in text, \
        "written textures must keep exact-type validation"
    assert "texture_shape_match(t, &slots[r->index]) == RWA_TEXTURE_SHAPE_ZERO" in text, \
        "bind_stage does not consult the shape decision"
    assert "t = null_texture_for_type(device, zero_type, why, why_size);" in text, \
        "bind_stage does not substitute the zero texture"
    assert "rwa_texture_set_swizzle(zero, 0, 0, 0, 0);" in shape_text, \
        "zero-texture views do not force constant-zero components"

    private = (AIR / "air_metal_resource_private.h").read_text()
    assert "null_textures[10]" in private, "device has no zero-texture cache"
    metal = (AIR / "air_metal.c").read_text()
    close = metal.index("rwa_device_close(struct rwa_device *device)")
    assert "rwa_texture_destroy(device->null_textures[i]);" in metal[close:], \
        "zero textures are not released at device close"
    print("static wiring contracts: PASS")


def main():
    text = BIND.read_text()
    shape_text = SHAPE.read_text()
    source = HARNESS.replace("@METAL_TYPE@", cut_func(shape_text, "static bool\nmetal_texture_type"))
    source = source.replace("@SHAPE_BLOCK@", shape_block(shape_text))
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "texture-type-bind"
        src = Path(tmp) / "texture-type-bind.c"
        src.write_text(source)
        base = ["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", str(src), "-o", str(exe)]
        sanitizers = ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
        result = subprocess.run(base + sanitizers, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0:
            result = subprocess.run(base, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True)
        if result.returncode != 0:
            print(result.stdout)
            raise SystemExit("texture-type harness did not compile")
        result = subprocess.run([str(exe)], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True)
        print(result.stdout, end="")
        if result.returncode != 0:
            raise SystemExit(result.returncode)
    static_contracts(text, shape_text)
    print("test-air-texture-type-bind: PASS")


if __name__ == "__main__":
    main()
