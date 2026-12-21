/*
 PCXcodeTarget.m

 A target of an Xcode project: its name, its SDK and its build settings.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCXcodeTarget.h"
#import "PCXcodeProject.h"

PCTargetSDK PCTargetSDKOfBuildSettings(NSArray *settingsList)
{
  for (NSDictionary *settings in settingsList)
  {
    id sdk = [settings objectForKey:@"SDKROOT"];
    id platforms = [settings objectForKey:@"SUPPORTED_PLATFORMS"];

    if ([sdk isKindOfClass:[NSString class]] && [[sdk lowercaseString] isEqual:PCTargetSDKGNUstep])
    {
      return PCTargetSDKGNUstep;
    }
    if ([platforms isKindOfClass:[NSString class]])
    {
      platforms = [platforms componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    }
    if ([platforms isKindOfClass:[NSArray class]] && [platforms containsObject:PCTargetSDKGNUstep])
    {
      return PCTargetSDKGNUstep;
    }
  }
  return PCTargetSDKMacOS;
}

@implementation PCXcodeTarget

+ (instancetype)targetWithOverviewEntry:(NSDictionary *)anEntry
{
  PCXcodeTarget *target;

  if (![anEntry isKindOfClass:[NSDictionary class]]) return nil;
  target = [[[self alloc] init] autorelease];
  target->entry = [anEntry copy];
  return target;
}

+ (NSArray *)targetsOfOverview:(NSDictionary *)overview
{
  NSMutableArray *targets = [NSMutableArray array];

  for (NSDictionary *anEntry in [overview objectForKey:@"Targets"])
  {
    [targets addObject:[self targetWithOverviewEntry:anEntry]];
  }
  return targets;
}

+ (instancetype)GNUstepTargetOfOverview:(NSDictionary *)overview
{
  for (PCXcodeTarget *target in [self targetsOfOverview:overview])
  {
    if ([target buildsWithGNUstep]) return target;
  }
  return nil;
}

+ (instancetype)targetNamed:(NSString *)name ofProjectAtPath:(NSString *)path
{
  if (path == nil || name == nil) return nil;
  for (PCXcodeTarget *target in [self targetsOfOverview:[PCXcodeProject overviewOfProjectAtPath:path error:NULL]])
  {
    if ([[target name] isEqual:name]) return target;
  }
  return nil;
}

- (void)dealloc
{
  [entry release];
  [super dealloc];
}

- (BOOL)isEqual:(id)other
{
  return [other isKindOfClass:[PCXcodeTarget class]] && [entry isEqual:[other overviewEntry]];
}

- (NSUInteger)hash
{
  return [[self identifier] hash];
}

- (NSString *)description
{
  return [NSString stringWithFormat:@"<%@ %@ (%@)>", [self class], [self name], [self SDK]];
}

- (NSDictionary *)overviewEntry { return entry; }
- (NSString *)name { return [entry objectForKey:@"Name"]; }
- (NSString *)identifier { return [entry objectForKey:@"Identifier"]; }
- (NSString *)productType { return [entry objectForKey:@"ProductType"]; }
- (NSString *)productName { return [entry objectForKey:@"ProductName"]; }
- (NSArray *)configurations { return [entry objectForKey:@"Configurations"]; }

/* A configuration's settings as Xcode resolves them, with the project's and
 * the xcconfig files' (see +[PCXcodeProject overviewOfProjectAtPath:error:]). */
static NSDictionary *Resolved(NSDictionary *configuration)
{
  return [configuration objectForKey:@"ResolvedSettings"] ?: [configuration objectForKey:@"Settings"];
}

- (BOOL)isApplication
{
  return [[self productType] hasPrefix:@"com.apple.product-type.application"];
}

- (PCTargetSDK)SDK
{
  NSMutableArray *settings = [NSMutableArray array];

  for (NSDictionary *configuration in [self configurations])
  {
    if (Resolved(configuration)) [settings addObject:Resolved(configuration)];
  }
  return PCTargetSDKOfBuildSettings(settings);
}

- (BOOL)buildsWithGNUstep
{
  return [[self SDK] isEqual:PCTargetSDKGNUstep];
}

- (NSString *)buildSetting:(NSString *)key
{
  NSArray *configurations = [self configurations];
  id      value = nil;

  /* Release first: the configuration Archive builds. */
  for (NSDictionary *configuration in configurations)
  {
    if ([[configuration objectForKey:@"Name"] isEqual:@"Release"])
    {
      value = [[configuration objectForKey:@"Settings"] objectForKey:key];
    }
  }
  for (NSDictionary *configuration in configurations)
  {
    if (value == nil) value = [[configuration objectForKey:@"Settings"] objectForKey:key];
  }
  if ([value isKindOfClass:[NSArray class]]) value = [value componentsJoinedByString:@" "];
  return [value isKindOfClass:[NSString class]] ? value : nil;
}

- (PCXcodeTarget *)reloadedFromProjectAtPath:(NSString *)path
{
  for (PCXcodeTarget *target in [PCXcodeTarget targetsOfOverview:
                                 [PCXcodeProject overviewOfProjectAtPath:path error:NULL]])
  {
    if ([[target identifier] isEqual:[self identifier]]) return target;
  }
  return self;
}

/* The identifiers of its configurations, or nil with an error. */
- (NSArray *)_configurationIdentifiers:(NSString **)error
{
  NSArray *identifiers = [[self configurations] valueForKey:@"Identifier"];

  if ([identifiers count] == 0)
  {
    if (error) *error = [NSString stringWithFormat:@"The target %@ has no build configurations.", [self name]];
    return nil;
  }
  return identifiers;
}

- (BOOL)setBuildSetting:(NSString *)key
                     to:(NSString *)value
        ofProjectAtPath:(NSString *)path
                  error:(NSString **)error
{
  NSArray *identifiers = [self _configurationIdentifiers:error];

  if (identifiers == nil) return NO;
  return [PCXcodeProject setBuildSetting:key to:([value length] ? value : nil) inConfigurations:identifiers
                         ofProjectAtPath:path error:error];
}

- (BOOL)setSDK:(PCTargetSDK)sdk
ofProjectAtPath:(NSString *)path
         error:(NSString **)error
{
  BOOL    gnustep = [sdk isEqual:PCTargetSDKGNUstep];
  id      sdkroot = PCTargetSDKGNUstep;
  NSArray *identifiers;

  if (!gnustep && ![sdk isEqual:PCTargetSDKMacOS])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not an SDK a target can be set to.", sdk];
    return NO;
  }
  identifiers = [self _configurationIdentifiers:error];
  if (identifiers == nil) return NO;
  if (!gnustep)
  {
    /* The project's SDK applies again, unless it is another one. */
    NSDictionary *overview = [PCXcodeProject overviewOfProjectAtPath:path error:error];

    if (overview == nil) return NO;
    sdkroot = PCTargetSDKMacOS;
    for (NSDictionary *configuration in [overview objectForKey:@"Configurations"])
    {
      id projectSDK = [Resolved(configuration) objectForKey:@"SDKROOT"];

      if ([projectSDK isKindOfClass:[NSString class]] && [[projectSDK lowercaseString] isEqual:PCTargetSDKMacOS])
      {
        sdkroot = [NSNull null];
      }
    }
  }
  return [PCXcodeProject setBuildSettings:@{@"SDKROOT": sdkroot,
                                            @"SUPPORTED_PLATFORMS": gnustep ? (id)PCTargetSDKGNUstep : [NSNull null]}
                         inConfigurations:identifiers ofProjectAtPath:path error:error];
}

@end
