/* SPDX-License-Identifier: MIT */

#include <stdio.h>

#include "compiler/glsl_types.h"
#include "ir3.h"
#include "ir3_compiler.h"
#include "ir3_nir.h"
#include "ir3_shader.h"

static unsigned failures;

static void
check(const char *name, bool pass)
{
   printf("%s: %s\n", pass ? "PASS" : "FAIL", name);
   failures += !pass;
}

static struct ir3_shader_variant *
new_variant(struct ir3_compiler *compiler)
{
   struct ir3_shader_variant *v = rzalloc(NULL, struct ir3_shader_variant);
   v->compiler = compiler;
   v->type = MESA_SHADER_FRAGMENT;
   v->mergedregs = compiler->mergedregs;
   v->const_state = rzalloc(v, struct ir3_const_state);
   v->const_state->consts_ubo.idx = -1;
   v->const_state->driver_params_ubo.idx = -1;
   v->const_state->primitive_map_ubo.idx = -1;
   v->const_state->primitive_param_ubo.idx = -1;
   return v;
}

static void
test_uclz(struct ir3_compiler *compiler, bool uniform)
{
   const char *kind = uniform ? "uniform" : "varying";
   nir_builder b = nir_builder_init_simple_shader(
      MESA_SHADER_FRAGMENT, ir3_get_compiler_options(compiler), "uclz_%s", kind);
   nir_def *input;
   if (uniform) {
      input = nir_load_ubo(&b, 1, 32, nir_imm_int(&b, 0), nir_imm_int(&b, 0), .range = 4);
      b.shader->info.num_ubos = 1;
   } else {
      input = nir_load_input(&b, 1, 32, nir_imm_int(&b, 0),
         .base = 0, .dest_type = nir_type_uint32,
         .io_semantics = {.location = VARYING_SLOT_VAR0, .num_slots = 1});
      b.shader->num_inputs = 1;
   }

   nir_def *clz = nir_uclz(&b, input);
   nir_store_output(&b, nir_u2f32(&b, clz), nir_imm_int(&b, 0),
      .base = 0, .write_mask = 1, .src_type = nir_type_float32,
      .io_semantics = {.location = FRAG_RESULT_DATA0, .num_slots = 1});
   b.shader->num_outputs = 1;
   nir_shader_gather_info(b.shader, nir_shader_get_entrypoint(b.shader));
   nir_validate_shader(b.shader, "uclz regression input");

   struct ir3_shader_options options = {0};
   ir3_finalize_nir(compiler, &options.nir_options, b.shader);
   struct ir3_shader *shader = ir3_shader_from_nir(compiler, b.shader, &options);
   ir3_nir_post_finalize(shader);
   struct ir3_shader_variant *v = new_variant(compiler);
   v->shader = shader;
   v->shader_id = shader->id;
   v->name = ralloc_strdup(v, b.shader->info.name);
   v->const_state->num_app_ubos = uniform ? 1 : 0;

   int ret = ir3_compile_shader_nir(compiler, shader, v);
   check(kind, ret == 0);
   if (ret)
      goto out;

   unsigned clz_count = 0, sel_count = 0, immediate32 = 0;
   foreach_block (block, &v->ir->block_list) {
      foreach_instr (instr, &block->instr_list) {
         clz_count += instr->opc == OPC_CLZ_B;
         sel_count += instr->opc == OPC_SEL_B32;
         for (unsigned i = 0; i < instr->srcs_count; i++) {
            if ((instr->srcs[i]->flags & IR3_REG_IMMED) && instr->srcs[i]->uim_val == 32)
               immediate32++;
         }
      }
   }
   printf("uclz %s: clz=%u sel=%u immediate32=%u\n", kind, clz_count, sel_count, immediate32);
   check("uclz emits clz.b", clz_count >= 1);
   check("uclz keeps a zero-input select", sel_count >= 1);
   check("uclz zero-input select has immediate 32", immediate32 >= 1);

   void *binary = ir3_shader_assemble(v);
   check("uclz shader assembles", binary != NULL);
   if (binary)
      ir3_shader_disasm(v, binary, stdout);

out:
   ralloc_free(v);
   ir3_shader_destroy(shader);
}

int
main(void)
{
   glsl_type_singleton_init_or_ref();
   const struct fd_dev_id id = {.chip_id = 0xffff44050000};
   struct ir3_compiler *compiler = ir3_compiler_create(
      NULL, &id, fd_dev_info_raw(&id),
      &(struct ir3_compiler_options){.disable_cache = true});
   test_uclz(compiler, false);
   test_uclz(compiler, true);
   ir3_compiler_destroy(compiler);
   glsl_type_singleton_decref();
   printf("failures=%u\n", failures);
   return failures ? 1 : 0;
}
