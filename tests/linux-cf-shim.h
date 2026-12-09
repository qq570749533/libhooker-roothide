/* Linux-only test shim (scripts/test-config-policy.sh): swift-corelibs CoreFoundation
 * builds CFSTR literals against the Swift runtime constant-string class. */
/* Linux host shim: swift-corelibs CoreFoundation with Swift-runtime constant strings. */
#include <CoreFoundation/CoreFoundation.h>
#undef CFSTR
extern void *$s10Foundation19_NSCFConstantStringCN[];
struct LHShimConstStr { struct { uintptr_t isa; uintptr_t rc; uint64_t info; } base; const uint8_t *ptr; uint32_t length; };
#define CFSTR(cStr) ({ static struct LHShimConstStr str = {{(uintptr_t)&$s10Foundation19_NSCFConstantStringCN, _CF_CONSTANT_OBJECT_STRONG_RC, 0x07C8}, (const uint8_t *)(cStr), sizeof(cStr) - 1}; (CFStringRef)&str; })
