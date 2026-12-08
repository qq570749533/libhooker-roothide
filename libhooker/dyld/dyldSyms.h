//
//  dyldSyms.h
//  libhooker
//
//  Created by CoolStar on 8/17/19.
//  Copyright © 2019 CoolStar. All rights reserved.
//
#include <stdint.h>
#ifndef LIBHOOKER_PRIVATE
#define LIBHOOKER_PRIVATE
#endif
#include "libhooker.h"

#ifndef dyldSyms_h
#define dyldSyms_h

#if DEBUG
const struct dyld_all_image_infos *dyld_get_all_image_infos(void);
const struct dyld_cache_header *getDyldCacheHeader(void);
void loadSharedCache(void);
void inspectDyld(void);
#endif

struct libhooker_image {
    const void *imageHeader;
    uintptr_t slide;
    void *dyldHandle;
};

struct dyld_symbol_cache_info {
    uint64_t localSymbolsOffset;
    uint64_t localSymbolsSize;
};

uintptr_t LHImageSlide(const void *image);

struct libhooker_image *LHOpenImage(const char *path);
void LHCloseImage(struct libhooker_image *libhookerImage);

// 内部查询入口持有镜像引用；裸 header 只用于身份匹配，不能直接解引用。
struct libhooker_image *LHOpenLoadedImage(const char *path);
struct libhooker_image *LHOpenImageForHeader(const void *header);
// 复制当次查询的路径；header 为空时包含全部镜像，调用者统一 free 返回值。
char **LHCopyImagePaths(const void *header, size_t *count);

// 复制当前已登记镜像的 header（按加载顺序），调用者 free 返回值。
const void **LHCopyImageHeaders(size_t *count);
// 共享缓存镜像专用：不持有 dyld 引用，直接查内存符号表，可选再查本地符号区。
bool LHFindCacheImageSymbols(const void *header, const char **names, void **results, size_t count, bool searchLocal);
// 与 LHFindSymbols 相同，但不读取共享缓存本地符号区。
bool LHFindSymbolsInMemory(struct libhooker_image *image, const char **names, void **results, size_t count);

bool LHFindSymbols(struct libhooker_image *libhookerImage,
                  const char **symbolNames,
                  void **searchSyms,
                  size_t searchSymCount);

#if LIBHOOKER_NEXT
const char *LHAddrExecutable(uintptr_t memAddr);
#endif

#endif /* dyldSyms_h */
