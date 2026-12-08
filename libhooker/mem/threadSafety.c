// 提交内存补丁前补齐枚举期间新建的线程；不改写线程寄存器或返回地址。
#include "threadSafety.h"
#include <mach/arm/thread_status.h>
#include <stdatomic.h>

#define LH_THREAD_SNAPSHOT_LIMIT 8
#define LH_THREAD_TABLE_MINIMUM 16
#define LH_THREAD_RESUME_ATTEMPTS 3

static atomic_bool LHThreadWarmupDone;

// 端口名混合后取低位；只做整数运算，暂停区内不调用任何库函数。
static inline uint32_t LHThreadSlot(thread_t thread, uint32_t mask) {
    uint32_t hash = (uint32_t)thread * 0x9e3779b1U;
    hash ^= hash >> 15;
    return hash & mask;
}

// 持有的发送权保持端口名称稳定，后续快照中的同一线程不重复暂停；哈希查找为 O(1)。
static bool LHThreadAlreadyPaused(const struct LHThreadPause *pause, thread_t thread) {
    if (!pause->table || thread == MACH_PORT_NULL) return false;
    for (uint32_t slot = LHThreadSlot(thread, pause->tableMask);; slot = (slot + 1) & pause->tableMask) {
        thread_t entry = pause->table[slot];
        if (entry == thread) return true;
        if (entry == MACH_PORT_NULL) return false;
    }
}

// 调用者保证 count < capacity <= tableMask / 2，线性探测必有空槽。
static void LHThreadTableInsert(struct LHThreadPause *pause, thread_t thread) {
    uint32_t slot = LHThreadSlot(thread, pause->tableMask);
    while (pause->table[slot] != MACH_PORT_NULL && pause->table[slot] != thread)
        slot = (slot + 1) & pause->tableMask;
    pause->table[slot] = thread;
}

// 只用 VM 接口扩容，逐项复制并重建哈希表，避免暂停期间进入堆分配器或首次调用 memcpy。
static bool LHReserveThreadList(struct LHThreadPause *pause, mach_msg_type_number_t count) {
    if (count <= pause->capacity) return true;
    uint32_t tableSize = LH_THREAD_TABLE_MINIMUM;
    while (tableSize / 2 < count) {
        if (tableSize > UINT32_MAX / 4) return false;
        tableSize <<= 1;
    }
    mach_msg_type_number_t capacity = tableSize / 2;
    size_t entries = (size_t)capacity + tableSize;
    if (entries > SIZE_MAX / sizeof(thread_t)) return false;
    size_t required = entries * sizeof(thread_t);
    size_t pageSize = vm_page_size;
    if (!pageSize || required > SIZE_MAX - (pageSize - 1)) return false;
    vm_size_t allocationSize = (required + pageSize - 1) / pageSize * pageSize;
    vm_address_t allocation = 0;
    if (vm_allocate(mach_task_self(), &allocation, allocationSize, VM_FLAGS_ANYWHERE) != KERN_SUCCESS) return false;
    // vm_allocate 返回清零页，哈希表初始即全部为空槽。
    volatile thread_t *destination = (volatile thread_t *)allocation;
    const volatile thread_t *source = pause->threads;
    for (mach_msg_type_number_t i = 0; i < pause->count; i++) destination[i] = source[i];
    if (pause->threads) vm_deallocate(mach_task_self(), (vm_address_t)pause->threads, pause->allocationSize);
    pause->threads = (thread_act_array_t)allocation;
    pause->allocationSize = allocationSize;
    pause->capacity = capacity;
    pause->table = (thread_t *)allocation + capacity;
    pause->tableMask = tableSize - 1;
    for (mach_msg_type_number_t i = 0; i < pause->count; i++) LHThreadTableInsert(pause, pause->threads[i]);
    return true;
}

// 释放本轮未转交给累计列表的发送权，以及内核分配的快照数组。
static void LHReleaseThreadSnapshot(thread_act_array_t threads, mach_msg_type_number_t count) {
    for (mach_msg_type_number_t i = 0; i < count; i++)
        if (threads[i] != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), threads[i]);
    if (threads) vm_deallocate(mach_task_self(), (vm_address_t)threads, (vm_size_t)count * sizeof(thread_t));
}

// 清空累计状态；诊断字段只由 LHResumeThreads 在每次调用开头重置。
static void LHClearThreadPause(struct LHThreadPause *pause) {
    pause->threads = NULL;
    pause->count = 0;
    pause->allocationSize = 0;
    pause->capacity = 0;
    pause->table = NULL;
    pause->tableMask = 0;
}

