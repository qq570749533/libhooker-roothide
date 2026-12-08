// 只登记已加载镜像的 header；路径在查询时于锁外向 dyld 取得。
#include "dyldSyms.h"
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

struct LHImageRecord {
    const void *header;
    struct LHImageRecord *next;
};

static struct LHImageRecord *imageRecords;
static struct LHImageRecord **imageTail = &imageRecords;
static pthread_mutex_t imageLock = PTHREAD_MUTEX_INITIALIZER;

// libdyld 导出的路径查询只定位镜像，不像 dladdr 那样再搜索最近符号。
extern const char *dyld_image_path_containing_address(const void *address) __attribute__((weak_import));

// 只在查询时解析路径；镜像已卸载时返回空，由调用者跳过。
static const char *LHImagePath(const void *header) {
    if (dyld_image_path_containing_address) {
        const char *path = dyld_image_path_containing_address(header);
        if (path) return path;
    }
    Dl_info info = {0};
    return dladdr(header, &info) && info.dli_fbase == header ? info.dli_fname : NULL;
}

// dyld 会对已加载的全部镜像（大进程近千个）逐个回调；这里只记 header，
// 不再为每个镜像向 dyld 查询路径，避免引擎加载时付出与镜像数平方相关的开销。
static void LHImageAdded(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    struct LHImageRecord *record = malloc(sizeof(*record));
    if (!record) return;
    record->header = header;
    record->next = NULL;
    pthread_mutex_lock(&imageLock);
    *imageTail = record;
    imageTail = &record->next;
    pthread_mutex_unlock(&imageLock);
}

// 按加载顺序移除记录，释放内存不占用本地锁。
static void LHImageRemoved(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    pthread_mutex_lock(&imageLock);
    struct LHImageRecord **cursor = &imageRecords;
    while (*cursor && (*cursor)->header != header) cursor = &(*cursor)->next;
    struct LHImageRecord *removed = *cursor;
    if (removed) {
        *cursor = removed->next;
        if (!*cursor) imageTail = cursor;
    }
    pthread_mutex_unlock(&imageLock);
    free(removed);
}

// 构造阶段注册，避免首次查询的初始化锁与并发 dyld 构造函数互相等待。
__attribute__((constructor)) static void LHInitializeImageRegistry(void) {
    _dyld_register_func_for_remove_image(LHImageRemoved);
    _dyld_register_func_for_add_image(LHImageAdded);
}

// 调用者持锁，统计匹配的记录数。
static size_t LHImageRecordCount(const void *header) {
    size_t count = 0;
    for (struct LHImageRecord *record = imageRecords; record; record = record->next)
        if (!header || record->header == header) count++;
    return count;
}

// 锁内只复制 header；锁外再向 dyld 取路径，避免与 dyld 回调持有的锁形成环。
char **LHCopyImagePaths(const void *header, size_t *count) {
    if (!count) return NULL;
    *count = 0;
    const void **headers = NULL;
    size_t headerCount = 0;
    for (;;) {
        pthread_mutex_lock(&imageLock);
        size_t needed = LHImageRecordCount(header);
        pthread_mutex_unlock(&imageLock);
        if (!needed || needed > SIZE_MAX / sizeof(*headers)) return NULL;
        headers = malloc(needed * sizeof(*headers));
        if (!headers) return NULL;
        pthread_mutex_lock(&imageLock);
        if (LHImageRecordCount(header) > needed) {
            pthread_mutex_unlock(&imageLock);
            free(headers);
            continue;
        }
        headerCount = 0;
        for (struct LHImageRecord *record = imageRecords; record; record = record->next)
            if (!header || record->header == header) headers[headerCount++] = record->header;
        pthread_mutex_unlock(&imageLock);
        break;
    }
    size_t size = 0, valid = 0;
    const char **names = malloc(headerCount * sizeof(*names));
    if (!names) { free(headers); return NULL; }
    for (size_t i = 0; i < headerCount; i++) {
        names[i] = LHImagePath(headers[i]);
        if (!names[i]) continue;
        size_t length = strlen(names[i]) + 1;
        if (length > SIZE_MAX - sizeof(char *) || size > SIZE_MAX - sizeof(char *) - length) {
            free(names); free(headers); return NULL;
        }
        size += sizeof(char *) + length;
        valid++;
    }
    char **paths = valid ? malloc(size) : NULL;
    if (paths) {
        char *nextPath = (char *)(paths + valid);
        size_t index = 0;
        for (size_t i = 0; i < headerCount && index < valid; i++) {
            if (!names[i]) continue;
            size_t length = strlen(names[i]) + 1;
            paths[index++] = nextPath;
            memcpy(nextPath, names[i], length);
            nextPath += length;
        }
        *count = valid;
    }
    free(names);
    free(headers);
    return paths;
}

// 复制当前已登记镜像的 header（按加载顺序）；调用者 free 返回值。
const void **LHCopyImageHeaders(size_t *count) {
    if (!count) return NULL;
    *count = 0;
    for (;;) {
        pthread_mutex_lock(&imageLock);
        size_t needed = LHImageRecordCount(NULL);
        pthread_mutex_unlock(&imageLock);
        if (!needed || needed > SIZE_MAX / sizeof(void *)) return NULL;
        const void **headers = malloc(needed * sizeof(*headers));
        if (!headers) return NULL;
        pthread_mutex_lock(&imageLock);
        if (LHImageRecordCount(NULL) > needed) {
            pthread_mutex_unlock(&imageLock);
            free(headers);
            continue;
        }
        size_t index = 0;
        for (struct LHImageRecord *record = imageRecords; record; record = record->next)
            headers[index++] = record->header;
        pthread_mutex_unlock(&imageLock);
        *count = index;
        return headers;
    }
}

// 裸 header 只作匹配；重新打开路径并核对身份后才读取镜像内存。
struct libhooker_image *LHOpenImageForHeader(const void *header) {
    if (!header) return NULL;
    size_t count = 0;
    char **paths = LHCopyImagePaths(header, &count);
    struct libhooker_image *image = count ? LHOpenLoadedImage(paths[0]) : NULL;
    free(paths);
    if (image && image->imageHeader != header) { LHCloseImage(image); image = NULL; }
    return image;
}
