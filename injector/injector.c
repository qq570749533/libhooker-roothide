// This file is licensed under the BSD-3 Clause License
// Copyright 2022 © Charlotte Belanger

#include "injector.h"
#include "config-policy.h"
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <limits.h>
#include <math.h>
#include <TargetConditionals.h>
#include <CoreFoundation/CoreFoundation.h>
#include <objc/runtime.h>
#include <dirent.h>
#include <dlfcn.h>
#include <os/log.h>
#include <mach-o/dyld.h>
#if !TARGET_OS_OSX
#include <roothide/roothide.h>
#endif
#include <sys/stat.h>
#include <fcntl.h>
#include <errno.h>

#if LH_TESTING
// 隔离回归仅扫描测试目录，不读取或加载宿主机插件。
#define TWEAKS_DIRECTORY getenv("LH_TEST_TWEAK_DIRECTORY")
#elif TARGET_OS_OSX
#define TWEAKS_DIRECTORY "/Library/TweakInject/"
#else
#define TWEAKS_DIRECTORY jbroot("/usr/lib/TweakInject/")
#endif
#define MAX_TWEAKMANAGERS 20
#define MAX_TWEAKS 1000
#if LH_TESTING
#define CONFIGURATION_PATH getenv("LH_TEST_CONFIGURATION_PATH")
#elif TARGET_OS_OSX
#define CONFIGURATION_PATH "/var/mobile/Library/Preferences/org.coolstar.libhooker.plist"
#else
#define CONFIGURATION_PATH jbroot("/var/mobile/Library/Preferences/org.coolstar.libhooker.plist")
#endif
#define MAX_CONFIGURATION_BYTES (4 * 1024 * 1024)
// Filter 解析缓存：只由 root 进程写入，读取时校验属主、权限、校验和与目录/plist 签名。
#if LH_TESTING
#define FILTER_CACHE_PATH getenv("LH_TEST_FILTER_CACHE_PATH")
#elif TARGET_OS_OSX
#define FILTER_CACHE_PATH NULL
#else
#define FILTER_CACHE_PATH jbroot("/usr/lib/libhooker/filter-cache.bin")
#endif
#define FILTER_CACHE_MAGIC 0x4346484cU /* "LHFC" */
#define FILTER_CACHE_VERSION 1U
#define FILTER_CACHE_HEADER_SIZE 24
#define MAX_FILTER_CACHE_BYTES (8 * 1024 * 1024)
#define MAX_FILTER_STRING_BYTES 0xfffe

// 缺失或损坏的配置保留已有行为；读取一次快照，后续插件不会改写当前筛选结果。
static CFDictionaryRef read_configuration(void) {
    const char *path = CONFIGURATION_PATH;
    if (!path || !*path) return NULL;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return NULL;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0 ||
        info.st_size > MAX_CONFIGURATION_BYTES) {
        close(fd);
        return NULL;
    }
    size_t length = (size_t)info.st_size;
    UInt8 *bytes = malloc(length);
    if (!bytes) { close(fd); return NULL; }
    size_t offset = 0;
    while (offset < length) {
        ssize_t count = read(fd, bytes + offset, length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (size_t)count;
    }
    close(fd);
    CFDataRef data = offset == length ? CFDataCreate(kCFAllocatorDefault, bytes, length) : NULL;
    free(bytes);
    if (!data) return NULL;
    CFPropertyListRef preferences = CFPropertyListCreateWithData(kCFAllocatorDefault, data,
        kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (!preferences) return NULL;
    if (CFGetTypeID(preferences) != CFDictionaryGetTypeID()) { CFRelease(preferences); return NULL; }
    return (CFDictionaryRef)preferences;
}

typedef struct {
    bool isUIProcess;
    bool compareExecutableCaseInsensitive;
    CFStringRef executableName;
    CFStringRef bundleIdentifier;
    CFStringRef logicalPath;
} ProcessContext;

typedef struct {
    char *path;
    bool manager;
} SelectedTweak;

// 只收集带完整动态库后缀的目录项。
static int filter_dylib(const struct dirent *entry) {
    const char *dot = strrchr(entry->d_name, '.');
    return dot && strcmp(dot, ".dylib") == 0;
}

// 路径拼接只分配一次，后续复用缓冲区读取同名 plist。
static char *append_path(const char *directory, const char *name) {
    size_t directoryLength = strlen(directory), nameLength = strlen(name);
    if (directoryLength > SIZE_MAX - nameLength - 1) return NULL;
    char *path = malloc(directoryLength + nameLength + 1);
    if (path) {
        memcpy(path, directory, directoryLength);
        memcpy(path + directoryLength, name, nameLength + 1);
    }
    return path;
}

// 保留完整路径；不能让 dirname 改写后续完整性检查使用的字符串。
static char *copy_executable_path(void) {
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) == 0) return strdup(path);
    char *expanded = malloc(size);
    if (expanded && _NSGetExecutablePath(expanded, &size) == 0) return expanded;
    free(expanded);
    return NULL;
}

