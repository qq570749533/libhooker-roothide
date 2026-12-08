//
//  funcHook.h
//  libhooker
//
//  Created by CoolStar on 2/24/20.
//  Copyright © 2020 CoolStar. All rights reserved.
//

#ifndef funcHook_h
#define funcHook_h

#ifndef LIBHOOKER_PRIVATE
#define LIBHOOKER_PRIVATE
#endif
#include "libhooker.h"

struct LHFunctionHookOld {
    void *function;
    void *replacement;
    void *oldptr;
    enum LHOptions options;
    int jmp_reg;
};

// 与 LHHookFunctions 相同；caller 为发起 Hook 的代码地址，仅用于 debug 日志定位调用者镜像。
__attribute__((visibility("hidden"))) int LHHookFunctionsFromCaller(const struct LHFunctionHook *hooks, int count,
    const void *caller);

#endif /* funcHook_h */
