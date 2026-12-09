//
//  CoreServices.h
//  libhooker configurator
//
//  Created by CoolStar on 1/25/21.
//  Copyright © 2021 coolstar. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <CoreServices/CoreServices.h>

#ifndef CoreServices_h
#define CoreServices_h

// RootHide resolves its randomized bootstrap through libroothide, never a path scan.
FOUNDATION_EXPORT NSString * _Nonnull LHRootPath(NSString * _Nonnull path);
FOUNDATION_EXPORT NSString * _Nonnull LHRootFSPath(NSString * _Nonnull path);
/// Runs jbroot(/usr/bin/launchctl) reboot userspace as root (persona override; needs
/// com.apple.private.persona-mgmt). Returns 0 once launchctl was spawned and exited 0, else an errno.
FOUNDATION_EXPORT int LHRebootUserspace(void);

@interface LSApplicationProxy : NSObject
- (nullable NSURL *)bundleURL;
- (nullable NSString *)localizedName;
- (nullable NSString *)applicationIdentifier;
- (nullable NSString *)_boundApplicationIdentifier;
@end

@interface LSApplicationProxy (libhooker)
- (nullable NSString *)LHIdentifier;
@end

// App extensions (PlugIns/*.appex, iOS 16 Extensions/*.appex). These wrap private
// LaunchServices API with respondsToSelector: checks and return nil/empty when the
// running iOS version lacks a selector; callers also scan the bundle as a fallback.
/// Real bundle URLs of the extensions LaunchServices registers for an installed app
/// (plugInKitPlugins + VPNPlugins).
FOUNDATION_EXPORT NSArray<NSURL *> * _Nonnull LHApplicationExtensionURLs(NSString * _Nonnull applicationIdentifier);
/// Bundle identifier of the app that contains a registered extension, or nil.
FOUNDATION_EXPORT NSString * _Nullable LHExtensionContainingApplication(NSString * _Nonnull extensionIdentifier);
/// Real bundle URL of an installed app, or nil.
FOUNDATION_EXPORT NSURL * _Nullable LHApplicationBundleURL(NSString * _Nonnull applicationIdentifier);

@interface LSApplicationWorkspace : NSObject
+ (nonnull instancetype)defaultWorkspace;
- (nonnull NSArray<LSApplicationProxy *> *)allInstalledApplications;
@end

#endif /* CoreServices_h */