// 一次建立进程身份，所有插件共享；路径和名称均按 UTF-8 处理。
static ProcessContext process_context(const char *path) {
    ProcessContext context = {0};
    CFBundleRef mainBundle = CFBundleGetMainBundle();
    CFStringRef identifier = mainBundle ? CFBundleGetIdentifier(mainBundle) : NULL;
    if (identifier) context.bundleIdentifier = CFRetain(identifier);
    const char *logicalPath = path;
#if !TARGET_OS_OSX && !LH_TESTING
    if (path) logicalPath = rootfs(path);
#endif
    if (logicalPath && !strncmp(logicalPath, "/rootfs/", 8)) logicalPath += 7;
    if (logicalPath && logicalPath[0] == '/')
        context.logicalPath = CFStringCreateWithCString(kCFAllocatorDefault, logicalPath, kCFStringEncodingUTF8);
    const char *slash = path ? strrchr(path, '/') : NULL;
    if (slash) {
        size_t parentLength = slash - path;
        context.isUIProcess = (parentLength >= 4 && !memcmp(slash - 4, ".app", 4)) ||
            (parentLength >= 6 && !memcmp(slash - 6, ".appex", 6));
        context.executableName = CFStringCreateWithCString(kCFAllocatorDefault, slash + 1, kCFStringEncodingUTF8);
    }
    if (!context.executableName) {
        CFBundleRef bundle = CFBundleGetMainBundle();
        CFURLRef url = bundle ? CFBundleCopyExecutableURL(bundle) : NULL;
        if (url) {
            context.executableName = CFURLCopyLastPathComponent(url);
            context.compareExecutableCaseInsensitive = true;
            CFRelease(url);
        }
    }
    return context;
}

static void release_process_context(ProcessContext *context) {
    if (context->executableName) CFRelease(context->executableName);
    if (context->bundleIdentifier) CFRelease(context->bundleIdentifier);
    if (context->logicalPath) CFRelease(context->logicalPath);
    *context = (ProcessContext){0};
}

// 同时兼容原版 libhooker 与 Substrate 的版本范围格式，拒绝无效范围。
static bool version_matches(CFTypeRef versions) {
    if (!versions) return true;
    if (CFGetTypeID(versions) != CFArrayGetTypeID()) return false;
    CFIndex count = CFArrayGetCount(versions);
    if (count != 1 && count != 2) return false;
    double bounds[2];
    for (CFIndex i = 0; i < count; i++) {
        CFTypeRef value = CFArrayGetValueAtIndex(versions, i);
        if (CFGetTypeID(value) != CFNumberGetTypeID() ||
            !CFNumberGetValue(value, kCFNumberDoubleType, &bounds[i]) || !isfinite(bounds[i])) return false;
    }
    return kCFCoreFoundationVersionNumber >= bounds[0] &&
        (count == 1 || kCFCoreFoundationVersionNumber < bounds[1]);
}

// 使用直接指针或短栈缓冲区查询类；长 UTF-8 名称才需要临时分配。
static bool class_exists(CFStringRef name) {
    const char *direct = CFStringGetCStringPtr(name, kCFStringEncodingUTF8);
    if (direct) return objc_getClass(direct) != Nil;
    char local[256];
    if (CFStringGetCString(name, local, sizeof(local), kCFStringEncodingUTF8))
        return objc_getClass(local) != Nil;
    CFIndex maximum = CFStringGetMaximumSizeForEncoding(CFStringGetLength(name), kCFStringEncodingUTF8);
    if (maximum < 0 || maximum == LONG_MAX) return false;
    char *expanded = malloc((size_t)maximum + 1);
    if (!expanded) return false;
    bool exists = CFStringGetCString(name, expanded, maximum + 1, kCFStringEncodingUTF8) && objc_getClass(expanded) != Nil;
    free(expanded);
    return exists;
}

// 保持 Bundles、Classes、Executables 的短路 OR 顺序及后台进程限制。
static bool filter_matches(CFDictionaryRef filter, const ProcessContext *context) {
    CFArrayRef bundles = CFDictionaryGetValue(filter, CFSTR("Bundles"));
    if (bundles && CFGetTypeID(bundles) != CFArrayGetTypeID()) return false;
    for (CFIndex i = 0, count = bundles ? CFArrayGetCount(bundles) : 0; i < count; i++) {
        CFStringRef identifier = CFArrayGetValueAtIndex(bundles, i);
        if (CFGetTypeID(identifier) != CFStringGetTypeID()) return false;
        if (!context->isUIProcess &&
            (CFStringHasPrefix(identifier, CFSTR("com.apple.UIKit")) ||
             CFStringHasPrefix(identifier, CFSTR("com.apple.TextInput")) ||
             CFStringHasPrefix(identifier, CFSTR("com.apple.TextEntry")))) continue;
        CFBundleRef bundle = CFBundleGetBundleWithIdentifier(identifier);
        if (bundle && CFBundleIsExecutableLoaded(bundle)) return true;
    }

    CFArrayRef classes = CFDictionaryGetValue(filter, CFSTR("Classes"));
    if (classes && CFGetTypeID(classes) != CFArrayGetTypeID()) return false;
    for (CFIndex i = 0, count = classes ? CFArrayGetCount(classes) : 0; i < count; i++) {
        CFStringRef name = CFArrayGetValueAtIndex(classes, i);
        if (CFGetTypeID(name) != CFStringGetTypeID()) return false;
        if (class_exists(name)) return true;
    }

    CFArrayRef executables = CFDictionaryGetValue(filter, CFSTR("Executables"));
    if (executables && CFGetTypeID(executables) != CFArrayGetTypeID()) return false;
    for (CFIndex i = 0, count = executables ? CFArrayGetCount(executables) : 0; i < count; i++) {
        CFStringRef name = CFArrayGetValueAtIndex(executables, i);
        if (CFGetTypeID(name) != CFStringGetTypeID()) return false;
        if (context->executableName && CFStringCompare(context->executableName, name,
            context->compareExecutableCaseInsensitive ? kCFCompareCaseInsensitive : 0) == kCFCompareEqualTo) return true;
    }
    return false;
}

// 解析一个插件的过滤条件；统一释放属性列表，避免失败分支泄漏。
static bool tweak_needinject(const char *path, const ProcessContext *context, bool *isTweakManager) {
    *isTweakManager = false;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault, (const UInt8 *)path, strlen(path), false);
    if (!url) return false;
    CFDataRef data = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    bool read = CFURLCreateDataAndPropertiesFromResource(kCFAllocatorDefault, url, &data, NULL, NULL, NULL);
