#ifndef LH_THREAD_SAFETY_H
#define LH_THREAD_SAFETY_H
#include <stdbool.h>
#include <stdint.h>
#include <mach/mach.h>
#ifdef __cplusplus
extern "C" {
#endif
struct LHThreadPause {
    thread_act_array_t threads;
    mach_msg_type_number_t count;
    // 累计列表与成员哈希表共用一次 VM 分配，恢复时释放完整容量。
    vm_size_t allocationSize;
    mach_msg_type_number_t capacity;
    // 开放寻址表，空槽为 MACH_PORT_NULL；容量至少为列表上限的两倍。
    thread_t *table;
    uint32_t tableMask;
    // 最近一次 LHResumeThreads 中非终止类恢复错误的次数与最后一个错误码，供恢复后诊断。
    unsigned resumeFailures;
    kern_return_t resumeError;
};
bool LHPrepareMemory(void);
bool LHPauseThreads(struct LHThreadPause *pause);
void LHResumeThreads(struct LHThreadPause *pause);
#ifdef __cplusplus
}
#endif
#endif
