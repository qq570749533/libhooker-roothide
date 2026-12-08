// Substrate 公共 C 接口，所有 Hook 最终进入同一份 libhooker。
#include "libhooker.h"
#include "libblackjack.h"
#include "funcMacros.h"
#include "../libhooker/dyld/dyldSyms.h"
#include "../libblackjack/objc/objc.h"
#include <dlfcn.h>
#include <objc/runtime.h>
#include <ptrauth.h>
#include <stdlib.h>

// 仅返回已加载镜像的 Mach-O 头，不把私有句柄暴露给调用者。
LIBHOOKER_EXPORT const void *MSGetImageByName(const char *path) {
    struct libhooker_image *image = LHOpenLoadedImage(path);
    if (!image) return NULL;
    const void *result = image->imageHeader;
    LHCloseImage(image);
    return result;
}

// Mach-O 头没有独立的引用计数。
LIBHOOKER_EXPORT void MSCloseImage(const void *image) { (void)image; }

// 共享缓存的地址范围；镜像位于其中时永不卸载，可不经 dlopen 直接读取。
// 该 SPI 不一定在 SDK 的 tbd 中，运行时解析一次；缺失时退回逐镜像持有引用的旧路径。
typedef const void *(*LHSharedCacheRange)(size_t *length);
static uintptr_t LHGetSharedCacheRange(size_t *length) {
    static LHSharedCacheRange getRange;
    static bool resolved;
    if (!resolved) {
        getRange = (LHSharedCacheRange)dlsym(RTLD_DEFAULT, "_dyld_get_shared_cache_range");
        resolved = true;
    }
    *length = 0;
    uintptr_t base = getRange ? (uintptr_t)getRange(length) : 0;
    if (!base) *length = 0;
    return base;
}

static bool LHHeaderInSharedCache(const void *header, uintptr_t base, size_t length) {
    return length && (uintptr_t)header >= base && (uintptr_t)header - base < length;
}

// 全局查找（image 为 NULL）：导出已由 dlsym 查过。先在所有镜像的内存符号表里找，
// 全部落空后才读取磁盘上的共享缓存本地符号区；共享缓存镜像不再逐个 dlopen/dlclose。
static void *LHFindSymbolInAllImages(const char *name) {
    size_t count = 0;
    const void **headers = LHCopyImageHeaders(&count);
    if (!headers) return NULL;
    size_t cacheLength = 0;
    uintptr_t cacheBase = LHGetSharedCacheRange(&cacheLength);
    void *result = NULL;
    for (unsigned pass = 0; pass < 2 && !result; pass++) {
        bool searchLocal = pass == 1;
        for (size_t i = 0; i < count && !result; i++) {
            if (LHHeaderInSharedCache(headers[i], cacheBase, cacheLength)) {
                LHFindCacheImageSymbols(headers[i], &name, &result, 1, searchLocal);
                continue;
            }
            // 普通镜像可能被卸载，仍持有 dyld 引用后再读；它们没有共享缓存本地符号，只需查一遍。
            if (searchLocal && cacheLength) continue;
            struct libhooker_image *image = LHOpenImageForHeader(headers[i]);
            if (!image) continue;
            if (searchLocal) LHFindSymbols(image, &name, &result, 1);
            else LHFindSymbolsInMemory(image, &name, &result, 1);
            LHCloseImage(image);
        }
    }
    free(headers);
    return result;
}

// 按镜像或全局查找符号，返回可直接调用的 PAC 函数指针。
LIBHOOKER_EXPORT void *MSFindSymbol(const void *header, const char *name) {
    if (!name) return NULL;
    if (!header) {
        void *exported = dlsym(RTLD_DEFAULT, name[0] == '_' ? name + 1 : name);
        if (exported) return exported;
        return LHFindSymbolInAllImages(name);
    }
    void *result = NULL;
    struct libhooker_image *image = LHOpenImageForHeader(header);
    if (!image) return NULL;
    LHFindSymbols(image, &name, &result, 1);
    LHCloseImage(image);
    return result;
}

// 安装 C 函数 Hook 并提供原函数入口。
LIBHOOKER_EXPORT void MSHookFunction(void *target, void *replacement, void **original) {
    struct LHFunctionHook hook = {target, replacement, original, NULL};
    LHHookFunctions(&hook, 1);
}

// 安装 Objective-C 方法 Hook。
LIBHOOKER_EXPORT void MSHookMessageEx(Class cls, SEL selector, IMP replacement, IMP *original) {
    LBHookMessage(cls, selector, (void *)replacement, original);
}

// 单独处理实例类或元类；原调用复用消息 Hook 的继承分派语义。
static void LHHookClassMethods(Class target, Class hook, Class stubs) {
    unsigned count = 0;
    Method *methods = class_copyMethodList(hook, &count);
    for (unsigned i = 0; i < count; i++) {
        SEL selector = method_getName(methods[i]);
        const char *types = method_getTypeEncoding(methods[i]);
        IMP replacement = method_getImplementation(methods[i]);
        Method previous = class_getInstanceMethod(target, selector);
        // Hook 类也可提供新方法；并发添加失败时重新按已有方法处理。
        if (!previous && class_addMethod(target, selector, replacement, types)) continue;
        LHHookMessageWithStubs(target, selector, (void *)replacement, stubs);
    }
    free(methods);
}

// 普通类与元类均安装一遍，使类方法和实例方法遵守相同的原调用规则。
LIBHOOKER_EXPORT void MSHookClassPair(Class target, Class hook, Class stubs) {
    if (!target || !hook) return;
    LHHookClassMethods(target, hook, stubs);
    LHHookClassMethods(object_getClass((id)target), object_getClass((id)hook), stubs ? object_getClass((id)stubs) : Nil);
}

// 将内存补丁交给统一事务接口。
LIBHOOKER_EXPORT void MSHookMemory(void *target, const void *data, size_t size) {
    target = ptrauth_strip(target, ptrauth_key_function_pointer);
    struct LHMemoryPatch patch = {target, data, size, NULL};
    LHPatchMemory(&patch, 1);
}

// 返回实例变量地址，兼容 ElleKit 公开的辅助 C 符号。
LIBHOOKER_EXPORT void *MSHookIvar(id object, const char *name) {
    if (!object || !name) return NULL;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar ? (uint8_t *)(void *)object + ivar_getOffset(ivar) : NULL;
}