#pragma clang diagnostic pop
    CFRelease(url);
    if (!read || !data) {
        if (data) CFRelease(data);
        return false;
    }
    CFPropertyListRef plist = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (!plist) return false;
    bool matches = false;
    if (CFGetTypeID(plist) != CFDictionaryGetTypeID()) goto done;
    CFDictionaryRef filter = CFDictionaryGetValue(plist, CFSTR("Filter"));
    if (!filter || CFGetTypeID(filter) != CFDictionaryGetTypeID()) goto done;
    CFBooleanRef manager = CFDictionaryGetValue(plist, CFSTR("IsTweakManager"));
    if (manager && CFGetTypeID(manager) != CFBooleanGetTypeID()) goto done;
    if (!version_matches(CFDictionaryGetValue(filter, CFSTR("CoreFoundationVersion"))) ||
        !version_matches(CFDictionaryGetValue(plist, CFSTR("CoreFoundationVersion")))) goto done;
    matches = filter_matches(filter, context);
    if (matches && manager) *isTweakManager = CFBooleanGetValue(manager);
done:
    CFRelease(plist);
    return matches;
}

// ---- Filter 预解析与缓存 ----
// 插件 plist 的解析结果与进程无关；按进程计算的部分（版本比较、Bundles/Classes/Executables
// 匹配、配置策略）每次仍在当前进程完成，只省去逐个读取、解析全部 plist 的开销。

enum { FILTER_NEVER = 0, FILTER_PARSED = 1, FILTER_FALLBACK = 2 };
enum { FILTER_BUNDLES = 0, FILTER_CLASSES = 1, FILTER_EXECUTABLES = 2, FILTER_LIST_COUNT = 3 };

typedef struct {
    uint8_t present;
    uint64_t device, inode, size;
    int64_t modifiedSeconds, modifiedNanoseconds, changedSeconds, changedNanoseconds;
} FileStamp;

// poisoned 表示数组本身类型错误，或 items 之后紧跟一个非字符串元素：原逻辑在该处返回 false。
typedef struct {
    uint32_t count;
    bool poisoned;
    char **items;
} FilterList;

// ownsStrings：字符串由本条目分配；borrowed：整个条目借用缓存，释放时不触碰任何指针。
typedef struct {
    uint8_t status;
    bool manager;
    bool ownsStrings;
    bool borrowed;
    uint8_t versionCount[2];
    double versions[2][2];
    FilterList lists[FILTER_LIST_COUNT];
    FileStamp stamp;
} FilterEntry;

#if LH_TESTING
static unsigned filterParseCount;
#endif

// stat 失败（缺失或无权限）也是签名的一部分；跟随符号链接，与读取 plist 的方式一致。
static void file_stamp(const char *path, FileStamp *stamp) {
    memset(stamp, 0, sizeof(*stamp));
    struct stat info;
    if (!path || stat(path, &info) != 0) return;
    stamp->present = 1;
    stamp->device = (uint64_t)info.st_dev;
    stamp->inode = (uint64_t)info.st_ino;
    stamp->size = (uint64_t)info.st_size;
    stamp->modifiedSeconds = (int64_t)info.st_mtimespec.tv_sec;
    stamp->modifiedNanoseconds = (int64_t)info.st_mtimespec.tv_nsec;
    stamp->changedSeconds = (int64_t)info.st_ctimespec.tv_sec;
    stamp->changedNanoseconds = (int64_t)info.st_ctimespec.tv_nsec;
}

static bool file_stamp_equal(const FileStamp *a, const FileStamp *b) {
    return a->present == b->present && a->device == b->device && a->inode == b->inode &&
        a->size == b->size && a->modifiedSeconds == b->modifiedSeconds &&
        a->modifiedNanoseconds == b->modifiedNanoseconds && a->changedSeconds == b->changedSeconds &&
        a->changedNanoseconds == b->changedNanoseconds;
}

static void filter_entry_release(FilterEntry *entry) {
    if (entry->borrowed) {
        for (unsigned list = 0; list < FILTER_LIST_COUNT; list++) entry->lists[list] = (FilterList){0};
        entry->borrowed = false;
        return;
    }
    for (unsigned list = 0; list < FILTER_LIST_COUNT; list++) {
        if (entry->ownsStrings)
            for (uint32_t i = 0; i < entry->lists[list].count; i++) free(entry->lists[list].items[i]);
        free(entry->lists[list].items);
        entry->lists[list] = (FilterList){0};
    }
}

// 复制为 UTF-8；无法转换或超长时返回 NULL，由调用者退回原逻辑。
static char *copy_utf8(CFStringRef string) {
    CFIndex maximum = CFStringGetMaximumSizeForEncoding(CFStringGetLength(string), kCFStringEncodingUTF8);
    if (maximum < 0 || maximum == kCFNotFound || maximum >= 4 * MAX_FILTER_STRING_BYTES) return NULL;
    char *buffer = malloc((size_t)maximum + 1);
    if (!buffer) return NULL;
    if (!CFStringGetCString(string, buffer, maximum + 1, kCFStringEncodingUTF8) ||
        strlen(buffer) > MAX_FILTER_STRING_BYTES) {
        free(buffer);
        return NULL;
    }
    return buffer;
}

// 与 version_matches 相同的检查；返回 -1 表示无效（永不匹配），否则返回边界个数（0 为未声明）。
static int filter_parse_version(CFTypeRef versions, double bounds[2]) {
    if (!versions) return 0;
    if (CFGetTypeID(versions) != CFArrayGetTypeID()) return -1;
    CFIndex count = CFArrayGetCount(versions);
    if (count != 1 && count != 2) return -1;
    for (CFIndex i = 0; i < count; i++) {
        CFTypeRef value = CFArrayGetValueAtIndex(versions, i);
        if (CFGetTypeID(value) != CFNumberGetTypeID() ||
            !CFNumberGetValue(value, kCFNumberDoubleType, &bounds[i]) || !isfinite(bounds[i])) return -1;
    }
    return (int)count;
}

