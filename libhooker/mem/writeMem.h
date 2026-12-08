//
//  writeMem.h
//  libhooker
//
//  Created by CoolStar on 2/12/20.
//  Copyright © 2020 CoolStar. All rights reserved.
//

#ifndef writeMem_h
#define writeMem_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

bool LHMarkMemoryWriteable(void *data);
bool LHMarkMemoryExecutable(void *data);
bool LHExecMemory(void **page, void *data, size_t size);
bool LHWriteMemoryInternal(void *destination, const void *data, size_t size);

#ifdef LH_ROOTHIDE
// 提交分段计时（mach_absolute_time 计数，补丁另记线程 CPU 纳秒），仅供 debug 日志定位慢点。
struct LHBackendTimings {
    uint64_t regionTicks, patchTicks, patchCPUNanoseconds, restoreTicks, icacheTicks;
    unsigned regionCalls, patchCalls, protectCalls;
    uint64_t patchBytes;
};
// 取出并清零累计值；调用者持有事务锁。
__attribute__((visibility("hidden"))) void LHTakeBackendTimings(struct LHBackendTimings *timings);
__attribute__((visibility("hidden"))) bool LHGetMemoryProtection(uintptr_t page, uint32_t *protection);
__attribute__((visibility("hidden"))) bool LHCommitMemoryRanges(uintptr_t page, const void *data,
    size_t size, const uint8_t *mask, uint32_t protection);
__attribute__((visibility("hidden"))) bool LHRestoreMemoryRanges(uintptr_t page, const void *original,
    size_t size, const uint8_t *mask, uint32_t protection, void *scratch);
#endif

#ifdef __cplusplus
}
#endif

#endif /* writeMem_h */