// 线程已退出或端口已失效，均无需恢复。
static bool LHThreadGone(kern_return_t result) {
    return result == KERN_TERMINATED || result == KERN_INVALID_ARGUMENT || result == MACH_SEND_INVALID_DEST;
}

// 暂停后继续枚举，直到没有新线程；达到上限或任何非终止错误时完整恢复。
bool LHPauseThreads(struct LHThreadPause *pause) {
    LHClearThreadPause(pause);
    pause->resumeFailures = 0;
    pause->resumeError = KERN_SUCCESS;
    if (!LHPrepareMemory()) return false;
    thread_t current = mach_thread_self();
    // 预热只需在进程内做一次：首次解析发生后，这些接口的入口地址不会再变化。
    if (!atomic_load_explicit(&LHThreadWarmupDone, memory_order_acquire)) {
        // 多指令入口预检会调用此接口，首次解析必须发生在线程暂停之前。
        arm_thread_state64_t state;
        mach_msg_type_number_t stateCount = ARM_THREAD_STATE64_COUNT;
        thread_get_state(current, ARM_THREAD_STATE64, (thread_state_t)&state, &stateCount);
        // 恢复的首次解析也不能留到暂停区；空端口只返回错误，不改变任何线程。
        thread_resume(MACH_PORT_NULL);
        // 后续快照会在暂停区释放，先解析这两个释放接口；零长度 VM 释放不改动映射。
        mach_port_deallocate(mach_task_self(), mach_thread_self());
        vm_deallocate(mach_task_self(), 0, 0);
        atomic_store_explicit(&LHThreadWarmupDone, true, memory_order_release);
    }
    bool success = false;
    for (unsigned round = 0; round < LH_THREAD_SNAPSHOT_LIMIT; round++) {
        thread_act_array_t snapshot = NULL;
        mach_msg_type_number_t count = 0;
        kern_return_t kr = task_threads(mach_task_self(), &snapshot, &count);
        if (kr != KERN_SUCCESS) break;
        mach_msg_type_number_t newCount = 0;
        for (mach_msg_type_number_t i = 0; i < count; i++)
            if (snapshot[i] != current && !LHThreadAlreadyPaused(pause, snapshot[i])) newCount++;
        if (!newCount) {
            LHReleaseThreadSnapshot(snapshot, count);
            success = true;
            break;
        }
        if (newCount > UINT32_MAX - pause->count || !LHReserveThreadList(pause, pause->count + newCount)) {
            LHReleaseThreadSnapshot(snapshot, count);
            break;
        }
        bool failed = false;
        for (mach_msg_type_number_t i = 0; i < count; i++) {
            thread_t thread = snapshot[i];
            if (thread == current || LHThreadAlreadyPaused(pause, thread)) continue;
            kr = thread_suspend(thread);
            if (kr == KERN_SUCCESS) {
                pause->threads[pause->count++] = thread;
                LHThreadTableInsert(pause, thread);
                snapshot[i] = MACH_PORT_NULL; // 发送权随线程转入累计列表。
            } else if (!LHThreadGone(kr)) {
                failed = true;
                break;
            }
        }
        LHReleaseThreadSnapshot(snapshot, count);
        if (failed) break;
        // 即使新线程已终止也要重查，它可能在终止之前创建了未列入快照的子线程。
    }
    mach_port_deallocate(mach_task_self(), current);
    if (!success) LHResumeThreads(pause);
    return success;
}

// 每个成功暂停的线程只恢复一次；可重试的错误有限重试，其余非终止错误计数并保留错误码。
void LHResumeThreads(struct LHThreadPause *pause) {
    pause->resumeFailures = 0;
    pause->resumeError = KERN_SUCCESS;
    for (mach_msg_type_number_t i = 0; i < pause->count; i++) {
        if (pause->threads[i] == MACH_PORT_NULL) continue;
        kern_return_t kr = KERN_SUCCESS;
        // 失败的 thread_resume 不改变暂停计数，重试不会多减一次。
        for (unsigned attempt = 0; attempt < LH_THREAD_RESUME_ATTEMPTS; attempt++) {
            kr = thread_resume(pause->threads[i]);
            if (kr == KERN_SUCCESS || LHThreadGone(kr)) break;
        }
        if (kr != KERN_SUCCESS && !LHThreadGone(kr)) {
            pause->resumeFailures++;
            pause->resumeError = kr;
        }
    }
    for (mach_msg_type_number_t i = 0; i < pause->count; i++) {
        if (pause->threads[i] != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), pause->threads[i]);
    }
    if (pause->threads) vm_deallocate(mach_task_self(), (vm_address_t)pause->threads, pause->allocationSize);
    LHClearThreadPause(pause);
}