// 保存数组中第一个非字符串元素之前的全部字符串；与 filter_matches 的短路顺序一致。
static bool filter_parse_list(CFDictionaryRef filter, CFStringRef key, FilterList *list) {
    CFArrayRef array = CFDictionaryGetValue(filter, key);
    if (!array) return true;
    if (CFGetTypeID(array) != CFArrayGetTypeID()) { list->poisoned = true; return true; }
    CFIndex count = CFArrayGetCount(array);
    if (count <= 0) return true;
    if ((size_t)count > UINT32_MAX / 2) return false;
    list->items = calloc((size_t)count, sizeof(*list->items));
    if (!list->items) return false;
    for (CFIndex i = 0; i < count; i++) {
        CFStringRef value = CFArrayGetValueAtIndex(array, i);
        if (CFGetTypeID(value) != CFStringGetTypeID()) { list->poisoned = true; break; }
        char *item = copy_utf8(value);
        if (!item) return false;
        list->items[list->count++] = item;
    }
    return true;
}

// 读取并完整解析一个插件 plist，不做任何与进程相关的判断。
static void filter_entry_parse(const char *path, FilterEntry *entry) {
    filter_entry_release(entry);
    FileStamp stamp = entry->stamp;
    memset(entry, 0, sizeof(*entry));
    entry->stamp = stamp;
    entry->ownsStrings = true;
    entry->status = FILTER_NEVER;
#if LH_TESTING
    filterParseCount++;
#endif
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault, (const UInt8 *)path, strlen(path), false);
    if (!url) return;
    CFDataRef data = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    bool read = CFURLCreateDataAndPropertiesFromResource(kCFAllocatorDefault, url, &data, NULL, NULL, NULL);
#pragma clang diagnostic pop
    CFRelease(url);
    if (!read || !data) {
        if (data) CFRelease(data);
        return;
    }
    CFPropertyListRef plist = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (!plist) return;
    if (CFGetTypeID(plist) != CFDictionaryGetTypeID()) goto done;
    CFDictionaryRef filter = CFDictionaryGetValue(plist, CFSTR("Filter"));
    if (!filter || CFGetTypeID(filter) != CFDictionaryGetTypeID()) goto done;
    CFBooleanRef manager = CFDictionaryGetValue(plist, CFSTR("IsTweakManager"));
    if (manager && CFGetTypeID(manager) != CFBooleanGetTypeID()) goto done;
    int filterVersions = filter_parse_version(CFDictionaryGetValue(filter, CFSTR("CoreFoundationVersion")), entry->versions[0]);
    int plistVersions = filter_parse_version(CFDictionaryGetValue(plist, CFSTR("CoreFoundationVersion")), entry->versions[1]);
    if (filterVersions < 0 || plistVersions < 0) goto done;
    entry->versionCount[0] = (uint8_t)filterVersions;
    entry->versionCount[1] = (uint8_t)plistVersions;
    entry->manager = manager && CFBooleanGetValue(manager);
    const CFStringRef keys[FILTER_LIST_COUNT] = {CFSTR("Bundles"), CFSTR("Classes"), CFSTR("Executables")};
    bool complete = true;
    for (unsigned list = 0; list < FILTER_LIST_COUNT && complete; list++)
        complete = filter_parse_list(filter, keys[list], &entry->lists[list]);
    if (complete) entry->status = FILTER_PARSED;
    else {
        filter_entry_release(entry);
        entry->status = FILTER_FALLBACK;
    }
done:
    CFRelease(plist);
}

static bool filter_version_allows(const FilterEntry *entry, unsigned index) {
    uint8_t count = entry->versionCount[index];
    if (!count) return true;
    return kCFCoreFoundationVersionNumber >= entry->versions[index][0] &&
        (count == 1 || kCFCoreFoundationVersionNumber < entry->versions[index][1]);
}

// 与 filter_matches 相同的顺序：Bundles、Classes、Executables 依次短路，遇到无效元素即拒绝。
static bool filter_entry_lists_match(const FilterEntry *entry, const ProcessContext *context) {
    const FilterList *bundles = &entry->lists[FILTER_BUNDLES];
    for (uint32_t i = 0; i < bundles->count; i++) {
        const char *identifier = bundles->items[i];
        if (!context->isUIProcess &&
            (!strncmp(identifier, "com.apple.UIKit", 15) || !strncmp(identifier, "com.apple.TextInput", 19) ||
             !strncmp(identifier, "com.apple.TextEntry", 19))) continue;
        CFStringRef string = CFStringCreateWithCString(kCFAllocatorDefault, identifier, kCFStringEncodingUTF8);
        if (!string) continue;
        CFBundleRef bundle = CFBundleGetBundleWithIdentifier(string);
        CFRelease(string);
        if (bundle && CFBundleIsExecutableLoaded(bundle)) return true;
    }
    if (bundles->poisoned) return false;

    const FilterList *classes = &entry->lists[FILTER_CLASSES];
    for (uint32_t i = 0; i < classes->count; i++)
        if (objc_getClass(classes->items[i]) != Nil) return true;
    if (classes->poisoned) return false;

    const FilterList *executables = &entry->lists[FILTER_EXECUTABLES];
    for (uint32_t i = 0; i < executables->count && context->executableName; i++) {
        CFStringRef name = CFStringCreateWithCString(kCFAllocatorDefault, executables->items[i], kCFStringEncodingUTF8);
        if (!name) continue;
        bool equal = CFStringCompare(context->executableName, name,
            context->compareExecutableCaseInsensitive ? kCFCompareCaseInsensitive : 0) == kCFCompareEqualTo;
        CFRelease(name);
        if (equal) return true;
    }
    return false;
}

