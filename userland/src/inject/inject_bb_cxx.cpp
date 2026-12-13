/*
 * libannibale-bb.dylib 的 C++ 部分：CarrierBundleUtilities 两个入口的 interpose。
 *
 * dictAfterMergingPlistsAtPath 返回带非平凡析构（CFRelease）的共享字典包装，arm64e 调用约定把输出槽放在 x8（间接 sret），C 语言签名表达不了这一形态，故 wrapper 面向同一形态写成 C++ 函数。wrapper 只转发指针，不构造基础字符串对象，以 -fno-exceptions -fno-rtti 编译时不引入 libc++ 依赖。
 *
 * VerifyCarrierBundleSignature 两个入口只做线程局部作用域计数：计数非零期间，inject_bb.c 的 IMSConfig 补丁整体跳过，保证盘上运营商包的签名核对读取原值（补丁发生在合并之后的结果字典上）。
 */
#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

extern "C" {
CFTypeRef bb_patch_ims_config_plist(CFTypeRef plist, const char *src);
void bb_verify_enter(void);
void bb_verify_leave(void);
void bb_say(const char *format, ...);
void bb_try_land_scalars(void);
}

static bool
bb_entry_gate(int *counter)
{
	return __atomic_add_fetch(counter, 1, __ATOMIC_RELAXED) <= 16;
}

struct bb_verify_scope {
	bb_verify_scope() noexcept { bb_verify_enter(); }
	~bb_verify_scope() noexcept { bb_verify_leave(); }
	bb_verify_scope(const bb_verify_scope &) = delete;
	bb_verify_scope &operator=(const bb_verify_scope &) = delete;
};

struct bb_shared_dict {
	CFDictionaryRef p;

	bb_shared_dict() noexcept : p(nullptr) {}
	explicit bb_shared_dict(CFDictionaryRef r) noexcept : p(r) {}
	bb_shared_dict(bb_shared_dict &&other) noexcept : p(other.p)
	{
		other.p = nullptr;
	}
	~bb_shared_dict() noexcept
	{
		if (p != nullptr) {
			CFRelease(p);
			p = nullptr;
		}
	}
	bb_shared_dict(const bb_shared_dict &) = delete;
	bb_shared_dict &operator=(const bb_shared_dict &) = delete;
};

extern bb_shared_dict orig_dictAfterMergingPlistsAtPath(const void *path, const void *files)
    __asm__("__Z28dictAfterMergingPlistsAtPathRKNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEERKNS_6vectorIS5_NS3_IS5_EEEE");

extern bool orig_VerifyCarrierBundleSignature(const void *path, uint64_t sig_type, uint64_t key_type)
    __asm__("__Z28VerifyCarrierBundleSignatureRKNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEE15CBSignatureType16SignatureKeyType");

extern bool orig_VerifyCarrierBundleSignatureForType(const void *path, uint64_t sig_type)
    __asm__("__Z35VerifyCarrierBundleSignatureForTypeRKNSt3__112basic_stringIcNS_11char_traitsIcEENS_9allocatorIcEEEE15CBSignatureType");

static const char *
bb_std_string_cstr(const void *p)
{
	if (p == nullptr)
		return "<null>";
	const unsigned char *b = (const unsigned char *)p;
	if ((b[23] & 0x80u) != 0u) {
		const char *ptr = *(const char *const *)b;
		return ptr != nullptr ? ptr : "<null-long>";
	}
	return (const char *)b;
}

__attribute__((used)) static bb_shared_dict
bb_dict_after_merging(const void *path, const void *files)
{
	static int entry_count;

	if (bb_entry_gate(&entry_count))
		bb_say("annibale: bb: dictAfterMergingPlistsAtPath path=%s files=%p\n", bb_std_string_cstr(path), files);
	bb_try_land_scalars();
	bb_shared_dict res = orig_dictAfterMergingPlistsAtPath(path, files);
	if (res.p != nullptr) {
		res.p = (CFDictionaryRef)bb_patch_ims_config_plist(res.p, "dictAfterMergingPlistsAtPath");
	}
	return res;
}

__attribute__((used)) static bool
bb_verify_signature(const void *path, uint64_t sig_type, uint64_t key_type)
{
	static int entry_count;

	bb_try_land_scalars();
	bb_verify_scope guard;
	bool ok = orig_VerifyCarrierBundleSignature(path, sig_type, key_type);
	if (bb_entry_gate(&entry_count))
		bb_say("annibale: bb: VerifyCarrierBundleSignature path=%s sig=%llu key=%llu -> %d\n", bb_std_string_cstr(path), (unsigned long long)sig_type, (unsigned long long)key_type, ok ? 1 : 0);
	return ok;
}

__attribute__((used)) static bool
bb_verify_signature_for_type(const void *path, uint64_t sig_type)
{
	static int entry_count;

	bb_try_land_scalars();
	bb_verify_scope guard;
	bool ok = orig_VerifyCarrierBundleSignatureForType(path, sig_type);
	if (bb_entry_gate(&entry_count))
		bb_say("annibale: bb: VerifyCarrierBundleSignatureForType path=%s sig=%llu -> %d\n", bb_std_string_cstr(path), (unsigned long long)sig_type, ok ? 1 : 0);
	return ok;
}

#ifndef ANNIBALE_BB_NO_INTERPOSE
__attribute__((used))
static const struct {
	const void *replacement;
	const void *replacee;
} _interpose_dictAfterMergingPlistsAtPath __attribute__((section("__DATA,__interpose"))) = {
	(const void *)(uintptr_t)&bb_dict_after_merging,
	(const void *)(uintptr_t)&orig_dictAfterMergingPlistsAtPath,
};

__attribute__((used))
static const struct {
	const void *replacement;
	const void *replacee;
} _interpose_VerifyCarrierBundleSignature __attribute__((section("__DATA,__interpose"))) = {
	(const void *)(uintptr_t)&bb_verify_signature,
	(const void *)(uintptr_t)&orig_VerifyCarrierBundleSignature,
};

__attribute__((used))
static const struct {
	const void *replacement;
	const void *replacee;
} _interpose_VerifyCarrierBundleSignatureForType __attribute__((section("__DATA,__interpose"))) = {
	(const void *)(uintptr_t)&bb_verify_signature_for_type,
	(const void *)(uintptr_t)&orig_VerifyCarrierBundleSignatureForType,
};
#endif /* ANNIBALE_BB_NO_INTERPOSE: isolation build leaves the section empty, wrappers stay via used */
