//
//  CoreServices.m
//  libhooker configurator
//
//  Created by CoolStar on 1/25/21.
//  Copyright © 2021 coolstar. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "CoreServices.h"
#import <spawn.h>
#import <sys/wait.h>
#import <errno.h>
#if LHC_ROOTHIDE
#import <roothide/roothide.h>
#endif

// Private libsystem_kernel SPI (xnu bsd/sys/spawn_internal.h), used by jailbreak package managers.
#define LH_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t *__restrict, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t *__restrict, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t *__restrict, gid_t);
extern char **environ;

NSString *LHRootPath(NSString *path) {
#if LHC_ROOTHIDE
    return jbroot(path);
#else
    return path;
#endif
}

NSString *LHRootFSPath(NSString *path) {
#if LHC_ROOTHIDE
    return rootfs(path);
#else
    return path;
#endif
}

int LHRebootUserspace(void) {
    NSString *launchctl = LHRootPath(@"/usr/bin/launchctl");
    if (access(launchctl.fileSystemRepresentation, X_OK) != 0) return errno ? errno : ENOENT;
    posix_spawnattr_t attr;
    int code = posix_spawnattr_init(&attr);
    if (code) return code;
    // Without the root persona launchctl would run as mobile and fail with a misleading error.
    code = posix_spawnattr_set_persona_np(&attr, 99, LH_POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    if (!code) code = posix_spawnattr_set_persona_uid_np(&attr, 0);
    if (!code) code = posix_spawnattr_set_persona_gid_np(&attr, 0);
    if (code) {
        posix_spawnattr_destroy(&attr);
        return code;
    }
    const char *argv[] = {"launchctl", "reboot", "userspace", NULL};
    pid_t pid = 0;
    code = posix_spawn(&pid, launchctl.fileSystemRepresentation, NULL, &attr, (char *const *)argv, environ);
    posix_spawnattr_destroy(&attr);
    if (code) return code;
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return errno;
    }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : EPERM;
}

@implementation LSApplicationProxy (libhooker)
- (NSString *)LHIdentifier {
    if ([self respondsToSelector:@selector(_boundApplicationIdentifier)]) {
        NSString *identifier = [self _boundApplicationIdentifier];
        if (identifier.length) return identifier;
    }
    return [self applicationIdentifier];
}
@end

static id LHCall(id target, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (!target || ![target respondsToSelector:selector]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [target performSelector:selector];
#pragma clang diagnostic pop
}

static id LHProxy(NSString *className, NSString *selectorName, NSString *identifier) {
    Class proxyClass = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    if (!proxyClass || !identifier.length || ![proxyClass respondsToSelector:selector]) return nil;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [proxyClass performSelector:selector withObject:identifier];
#pragma clang diagnostic pop
}

NSURL *LHApplicationBundleURL(NSString *applicationIdentifier) {
    id url = LHCall(LHProxy(@"LSApplicationProxy", @"applicationProxyForIdentifier:", applicationIdentifier), @"bundleURL");
    return [url isKindOfClass:NSURL.class] ? url : nil;
}

NSArray<NSURL *> *LHApplicationExtensionURLs(NSString *applicationIdentifier) {
    id app = LHProxy(@"LSApplicationProxy", @"applicationProxyForIdentifier:", applicationIdentifier);
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *key in @[@"plugInKitPlugins", @"VPNPlugins"]) {
        id plugins = LHCall(app, key);
        if (![plugins isKindOfClass:NSArray.class]) continue;
        for (id plugin in plugins) {
            id url = LHCall(plugin, @"bundleURL");
            if ([url isKindOfClass:NSURL.class]) [urls addObject:url];
        }
    }
    return urls;
}

NSString *LHExtensionContainingApplication(NSString *extensionIdentifier) {
    id plugin = LHProxy(@"LSPlugInKitProxy", @"pluginKitProxyForIdentifier:", extensionIdentifier);
    id container = LHCall(plugin, @"containingBundle");
    if (!container) return nil;
    id identifier = [container isKindOfClass:NSClassFromString(@"LSApplicationProxy")]
        ? [(LSApplicationProxy *)container LHIdentifier] : LHCall(container, @"bundleIdentifier");
    return [identifier isKindOfClass:NSString.class] && [identifier length] ? identifier : nil;
}