// 按当前进程判断预解析结果；无法预解析的条目回到原始逐文件逻辑。
static bool filter_entry_matches(const FilterEntry *entry, const char *path, const ProcessContext *context,
    bool *isTweakManager) {
    *isTweakManager = false;
    if (entry->status == FILTER_FALLBACK) return tweak_needinject(path, context, isTweakManager);
    if (entry->status != FILTER_PARSED || !filter_version_allows(entry, 0) || !filter_version_allows(entry, 1))
        return false;
    bool matches = filter_entry_lists_match(entry, context);
    if (matches) *isTweakManager = entry->manager;
    return matches;
}

// ---- 缓存文件 ----

typedef struct {
    uint8_t *bytes;
    size_t length, capacity;
    bool failed;
} CacheWriter;

static void cache_put(CacheWriter *writer, const void *data, size_t length) {
    if (writer->failed) return;
    if (length > SIZE_MAX - writer->length || writer->length + length > MAX_FILTER_CACHE_BYTES) {
        writer->failed = true;
        return;
    }
    if (writer->length + length > writer->capacity) {
        size_t capacity = writer->capacity ? writer->capacity : 4096;
        while (capacity < writer->length + length) capacity *= 2;
        uint8_t *bytes = realloc(writer->bytes, capacity);
        if (!bytes) { writer->failed = true; return; }
        writer->bytes = bytes;
        writer->capacity = capacity;
    }
    memcpy(writer->bytes + writer->length, data, length);
    writer->length += length;
}

static void cache_put_u8(CacheWriter *writer, uint8_t value) { cache_put(writer, &value, sizeof(value)); }
static void cache_put_u16(CacheWriter *writer, uint16_t value) { cache_put(writer, &value, sizeof(value)); }
static void cache_put_u32(CacheWriter *writer, uint32_t value) { cache_put(writer, &value, sizeof(value)); }
static void cache_put_u64(CacheWriter *writer, uint64_t value) { cache_put(writer, &value, sizeof(value)); }

static void cache_put_stamp(CacheWriter *writer, const FileStamp *stamp) {
    cache_put_u8(writer, stamp->present);
    cache_put_u64(writer, stamp->device);
    cache_put_u64(writer, stamp->inode);
    cache_put_u64(writer, stamp->size);
    cache_put_u64(writer, (uint64_t)stamp->modifiedSeconds);
    cache_put_u64(writer, (uint64_t)stamp->modifiedNanoseconds);
    cache_put_u64(writer, (uint64_t)stamp->changedSeconds);
    cache_put_u64(writer, (uint64_t)stamp->changedNanoseconds);
}

typedef struct {
    const uint8_t *bytes;
    size_t length, offset;
    bool failed;
} CacheReader;

static bool cache_get(CacheReader *reader, void *output, size_t length) {
    if (reader->failed || length > reader->length - reader->offset) {
        reader->failed = true;
        if (output) memset(output, 0, length);
        return false;
    }
    if (output) memcpy(output, reader->bytes + reader->offset, length);
    reader->offset += length;
    return true;
}

static uint8_t cache_get_u8(CacheReader *reader) { uint8_t value = 0; cache_get(reader, &value, sizeof(value)); return value; }
static uint16_t cache_get_u16(CacheReader *reader) { uint16_t value = 0; cache_get(reader, &value, sizeof(value)); return value; }
static uint32_t cache_get_u32(CacheReader *reader) { uint32_t value = 0; cache_get(reader, &value, sizeof(value)); return value; }
static uint64_t cache_get_u64(CacheReader *reader) { uint64_t value = 0; cache_get(reader, &value, sizeof(value)); return value; }

static void cache_get_stamp(CacheReader *reader, FileStamp *stamp) {
    stamp->present = cache_get_u8(reader);
    stamp->device = cache_get_u64(reader);
    stamp->inode = cache_get_u64(reader);
    stamp->size = cache_get_u64(reader);
    stamp->modifiedSeconds = (int64_t)cache_get_u64(reader);
    stamp->modifiedNanoseconds = (int64_t)cache_get_u64(reader);
    stamp->changedSeconds = (int64_t)cache_get_u64(reader);
    stamp->changedNanoseconds = (int64_t)cache_get_u64(reader);
    if (stamp->present > 1) reader->failed = true;
}

// 字符串在缓存中带结尾 NUL，读取时直接借用缓冲区，不再复制。
static const char *cache_get_string(CacheReader *reader, size_t *length) {
    uint16_t size = cache_get_u16(reader);
    if (reader->failed || size > reader->length - reader->offset || size < 1) { reader->failed = true; return NULL; }
    const char *string = (const char *)reader->bytes + reader->offset;
    if (string[size - 1] != '\0') { reader->failed = true; return NULL; }
    reader->offset += size;
    if (length) *length = size - 1;
    return string;
}

static uint64_t cache_checksum(const uint8_t *bytes, size_t length) {
    uint64_t hash = 0xcbf29ce484222325ULL;
    for (size_t i = 0; i < length; i++) {
        hash ^= bytes[i];
        hash *= 0x100000001b3ULL;
    }
    return hash;
}

typedef struct {
    uint8_t *bytes;
    int count;
    const char **names;
    FilterEntry *entries;
} FilterCache;

static void filter_cache_free(FilterCache *cache) {
    if (!cache) return;
    for (int i = 0; i < cache->count; i++) filter_entry_release(&cache->entries[i]);
    free(cache->entries);
    free(cache->names);
    free(cache->bytes);
    free(cache);
}

// 只信任属主为 root（测试为当前用户）、组和其他用户不可写的普通文件。
static uid_t filter_cache_owner(void) {
#if LH_TESTING
    return geteuid();
#else
    return 0;
#endif
}

static bool filter_cache_may_write(void) {
#if LH_TESTING
    return getenv("LH_TEST_FILTER_CACHE_WRITE") != NULL;
#else
    return geteuid() == 0;
#endif
}

