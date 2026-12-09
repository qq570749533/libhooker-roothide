//
//  CoreServices.m
//  libhooker configurator
//
//  Created by CoolStar on 1/25/21.
//  Copyright © 2021 coolstar. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "CoreServices.h"
#if LHC_ROOTHIDE
#import <roothide/roothide.h>
#endif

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
