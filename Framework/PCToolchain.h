/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import <Foundation/Foundation.h>

extern NSString * const PCToolchainsDidChangeNotification;

@interface PCToolchain : NSObject

+ (NSString *)defaultFolder;
+ (NSString *)standardPathForDistribution:(NSString *)distribution
                                  release:(NSString *)release
                             architecture:(NSString *)architecture;

/* Descriptors use the canonical installation path as their machine-local ID.
 * Discovery reads metadata and never sources an installation's shell script. */
+ (NSDictionary *)installationAtPath:(NSString *)path;
+ (NSArray *)installations;
+ (BOOL)registerInstallationAtPath:(NSString *)path;
+ (void)postChange;

+ (NSArray *)setupArgumentsForDistribution:(NSString *)distribution
                                   release:(NSString *)release
                              architecture:(NSString *)architecture
                                    folder:(NSString *)folder;

/* make-toolchain.sh's theme step alone, for an installation that is there:
 * GTK4Native and the GNUstepThemes themes built into it again. */
+ (NSArray *)themeArgumentsForInstallation:(NSDictionary *)installation;
/* The themes built into an installation (its gnustep-theme-*.pc files). */
+ (NSArray *)themesAtPath:(NSString *)path;

/* Setup and Build can use different installations at the same time. */
+ (BOOL)beginSetupAtPath:(NSString *)path;
+ (void)endSetupAtPath:(NSString *)path;
+ (BOOL)beginBuildAtPath:(NSString *)path;
+ (void)endBuildAtPath:(NSString *)path;
+ (BOOL)isSettingUpAtPath:(NSString *)path;
@end