// 读取并完整校验缓存；任何不一致都返回 NULL，调用者退回逐个解析。
static FilterCache *filter_cache_load(const char *path, const FileStamp *directoryStamp, int expectedCount) {
    if (!path || !*path || !directoryStamp->present || expectedCount <= 0) return NULL;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return NULL;
    struct stat info;
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != filter_cache_owner() ||
        (info.st_mode & (S_IWGRP | S_IWOTH)) || info.st_size < FILTER_CACHE_HEADER_SIZE ||
        info.st_size > MAX_FILTER_CACHE_BYTES) {
        close(fd);
        return NULL;
    }
    size_t length = (size_t)info.st_size;
    uint8_t *bytes = malloc(length);
    if (!bytes) { close(fd); return NULL; }
    size_t offset = 0;
    while (offset < length) {
        ssize_t count = read(fd, bytes + offset, length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (size_t)count;
    }
    close(fd);
    FilterCache *cache = NULL;
    CacheReader reader = {bytes, length, 0, offset != length};
    uint32_t magic = cache_get_u32(&reader), version = cache_get_u32(&reader);
    uint32_t payloadSize = cache_get_u32(&reader), reserved = cache_get_u32(&reader);
    uint64_t checksum = cache_get_u64(&reader);
    if (reader.failed || magic != FILTER_CACHE_MAGIC || version != FILTER_CACHE_VERSION || reserved ||
        payloadSize != length - FILTER_CACHE_HEADER_SIZE ||
        cache_checksum(bytes + FILTER_CACHE_HEADER_SIZE, payloadSize) != checksum) goto failure;
    FileStamp storedDirectory;
    cache_get_stamp(&reader, &storedDirectory);
    uint32_t count = cache_get_u32(&reader);
    if (reader.failed || !file_stamp_equal(&storedDirectory, directoryStamp) || count != (uint32_t)expectedCount) goto failure;
    cache = calloc(1, sizeof(*cache));
    if (!cache) goto failure;
    cache->bytes = bytes;
    cache->names = calloc(count, sizeof(*cache->names));
    cache->entries = calloc(count, sizeof(*cache->entries));
    if (!cache->names || !cache->entries) goto failure;
    cache->count = (int)count;
    for (uint32_t index = 0; index < count && !reader.failed; index++) {
        FilterEntry *entry = &cache->entries[index];
        cache->names[index] = cache_get_string(&reader, NULL);
        cache_get_stamp(&reader, &entry->stamp);
        entry->status = cache_get_u8(&reader);
        if (entry->status == FILTER_NEVER || entry->status == FILTER_FALLBACK) continue;
        if (entry->status != FILTER_PARSED) { reader.failed = true; break; }
        uint8_t manager = cache_get_u8(&reader);
        if (manager > 1) { reader.failed = true; break; }
        entry->manager = manager;
        for (unsigned v = 0; v < 2; v++) {
            entry->versionCount[v] = cache_get_u8(&reader);
            if (entry->versionCount[v] > 2) { reader.failed = true; break; }
            for (unsigned b = 0; b < entry->versionCount[v]; b++) {
                uint64_t bits = cache_get_u64(&reader);
                memcpy(&entry->versions[v][b], &bits, sizeof(bits));
                if (!isfinite(entry->versions[v][b])) reader.failed = true;
            }
        }
        for (unsigned list = 0; list < FILTER_LIST_COUNT && !reader.failed; list++) {
            FilterList *items = &entry->lists[list];
            uint8_t poisoned = cache_get_u8(&reader);
            uint32_t itemCount = cache_get_u32(&reader);
            // 每个字符串至少占 3 字节，借此拒绝声明数量超过剩余数据的损坏文件。
            if (reader.failed || poisoned > 1 || itemCount > (reader.length - reader.offset) / 3) { reader.failed = true; break; }
            items->poisoned = poisoned;
            if (!itemCount) continue;
            items->items = calloc(itemCount, sizeof(*items->items));
            if (!items->items) { reader.failed = true; break; }
            for (uint32_t i = 0; i < itemCount && !reader.failed; i++) {
                const char *string = cache_get_string(&reader, NULL);
                if (string) items->items[items->count++] = (char *)string;
            }
        }
    }
    if (reader.failed || reader.offset != reader.length) goto failure;
    return cache;
failure:
    if (cache) filter_cache_free(cache);
    else free(bytes);
    return NULL;
}

// 条目名称与 plist 签名都一致时才借用缓存结果。
static const FilterEntry *filter_cache_entry(const FilterCache *cache, int index, const char *name, const FileStamp *stamp) {
    if (!cache || index < 0 || index >= cache->count || !cache->names[index] ||
        strcmp(cache->names[index], name) || !file_stamp_equal(&cache->entries[index].stamp, stamp)) return NULL;
    return &cache->entries[index];
}

static void cache_put_string(CacheWriter *writer, const char *string) {
    size_t length = strlen(string);
    if (length > MAX_FILTER_STRING_BYTES) { writer->failed = true; return; }
    cache_put_u16(writer, (uint16_t)(length + 1));
    cache_put(writer, string, length + 1);
}

