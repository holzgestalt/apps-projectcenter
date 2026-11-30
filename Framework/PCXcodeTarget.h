/*
 PCXcodeTarget.h

 A target of an Xcode project, as +[PCXcodeProject
 overviewOfProjectAtPath:error:] reads it: its name, how it is built (its
 SDK), and its build settings, which it can change.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import <Foundation/Foundation.h>
#import "PCDeploymentTypes.h"

/* The SDK of build settings: those of a target's configurations. */
extern PCTargetSDK PCTargetSDKOfBuildSettings(NSArray *settingsList);

@interface PCXcodeTarget : NSObject
{
  NSDictionary *entry;
}

/* entry is a target of the overview: {Name, Identifier, Kind, ProductType,
 * ProductName, Configurations, ...}. nil for nil. */
+ (instancetype)targetWithOverviewEntry:(NSDictionary *)anEntry;
/* All targets of an overview, in its order. */
+ (NSArray *)targetsOfOverview:(NSDictionary *)overview;
/* The first target of an overview that builds with GNUstep, or nil. */
+ (instancetype)GNUstepTargetOfOverview:(NSDictionary *)overview;
/* The target named so in the project at path (the .xcodeproj), or nil. */
+ (instancetype)targetNamed:(NSString *)name ofProjectAtPath:(NSString *)path;

- (NSDictionary *)overviewEntry;
- (NSString *)name;
/* Its identifier in project.pbxproj. */
- (NSString *)identifier;
- (NSString *)productType;
- (NSString *)productName;
- (BOOL)isApplication;
/* [{Name, Identifier, Base, Settings}], as the overview has them. */
- (NSArray *)configurations;

/* gnustep for a target whose SDKROOT or SUPPORTED_PLATFORMS is gnustep in
 * any configuration, else macosx: the systems a GNUstep target is packaged
 * for are its Deployment's. */
- (PCTargetSDK)SDK;
- (BOOL)buildsWithGNUstep;

/* A build setting: the Release configuration's, else the first
 * configuration's that has it; a list is joined with spaces. nil if none
 * has it. Only the target's own settings, not the project's. */
- (NSString *)buildSetting:(NSString *)key;

/* The same target as the project file at path has it now, so a change
 * reads what earlier ones wrote; self if it is not there. */
- (PCXcodeTarget *)reloadedFromProjectAtPath:(NSString *)path;

/* Sets (empty or nil: removes) a build setting in every configuration. */
- (BOOL)setBuildSetting:(NSString *)key
                     to:(NSString *)value
        ofProjectAtPath:(NSString *)path
                  error:(NSString **)error;
/* Makes the target build with an SDK, in every configuration: gnustep sets
 * SDKROOT and SUPPORTED_PLATFORMS to gnustep; macosx removes both, so the
 * project's SDK applies, or sets SDKROOT to macosx where the project has
 * another. Other SDKs are refused. */
- (BOOL)setSDK:(PCTargetSDK)sdk
ofProjectAtPath:(NSString *)path
         error:(NSString **)error;

@end