// 先写同目录临时文件再原子替换；失败只放弃缓存，不影响本进程注入。
static void filter_cache_store(const char *path, const FileStamp *directoryStamp, struct dirent **files,
    const FilterEntry *entries, int count) {
    if (!path || !*path || !directoryStamp->present || count <= 0) return;
    CacheWriter writer = {0};
    uint8_t header[FILTER_CACHE_HEADER_SIZE] = {0};
    cache_put(&writer, header, sizeof(header));
    cache_put_stamp(&writer, directoryStamp);
    cache_put_u32(&writer, (uint32_t)count);
    for (int index = 0; index < count && !writer.failed; index++) {
        const FilterEntry *entry = &entries[index];
        cache_put_string(&writer, files[index]->d_name);
        cache_put_stamp(&writer, &entry->stamp);
        cache_put_u8(&writer, entry->status);
        if (entry->status != FILTER_PARSED) continue;
        cache_put_u8(&writer, entry->manager ? 1 : 0);
        for (unsigned v = 0; v < 2; v++) {
            cache_put_u8(&writer, entry->versionCount[v]);
            for (unsigned b = 0; b < entry->versionCount[v]; b++) {
                uint64_t bits;
                memcpy(&bits, &entry->versions[v][b], sizeof(bits));
                cache_put_u64(&writer, bits);
            }
        }
        for (unsigned list = 0; list < FILTER_LIST_COUNT; list++) {
            cache_put_u8(&writer, entry->lists[list].poisoned ? 1 : 0);
            cache_put_u32(&writer, entry->lists[list].count);
            for (uint32_t i = 0; i < entry->lists[list].count; i++) cache_put_string(&writer, entry->lists[list].items[i]);
        }
    }
    if (writer.failed || writer.length - FILTER_CACHE_HEADER_SIZE > UINT32_MAX) { free(writer.bytes); return; }
    uint32_t values[4] = {FILTER_CACHE_MAGIC, FILTER_CACHE_VERSION, (uint32_t)(writer.length - FILTER_CACHE_HEADER_SIZE), 0};
    uint64_t checksum = cache_checksum(writer.bytes + FILTER_CACHE_HEADER_SIZE, writer.length - FILTER_CACHE_HEADER_SIZE);
    memcpy(writer.bytes, values, sizeof(values));
    memcpy(writer.bytes + sizeof(values), &checksum, sizeof(checksum));

    char temporary[PATH_MAX];
    int written = snprintf(temporary, sizeof(temporary), "%s.%d.tmp", path, (int)getpid());
    if (written <= 0 || (size_t)written >= sizeof(temporary)) { free(writer.bytes); return; }
    int fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0 && errno == EEXIST) {
        // 同 pid 的残留临时文件（进程崩溃后重用 pid）先删除再重试一次。
        unlink(temporary);
        fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0644);
    }
    if (fd < 0) { free(writer.bytes); return; }
    bool success = fchmod(fd, 0644) == 0;
    size_t offset = 0;
    while (success && offset < writer.length) {
        ssize_t count = write(fd, writer.bytes + offset, writer.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { success = false; break; }
        offset += (size_t)count;
    }
    if (close(fd) != 0) success = false;
    if (!success || rename(temporary, path) != 0) unlink(temporary);
    free(writer.bytes);
}

// 保持原有反向排序与逆序遍历的组合，不改变插件初始化顺序。
static int alphasort2(const struct dirent **a, const struct dirent **b) {
    return strcoll((*b)->d_name, (*a)->d_name);
}

// 先确定全部过滤结果，再加载管理器和插件，防止前一个插件改变后续筛选。
static void tweaks_iterate(const ProcessContext *context) {
    // 先扫描目录：没有插件时不读取配置、不建立策略，短命命令行进程只付一次 scandir。
    const char *directory = TWEAKS_DIRECTORY;
    if (!directory) return;
    // 目录签名必须在扫描前取得：扫描期间目录变化会让下一次读取判定缓存失效。
    FileStamp directoryStamp;
    file_stamp(directory, &directoryStamp);
    struct dirent **files = NULL;
    int count = scandir(directory, &files, filter_dylib, alphasort2);
    if (count < 0) { perror("scandir"); return; }
    if (count == 0) { free(files); return; }
    CFDictionaryRef configuration = read_configuration();
    LHConfigPolicy policy = LHConfigPolicyCreate(configuration, context->bundleIdentifier, context->logicalPath);
    if (configuration) CFRelease(configuration);
    if (!LHConfigPolicyAllowsProcess(&policy)) {
        for (int n = 0; n < count; n++) free(files[n]);
        free(files);
        LHConfigPolicyRelease(&policy);
        return;
    }
    size_t capacity = (size_t)count < MAX_TWEAKMANAGERS + MAX_TWEAKS ? (size_t)count : MAX_TWEAKMANAGERS + MAX_TWEAKS;
    SelectedTweak *selected = capacity ? calloc(capacity, sizeof(*selected)) : NULL;
    // 预解析结果按目录项保存，供本进程匹配并在缓存失效时写回；分配失败时逐项临时解析。
    const char *cachePath = FILTER_CACHE_PATH;
    FilterCache *cache = cachePath ? filter_cache_load(cachePath, &directoryStamp, count) : NULL;
    FilterEntry *entries = calloc((size_t)count, sizeof(*entries));
    bool cacheStale = !cache, cacheComplete = entries && selected;
    int selectedCount = 0, managerCount = 0, tweakCount = 0;
    for (int n = count; n-- > 0;) {
        if (selected) {
            char *path = append_path(directory, files[n]->d_name);
            if (path) {
                size_t length = strlen(path);
                memcpy(path + length - 6, ".plist", 7);
                FilterEntry local = {0};
                FilterEntry *entry = entries ? &entries[n] : &local;
                file_stamp(path, &entry->stamp);
                const FilterEntry *cached = filter_cache_entry(cache, n, files[n]->d_name, &entry->stamp);
                if (cached) {
                    // 借用缓存条目；缓存在匹配和写回都结束后才统一释放。
                    *entry = *cached;
                    entry->borrowed = true;
                } else {
                    filter_entry_parse(path, entry);
                    cacheStale = true;
                }
                bool manager = false;
                bool matches = filter_entry_matches(entry, path, context, &manager);
                if (entry == &local) filter_entry_release(&local);
                if (matches && !manager) {
                    CFStringRef filename = CFStringCreateWithCString(kCFAllocatorDefault, files[n]->d_name, kCFStringEncodingUTF8);
                    matches = filename && LHConfigPolicyAllowsTweak(&policy, filename);
                    if (filename) CFRelease(filename);
                }
                memcpy(path + length - 6, ".dylib", 7);
                if (matches && (manager ? managerCount < MAX_TWEAKMANAGERS : tweakCount < MAX_TWEAKS)) {
                    selected[selectedCount++] = (SelectedTweak){path, manager};
                    if (manager) managerCount++; else tweakCount++;
                } else free(path);
            } else cacheComplete = false;
        }
    }
    // 只有完整解析了全部条目的 root 进程才写回；沙盒或普通用户进程只读。
    if (cacheStale && cacheComplete && filter_cache_may_write())
        filter_cache_store(cachePath, &directoryStamp, files, entries, count);
    if (entries) {
        for (int n = 0; n < count; n++) filter_entry_release(&entries[n]);
        free(entries);
    }
    filter_cache_free(cache);
    for (int n = 0; n < count; n++) free(files[n]);
    free(files);

    if (tweakCount) {
        for (int i = 0; i < selectedCount; i++) {
            if (selected[i].manager && !dlopen(selected[i].path, RTLD_NOW))
                os_log_error(OS_LOG_DEFAULT, "libhooker loader: %{public}s: %{public}s", selected[i].path, dlerror());
        }
#if !TARGET_OS_OSX
        const char *oldABI = jbroot("/usr/lib/ellekit/OldABI.dylib");
        if (oldABI && access(oldABI, F_OK) == 0) dlopen(oldABI, RTLD_LAZY);
#endif
        for (int i = 0; i < selectedCount; i++) {
            if (!selected[i].manager && !dlopen(selected[i].path, RTLD_NOW))
                os_log_error(OS_LOG_DEFAULT, "libhooker loader: %{public}s: %{public}s", selected[i].path, dlerror());
        }
    }
    for (int i = 0; i < selectedCount; i++) free(selected[i].path);
    free(selected);
    LHConfigPolicyRelease(&policy);
}

#if !TARGET_OS_OSX || LH_LOADER_UNIT_TEST
// 所有保护检查都在扫描和 dlopen 之前完成；目录异常只停用插件，不终止宿主。
static void inject_process_tweaks(const ProcessContext *context, const char *path,
    const char *safeModeMarker, const char *compatibilityDirectory, bool safeModeRequested) {
    if (safeModeRequested || !path || !*path) return;
    if (context->isUIProcess && safeModeMarker && access(safeModeMarker, F_OK) == 0) return;
    if (path && strstr(path, ".app/")) {
        struct stat st = {0};
        if (!compatibilityDirectory || lstat(compatibilityDirectory, &st) != 0 || !S_ISLNK(st.st_mode)) {
            os_log_error(OS_LOG_DEFAULT, "libhooker loader files are incomplete; skipping plugin injection");
            return;
        }
    }
    tweaks_iterate(context);
}
#endif

#if !TARGET_OS_OSX && !LH_LOADER_UNIT_TEST
// 纯 POSIX 检查插件目录是否有候选 .dylib；目录不可读时交给后续路径照旧处理。
static bool tweak_directory_has_dylib(const char *directory) {
    if (!directory) return false;
    DIR *dir = opendir(directory);
    if (!dir) return true;
    bool found = false;
    struct dirent *entry;
    while (!found && (entry = readdir(dir))) found = filter_dylib(entry);
    closedir(dir);
    return found;
}
#endif

#if !LH_LOADER_UNIT_TEST
// 处理安全模式、保护准备和路径校验，再启动当前进程的插件加载。
__attribute__((constructor)) static void injection_init(void) {
    const char *extension = getenv("SANDBOX_EXTENSION");
    if (extension) sandbox_extension_consume(extension);
    const char *msSafe = getenv("_MSSafeMode"), *safe = getenv("_SafeMode");
    if ((msSafe && atoi(msSafe) == 1) || (safe && atoi(safe) == 1)) return;

#if !TARGET_OS_OSX
    // 插件目录里一个 .dylib 都没有时直接返回，全程不初始化 CoreFoundation。
    if (!tweak_directory_has_dylib(TWEAKS_DIRECTORY)) return;
    bool safeModeRequested = false;
    // 按可执行路径识别 SpringBoard，避免每个进程都创建主 bundle。
    char *executable = copy_executable_path();
    bool isSpringBoard = executable && strcmp(executable, "/System/Library/CoreServices/SpringBoard.app/SpringBoard") == 0;
    free(executable);
    if (isSpringBoard) {
        void *safety = dlopen(jbroot("/usr/lib/libhooker/MobileSafety.dylib"), RTLD_NOW);
        bool (*isReady)(void) = safety ? dlsym(safety, "LHCrashGuardIsReady") : NULL;
        bool (*isRequested)(void) = safety ? dlsym(safety, "LHIsSafeModeRequested") : NULL;
        // 动态库加载成功不代表信号处理器注册成功，保护未就绪时停止注入。
        if (!isReady || !isReady() || !isRequested) {
            os_log_error(OS_LOG_DEFAULT, "libhooker safe mode unavailable or not initialized");
            return;
        }
        safeModeRequested = isRequested();
    }
#endif
    char *path = copy_executable_path();
    if (!path || !*path) {
        free(path);
        os_log_error(OS_LOG_DEFAULT, "libhooker executable path unavailable; skipping plugin injection");
        return;
    }
    ProcessContext context = process_context(path);
#if !TARGET_OS_OSX
    inject_process_tweaks(&context, path, jbroot("/var/mobile/.eksafemode"),
        jbroot("/Library/MobileSubstrate/DynamicLibraries"), safeModeRequested);
#else
    tweaks_iterate(&context);
#endif
    release_process_context(&context);
    free(path);
}
#endif
