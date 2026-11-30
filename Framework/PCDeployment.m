/*
 PCDeployment.m

 Deployment of an Xcode project: the platforms that Archive builds
 shippable applications for, and the scripts that build and package them.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCDeployment.h"
#import "PCXcodeProject.h"

#ifndef _WIN32
#include <sys/utsname.h>
#endif


// --- Kinds and their settings

static NSDictionary *Kind(NSString *kind, NSString *title, NSString *summary, NSString *platform)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:kind, @"Kind", title, @"Title",
          summary, @"Summary", platform, @"Platform", nil];
}

static NSDictionary *Section(NSString *title)
{
  return [NSDictionary dictionaryWithObject:title forKey:@"Section"];
}

static NSDictionary *Text(NSString *key, NSString *title, NSString *help)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:key, @"Key", title, @"Title", @"Text", @"Type",
          help, @"Help", nil];
}

static NSDictionary *Check(NSString *key, NSString *title, NSString *help)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:key, @"Key", title, @"Title", @"Check", @"Type",
          help, @"Help", nil];
}

static NSDictionary *Choice(NSString *key, NSString *title, NSArray *choices, NSString *help)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:key, @"Key", title, @"Title", @"Choice", @"Type",
          choices, @"Choices", help, @"Help", nil];
}

/* The GNUstep theme a platform's application is built and run with: the
 * editor offers the installed ones. Empty is the application's own default.
 * There is no Native: a Mac target, built with Xcode, has the native UI. */
static NSDictionary *ThemeField(void)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:@"Theme", @"Key", @"Theme", @"Title", @"Theme", @"Type",
          @"The GNUstep theme the application is built with for this platform (Archive), and run "
          @"with when Build and Run use this computer's GNUstep on this system. Application "
          @"Default uses the application's own default. Rebuild after changing it.", @"Help", nil];
}

static NSArray *Architectures(NSString *kind)
{
  if ([kind isEqual:@"Debian"]) return @[@"amd64", @"arm64", @"armhf", @"i386", @"riscv64"];
  if ([kind isEqual:@"Windows"]) return @[@"x86_64", @"i686"];
  return @[@"x86_64", @"aarch64"];
}

/* The name of a machine (as uname says it) in a kind's packages. */
static NSString *ArchitectureOfMachine(NSString *kind, NSString *machine)
{
  BOOL arm64 = [machine isEqual:@"arm64"] || [machine isEqual:@"aarch64"];
  BOOL x86 = [machine isEqual:@"i386"] || [machine isEqual:@"i686"];

  if ([kind isEqual:@"Debian"])
  {
    if ([machine isEqual:@"x86_64"]) return @"amd64";
    if (arm64) return @"arm64";
    if ([machine hasPrefix:@"armv7"]) return @"armhf";
    if (x86) return @"i386";
    return machine;
  }
  if (arm64) return @"aarch64";
  if (x86) return @"i686";
  return machine;
}

/* docker run --platform for an architecture of any kind. */
static NSString *ContainerPlatform(NSString *architecture)
{
  NSDictionary *platforms = @{
    @"amd64": @"linux/amd64",
    @"x86_64": @"linux/amd64",
    @"arm64": @"linux/arm64",
    @"aarch64": @"linux/arm64",
    @"armhf": @"linux/arm/v7",
    @"i386": @"linux/386",
    @"i686": @"linux/386",
    @"riscv64": @"linux/riscv64"
  };

  return [platforms objectForKey:architecture];
}

/* The distribution of ProjectCenter's cross toolchains for a kind
 * (make-toolchain.sh --distribution), or nil: Debian for Debian packages
 * and Linux tarballs, which run on Debian's glibc, Fedora for RPMs. */
static NSString *ToolchainDistribution(NSString *kind)
{
  if ([kind isEqual:@"Debian"] || [kind isEqual:@"Linux"])
  {
    return @"debian";
  }
  if ([kind isEqual:@"RPM"])
  {
    return @"fedora";
  }
  return nil;
}

/* The architecture of a kind's cross toolchain for one of its
 * architectures (make-toolchain.sh --arch), in its distribution's words,
 * or nil. */
static NSString *ToolchainArchitecture(NSString *kind, NSString *architecture)
{
  NSDictionary *debian = @{@"amd64": @"amd64", @"x86_64": @"amd64", @"arm64": @"arm64", @"aarch64": @"arm64"};
  NSDictionary *fedora = @{@"amd64": @"x86_64", @"x86_64": @"x86_64", @"arm64": @"aarch64", @"aarch64": @"aarch64"};
  NSString     *distribution = ToolchainDistribution(kind);

  if (distribution == nil) return nil;
  return [([distribution isEqual:@"fedora"] ? fedora : debian) objectForKey:architecture];
}

/* The release of the toolchains make-toolchain.sh makes for a distribution. */
static NSString *ToolchainRelease(NSString *distribution)
{
  return [distribution isEqual:@"fedora"] ? @"45" : @"trixie";
}

static BOOL IsGNUstepKind(NSString *kind)
{
  return [kind isEqual:@"Debian"] || [kind isEqual:@"RPM"] || [kind isEqual:@"Linux"]
  || [kind isEqual:@"Windows"];
}

/* ProjectCenter's own image, made from GNUstep-image.Dockerfile. */
static NSString *const OwnImagePrefix = @"projectcenter-gnustep:";

/* The org.gnustep.projectcenter.image label of GNUstep-image.Dockerfile:
 * archive.sh builds the image again when it has another one. Raise both
 * together when what the image holds changes. */
static NSString *const ImageVersion = @"5";

static BOOL IsOwnImage(NSString *image)
{
  return [image hasPrefix:OwnImagePrefix] && [image length] > [OwnImagePrefix length];
}

/* The image a container build runs: ProjectCenter's own once for each
 * platform (projectcenter-gnustep:debian-arm64), as a local image has one
 * platform; others as they are. */
static NSString *ContainerImage(NSString *image, NSString *platform)
{
  NSString *arch;

  if (!IsOwnImage(image) || platform == nil) return image;
  arch = [[platform substringFromIndex:[@"linux/" length]] stringByReplacingOccurrencesOfString:@"/" withString:@""];
  return [NSString stringWithFormat:@"%@-%@", image, [arch isEqual:@"armv7"] ? @"armhf" : arch];
}

/* The files that the scripts use besides themselves, copied next to them
 * into build/Deployment. */
static NSArray *DeploymentResources(void)
{
  return @[@"pc-xcode-build.py", @"GNUstep-image.Dockerfile", @"gnustep-image.sh"];
}

// --- Shell scripts

/* A word for /bin/sh: single quoted. */
static NSString *SQ(NSString *string)
{
  return [NSString stringWithFormat:@"'%@'", [(string ? string : @"")
                                              stringByReplacingOccurrencesOfString:@"'"
                                              withString:@"'\\''"]];
}

static NSString *Trimmed(id value)
{
  if (![value isKindOfClass:[NSString class]]) return @"";
  return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/* A path inside the project folder as "$ROOT/...", so a script works in the
 * container, which mounts the folder elsewhere; others as they are. */
static NSString *RootPath(NSString *path, NSString *root)
{
  NSString *prefix = [root stringByAppendingString:@"/"];

  if ([path isEqual:root]) return @"\"$ROOT\"";
  if ([path hasPrefix:prefix]) return [@"\"$ROOT\"/" stringByAppendingString:SQ([path substringFromIndex:[prefix length]])];
  return SQ(path);
}

@implementation PCDeployment

+ (NSArray *)kinds
{
  return @[
    Kind(@"macOS", @"macOS", @"Application, as a zip archive or disk image", @"macOS"),
    Kind(@"Debian", @"Debian / Ubuntu", @".deb package", @"Linux"),
    Kind(@"RPM", @"Fedora / openSUSE", @".rpm package", @"Linux"),
    Kind(@"Linux", @"Linux", @".tar.gz archive of the application", @"Linux"),
    Kind(@"Windows", @"Windows", @".zip archive of the application", @"Windows")
  ];
}

+ (NSDictionary *)kindNamed:(NSString *)kind
{
  for (NSDictionary *entry in [self kinds])
  {
    if ([[entry objectForKey:@"Kind"] isEqual:kind])
    {
      return entry;
    }
  }
  return nil;
}

+ (NSArray *)fieldsForKind:(NSString *)kind
{
  NSMutableArray *fields = [NSMutableArray array];
  NSString       *installHelp = @"Where the package installs the application bundle.";

  NSMutableArray *kinds = [NSMutableArray array];

  if ([kind isEqual:@"macOS"])
  {
    /* Everything else comes from the Xcode project and its scheme. */
    [fields addObject:Section(@"Build")];
    [fields addObject:Choice(@"Architectures", @"Architectures",
                             @[@[@"Universal (Apple silicon and Intel)", @""], @[@"Apple silicon (arm64)", @"arm64"],
                               @[@"Intel (x86_64)", @"x86_64"]],
                             @"ARCHS of the target. Universal leaves it to Xcode's standard architectures.")];
    return fields;
  }
  for (NSString *other in [self kindsForPlatform:[[self kindNamed:kind] objectForKey:@"Platform"]])
  {
    [kinds addObject:[NSArray arrayWithObjects:[[self kindNamed:other] objectForKey:@"Title"], other, nil]];
  }
  [fields addObject:Section(@"Distribution")];
  [fields addObject:Choice(@"Kind", @"Distribution", kinds,
                           @"The system Archive packages for, and the kind of file it makes. Settings that the "
                           @"other distribution has too are kept.")];
  [fields addObject:Choice(@"Architectures", @"Architectures",
                           @[@[@"This Computer", @""], @[@"x86_64", @"x86_64"], @[@"aarch64", @"aarch64"],
                             @[@"x86_64 and aarch64", @"x86_64 aarch64"]],
                           @"ARCHS of the target, for all its distributions: Archive packages each "
                           @"distribution once for every architecture.")];
  [fields addObject:Section(@"Build")];
  [fields addObject:Choice(@"Build", @"Build",
                           @[@[@"Native", @"Native"], @[@"Cross Toolchain", @"Toolchain"],
                             @[@"Container", @"Container"]],
                           @"Native builds with this computer's GNUstep; Cross Toolchain with a GNUstep "
                           @"made for the target; Container in a Docker or Podman container.")];
  [fields addObject:ThemeField()];
  [fields addObject:Text(@"Configuration", @"Configuration",
                         @"Debug builds with debug=yes, any other configuration with debug=no.")];
  [fields addObject:Text(@"Toolchain", @"Toolchain",
                         @"For Cross Toolchain: the folder of GNUstep.sh of a GNUstep installation "
                         @"made for the target. For Debian and Linux, Make Toolchain... makes one "
                         @"(make-toolchain.sh), which is the default once it is there.")];
  if (![kind isEqual:@"Windows"])
  {
    [fields addObject:Text(@"Image", @"Container Image",
                           @"For Container: the image to build in. ProjectCenter's own, projectcenter-gnustep:debian, "
                           @":ubuntu or :fedora, is built once for each architecture when it is missing; any "
                           @"other image needs GNUstep, or a Setup command that installs it.")];
    [fields addObject:Text(@"Setup", @"Container Setup",
                           @"For Container: a shell command run in the container before the build. "
                           @"Empty for an image that has everything.")];
  }
  [fields addObject:Text(@"MakeArguments", @"Make Arguments",
                         @"More arguments for make or the build script, such as \"strip=yes\".")];

  if ([kind isEqual:@"Debian"] || [kind isEqual:@"RPM"])
  {
    BOOL deb = [kind isEqual:@"Debian"];

    [fields addObject:Section(@"Package")];
    [fields addObject:Text(@"PackageName", @"Package Name", @"The name of the package, in lowercase.")];
    [fields addObject:Text(@"Version", @"Version", @"The package version; by default the project's.")];
    if (!deb)
    {
      [fields addObject:Text(@"Release", @"Release", @"The release of this version of the package.")];
      [fields addObject:Text(@"License", @"License", @"The license, such as GPL-2.0-or-later.")];
    }
    else
    {
      [fields addObject:Text(@"Maintainer", @"Maintainer", @"Name and email address, \"Name <address>\".")];
      [fields addObject:Text(@"Section", @"Section", @"The archive section of the package.")];
    }
    [fields addObject:Text(@"Summary", @"Summary", @"One line that describes the application.")];
    [fields addObject:Text(@"Homepage", @"Homepage", @"The application's web site.")];
    [fields addObject:Text(@"Depends", deb ? @"Depends" : @"Requires",
                           @"More packages the application needs, separated by commas.")];
    [fields addObject:Check(@"AutomaticDependencies", @"Find Dependencies",
                            deb ? @"Adds the packages of the libraries the application links, and of "
                            @"GNUstep's back end, where dpkg knows them (Native and Container)."
                            : @"Lets rpmbuild add the libraries the application links.")];
    [fields addObject:Section(@"Installation")];
    [fields addObject:Text(@"InstallFolder", @"Install Folder", installHelp)];
    [fields addObject:Check(@"Launcher", @"Command", @"Installs a command in /usr/bin that starts the application.")];
    [fields addObject:Check(@"IncludeGNUstep", @"Include GNUstep",
                            @"Puts the GNUstep the application is built with (its libraries, back end, resources and tools) "
                           @"inside the bundle, with GNUstep/run to start it: the package needs no GNUstep of its own. "
                           @"Off, it depends on projectcenter-gnustep, which Archive puts next to it.")];
    [fields addObject:Text(@"Categories", @"Menu Categories",
                           @"Categories of the desktop entry, separated by semicolons; empty makes no entry.")];
    [fields addObject:Text(@"Icon", @"Icon", @"A PNG or SVG file of the project for the desktop entry; empty uses the application's icon "
                           @"(the target's App Icon set).")];
  }
  else
  {
    [fields addObject:Section(@"Package")];
    [fields addObject:Text(@"Version", @"Version", @"The version in the file name; by default the project's.")];
    if ([kind isEqual:@"Linux"])
    {
      [fields addObject:Check(@"IncludeGNUstep", @"Include GNUstep",
                              @"Puts the GNUstep the application is built with inside the bundle, with "
                              @"GNUstep/run to start it, so it runs where no GNUstep is installed.")];
    }
    if ([kind isEqual:@"Windows"])
    {
      [fields addObject:Check(@"IncludeLibraries", @"Include DLLs",
                              @"Copies the DLLs the application needs from GNUstep's folders next to it.")];
      [fields addObject:Text(@"LibraryFolders", @"Library Folders",
                             @"More folders to find DLLs in, separated by colons.")];
    }
  }
  [fields addObject:Text(@"FileName", @"File Name", @"The name of the file Archive makes.")];
  return fields;
}

+ (NSSet *)unusedKeysOfDeployment:(NSDictionary *)deployment
{
  NSString     *kind = [deployment objectForKey:@"Kind"];
  NSString     *build = [self valueForKey:@"Build" ofDeployment:deployment project:nil];
  NSMutableSet *keys = [NSMutableSet set];

  if (!IsGNUstepKind(kind)) return keys;
  if (![build isEqual:@"Toolchain"]) [keys addObject:@"Toolchain"];
  if (![build isEqual:@"Container"])
  {
    [keys addObject:@"Image"];
    [keys addObject:@"Setup"];
  }
  return keys;
}

// --- Storage: build settings of the targets

/* Kinds by platform: a Mac target has macOS; a Linux target its
 * distributions. */
+ (NSArray *)kindsForPlatform:(NSString *)platform
{
  NSMutableArray *kinds = [NSMutableArray array];

  for (NSDictionary *entry in [self kinds])
  {
    if ([[entry objectForKey:@"Platform"] isEqual:platform]) {
      [kinds addObject:[entry objectForKey:@"Kind"]];
    }
  }
  return kinds;
}

/* The word for a kind in its build settings, GNUSTEP_<WORD>_<SETTING>. */
static NSString *KindWord(NSString *kind)
{
  if ([kind isEqual:@"Linux"]) return @"TARBALL";
  return [kind uppercaseString];
}

/* PackageName -> PACKAGE_NAME. */
static NSString *SettingWord(NSString *key)
{
  NSMutableString *word = [NSMutableString string];
  NSUInteger      i;

  for (i = 0; i < [key length]; i++)
  {
    unichar c = [key characterAtIndex:i];

    if (i > 0 && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:c]
        && ![[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:[key characterAtIndex:i - 1]])
    {
      [word appendString:@"_"];
    }
    [word appendString:[[NSString stringWithCharacters:&c length:1] uppercaseString]];
  }
  return word;
}

+ (NSString *)buildSettingForKey:(NSString *)key ofKind:(NSString *)kind
{
  if ([key isEqual:@"Architectures"]) return @"ARCHS";
  if ([key isEqual:@"Kind"] || !IsGNUstepKind(kind)) return nil;
  /* Only the kind's own settings; not Name, Enabled, Target... */
  if (![[[self fieldsForKind:kind] valueForKey:@"Key"] containsObject:key]) return nil;
  return [NSString stringWithFormat:@"GNUSTEP_%@_%@", KindWord(kind), SettingWord(key)];
}

+ (NSArray *)distributionsOfTarget:(NSDictionary *)target
{
  NSMutableArray *kinds = [NSMutableArray array];
  NSArray        *known = [self kindsForPlatform:@"Linux"];

  for (NSString *word in [[PCXcodeProject buildSetting:@"GNUSTEP_DISTRIBUTIONS" ofTarget:target]
                          componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]])
  {
    for (NSString *kind in known)
    {
      if (([word caseInsensitiveCompare:kind] == NSOrderedSame
           || [word caseInsensitiveCompare:KindWord(kind)] == NSOrderedSame) && ![kinds containsObject:kind])
      {
        [kinds addObject:kind];
      }
    }
  }
  return kinds;
}

/* A target's ARCHS as the Architectures setting: empty when unset or
 * Xcode's standard set. */
static NSString *TargetArchitectures(NSDictionary *target)
{
  NSString *archs = Trimmed([PCXcodeProject buildSetting:@"ARCHS" ofTarget:target]);

  if ([archs isEqual:@"$(ARCHS_STANDARD)"] || [archs isEqual:@"${ARCHS_STANDARD}"]) return @"";
  return archs ? archs : @"";
}

+ (NSArray *)deploymentsOfTarget:(NSDictionary *)target
{
  NSMutableArray *deployments = [NSMutableArray array];
  if (target == nil) return deployments;

  NSString       *platform = [PCXcodeProject platformOfTarget:target];
  if ([platform isEqual:@"macOS"])
  {
    [deployments addObject:@{
      @"Kind": @"macOS",
      @"Enabled": @"YES",
      @"Target": [target objectForKey:@"Name"],
      @"Architectures": TargetArchitectures(target)
    }];
    return deployments;
  }
  if (![platform isEqual:@"gnustep"]) return deployments;
  for (NSString *kind in [self distributionsOfTarget:target])
  {
    NSMutableDictionary *deployment = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                                       kind, @"Kind", @"YES", @"Enabled", [target objectForKey:@"Name"], @"Target",
                                       TargetArchitectures(target), @"Architectures", nil];

    for (NSDictionary *field in [self fieldsForKind:kind])
    {
      NSString *key = [field objectForKey:@"Key"];
      NSString *setting = key ? [self buildSettingForKey:key ofKind:kind] : nil;
      NSString *value = setting && ![setting isEqual:@"ARCHS"]
        ? [PCXcodeProject buildSetting:setting ofTarget:target] : nil;

      if ([value length]) [deployment setObject:value forKey:key];
    }
    [deployments addObject:deployment];
  }
  return deployments;
}

/* The deployments Archive makes from one of a target: a Linux distribution
 * once for each of its architectures, named "Title (architecture)". */
static NSArray *ArchiveDeployments(NSDictionary *deployment, NSUInteger macTargets)
{
  NSString       *kind = [deployment objectForKey:@"Kind"];
  NSString       *title = [[PCDeployment kindNamed:kind] objectForKey:@"Title"];
  NSMutableArray *result = [NSMutableArray array];
  NSArray        *archs = [Trimmed([deployment objectForKey:@"Architectures"])
                           componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];

  if ([kind isEqual:@"macOS"])
  {
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:deployment];

    [entry setObject:(macTargets > 1 ? [NSString stringWithFormat:@"%@ (%@)", title, [deployment objectForKey:@"Target"]]
                      : title) forKey:@"Name"];
    if ([[deployment objectForKey:@"Architectures"] length])
    {
      [entry setObject:[deployment objectForKey:@"Architectures"] forKey:@"Architecture"];
    }
    [result addObject:entry];
    return result;
  }
  for (NSString *arch in archs)
  {
    NSMutableDictionary *entry;
    NSString            *architecture;

    if (![arch length]) continue;
    entry = [NSMutableDictionary dictionaryWithDictionary:deployment];
    architecture = ArchitectureOfMachine(kind, arch);
    [entry setObject:architecture forKey:@"Architecture"];
    [entry setObject:[NSString stringWithFormat:@"%@ (%@)", title, architecture] forKey:@"Name"];
    [result addObject:entry];
  }
  if ([result count] == 0)
  {
    NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:deployment];
    NSString            *architecture = [PCDeployment defaultValueForKey:@"Architecture" ofDeployment:deployment
                                                                 project:nil];

    [entry setObject:[NSString stringWithFormat:@"%@ (%@)", title, architecture] forKey:@"Name"];
    [result addObject:entry];
  }
  return result;
}

+ (NSArray *)deploymentsOfProjectAtPath:(NSString *)path
{
  NSDictionary   *overview = [PCXcodeProject overviewOfProjectAtPath:path error:NULL];
  NSMutableArray *macTargets = [NSMutableArray array];
  NSMutableArray *deployments = [NSMutableArray array];
  NSArray        *schemes;

  if (![path length]) return deployments;
  schemes = [[PCXcodeProject schemesOfProjectAtPath:path] valueForKey:@"Name"];
  for (NSDictionary *target in [overview objectForKey:@"Targets"])
  {
    if ([[PCXcodeProject platformOfTarget:target] isEqual:@"macOS"]
        && [[target objectForKey:@"ProductType"] hasPrefix:@"com.apple.product-type.application"])
    {
      [macTargets addObject:target];
    }
  }
  for (NSDictionary *target in [overview objectForKey:@"Targets"])
  {
    NSString *platform = [PCXcodeProject platformOfTarget:target];

    if ([platform isEqual:@"macOS"] && ![macTargets containsObject:target]) continue;
    for (NSDictionary *deployment in [self deploymentsOfTarget:target])
    {
      for (NSMutableDictionary *entry in ArchiveDeployments(deployment, [macTargets count]))
      {
        /* A Mac target is archived with its own scheme, where it has one. */
        if ([platform isEqual:@"macOS"] && [schemes containsObject:[target objectForKey:@"Name"]])
        {
          [entry setObject:[target objectForKey:@"Name"] forKey:@"Scheme"];
        }
        [deployments addObject:entry];
      }
    }
  }
  return deployments;
}

+ (NSArray *)deploymentsForProject:(NSDictionary *)project scheme:(NSDictionary *)scheme {
	NSArray *targets = [scheme objectForKey:@"ArchiveTargets"];
	if (targets == nil) {
		NSString *runTarget = [scheme objectForKey:@"RunTarget"];
		targets = runTarget ? @[runTarget] : [scheme objectForKey:@"Targets"];
	}
	NSMutableArray *deployments = [NSMutableArray array];
	BOOL addedMacArchive = NO;
	for (NSDictionary *deployment in [self deploymentsOfProjectAtPath:[project objectForKey:@"XCODE_PROJECT_PATH"]]) {
		if (![targets containsObject:[deployment objectForKey:@"Target"]]) continue;
		if ([[deployment objectForKey:@"Kind"] isEqual:@"macOS"]) {
			if (addedMacArchive) continue;
			NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithDictionary:deployment];
			[entry setObject:[scheme objectForKey:@"Name"] forKey:@"Scheme"];
			[deployments addObject:entry];
			addedMacArchive = YES;
		}
		else {
			[deployments addObject:deployment];
		}
	}
	return deployments;
}

+ (BOOL)setValue:(NSString *)value
          forKey:(NSString *)key
    ofDeployment:(NSDictionary *)deployment
          target:(NSDictionary *)target
   projectAtPath:(NSString *)path
           error:(NSString **)error
{
  NSString *setting = [self buildSettingForKey:key ofKind:[deployment objectForKey:@"Kind"]];

  if (setting == nil)
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not kept for %@.", key, [deployment objectForKey:@"Kind"]];
    return NO;
  }
  return [PCXcodeProject setBuildSetting:setting to:Trimmed(value) ofTarget:target ofProjectAtPath:path error:error];
}

+ (BOOL)setDistributions:(NSArray *)kinds
                ofTarget:(NSDictionary *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error
{
  NSMutableArray *words = [NSMutableArray array];

  for (NSString *kind in kinds)
  {
    [words addObject:kind];
  }
  return [PCXcodeProject setBuildSetting:@"GNUSTEP_DISTRIBUTIONS" to:[words componentsJoinedByString:@" "]
                                ofTarget:target ofProjectAtPath:path error:error];
}

/* The target as the project file has it now: a change reads what earlier
 * changes wrote, not the caller's copy. */
static NSDictionary *FreshTarget(NSDictionary *target, NSString *path)
{
  for (NSDictionary *entry in [[PCXcodeProject overviewOfProjectAtPath:path error:NULL] objectForKey:@"Targets"])
  {
    if ([[entry objectForKey:@"Identifier"] isEqual:[target objectForKey:@"Identifier"]]) return entry;
  }
  return target;
}

/* Removes the settings of a distribution from the target. */
static BOOL RemoveSettings(NSString *kind, NSDictionary *target, NSString *path, NSString **error)
{
  for (NSDictionary *field in [PCDeployment fieldsForKind:kind])
  {
    NSString *key = [field objectForKey:@"Key"];
    NSString *setting = key ? [PCDeployment buildSettingForKey:key ofKind:kind] : nil;

    if (setting == nil || [setting isEqual:@"ARCHS"]) continue;
    if ([PCXcodeProject buildSetting:setting ofTarget:target] == nil) continue;
    if (![PCXcodeProject setBuildSetting:setting to:nil ofTarget:target ofProjectAtPath:path error:error]) return NO;
  }
  return YES;
}

+ (BOOL)addDistribution:(NSString *)kind
               toTarget:(NSDictionary *)target
          projectAtPath:(NSString *)path
                  error:(NSString **)error
{
  NSArray *kinds;

  target = FreshTarget(target, path);
  kinds = [self distributionsOfTarget:target];
  if (![[self kindsForPlatform:@"Linux"] containsObject:kind])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not a Linux distribution.", kind];
    return NO;
  }
  if ([kinds containsObject:kind]) return YES;
  return [self setDistributions:[kinds arrayByAddingObject:kind] ofTarget:target projectAtPath:path error:error];
}

+ (BOOL)removeDistribution:(NSString *)kind
                fromTarget:(NSDictionary *)target
             projectAtPath:(NSString *)path
                     error:(NSString **)error
{
  NSMutableArray *kinds;

  target = FreshTarget(target, path);
  kinds = [NSMutableArray arrayWithArray:[self distributionsOfTarget:target]];
  [kinds removeObject:kind];
  if (!RemoveSettings(kind, target, path, error)) return NO;
  return [self setDistributions:kinds ofTarget:target projectAtPath:path error:error];
}

+ (NSDictionary *)deployment:(NSDictionary *)deployment changedToKind:(NSString *)kind
{
  NSMutableDictionary *changed;
  NSMutableSet        *keys = [NSMutableSet set];

  if ([self kindNamed:kind] == nil) return nil;
  if ([kind isEqual:[deployment objectForKey:@"Kind"]]) return deployment;
  changed = [NSMutableDictionary dictionaryWithObject:kind forKey:@"Kind"];
  for (NSDictionary *field in [self fieldsForKind:kind])
  {
    if ([field objectForKey:@"Key"]) [keys addObject:[field objectForKey:@"Key"]];
  }
  /* The settings the new kind has too. */
  for (NSString *key in deployment)
  {
    if ([key isEqual:@"Kind"] || [key isEqual:@"Name"] || [key isEqual:@"Architecture"]) continue;
    if ([keys containsObject:key] || [key isEqual:@"Enabled"] || [key isEqual:@"Target"]
        || [key isEqual:@"Architectures"])
    {
      [changed setObject:[deployment objectForKey:key] forKey:key];
    }
  }
  return changed;
}

+ (BOOL)changeDistribution:(NSDictionary *)deployment
                    toKind:(NSString *)kind
                  ofTarget:(NSDictionary *)target
             projectAtPath:(NSString *)path
                     error:(NSString **)error
{
  NSString       *oldKind = [deployment objectForKey:@"Kind"];
  NSMutableArray *kinds;
  NSDictionary   *changed = [self deployment:deployment changedToKind:kind];
  NSUInteger     index;

  target = FreshTarget(target, path);
  kinds = [NSMutableArray arrayWithArray:[self distributionsOfTarget:target]];
  index = [kinds indexOfObject:oldKind];

  if (changed == nil || ![[self kindsForPlatform:@"Linux"] containsObject:kind])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not a Linux distribution.", kind];
    return NO;
  }
  if (changed == deployment) return YES;
  if ([kinds containsObject:kind])
  {
    if (error) *error = [NSString stringWithFormat:@"The target already has %@.",
                         [[self kindNamed:kind] objectForKey:@"Title"]];
    return NO;
  }
  if (index == NSNotFound) return NO;
  [kinds replaceObjectAtIndex:index withObject:kind];
  if (!RemoveSettings(oldKind, target, path, error)) return NO;
  for (NSString *key in changed)
  {
    NSString *setting = [self buildSettingForKey:key ofKind:kind];

    if (setting == nil || [setting isEqual:@"ARCHS"]) continue;
    if (![PCXcodeProject setBuildSetting:setting to:[changed objectForKey:key] ofTarget:target
                         ofProjectAtPath:path error:error])
    {
      return NO;
    }
  }
  return [self setDistributions:kinds ofTarget:target projectAtPath:path error:error];
}

// --- Defaults

/* $(NAME), ${NAME} and $(NAME:modifier) from build settings. */
static NSString *Expanded(NSString *value, NSDictionary *settings)
{
  NSMutableString *text = [NSMutableString stringWithString:Trimmed(value)];
  NSUInteger      pass;

  for (pass = 0; pass < 4; pass++)
  {
    BOOL changed = NO;

    for (NSString *open in @[@"$(", @"${"])
    {
      NSString *close = [open isEqual:@"$("] ? @")" : @"}";
      NSRange  start;

      while ((start = [text rangeOfString:open]).location != NSNotFound)
      {
        NSRange  end = [text rangeOfString:close options:0
                                     range:NSMakeRange(NSMaxRange(start), [text length] - NSMaxRange(start))];
        NSString *name;
        id       replacement;

        if (end.location == NSNotFound) break;
        name = [text substringWithRange:NSMakeRange(NSMaxRange(start), end.location - NSMaxRange(start))];
        name = [[name componentsSeparatedByString:@":"] objectAtIndex:0];
        replacement = [settings objectForKey:name];
        [text replaceCharactersInRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)
                            withString:[replacement isKindOfClass:[NSString class]] ? replacement : @""];
        changed = YES;
      }
    }
    if (!changed) break;
  }
  return text;
}

+ (NSDictionary *)productOfProject:(NSDictionary *)projectDict
{
  NSString            *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString            *targetName = [projectDict objectForKey:@"XCODE_TARGET"]
                                     ?: [projectDict objectForKey:@"PROJECT_NAME"];
  NSDictionary        *overview = path ? [PCXcodeProject overviewOfProjectAtPath:path error:NULL] : nil;
  NSMutableDictionary *settings = [NSMutableDictionary dictionary];
  NSDictionary        *target = nil;
  NSDictionary        *info = nil;
  NSString            *product, *version, *display, *identifier, *infoFile;

  for (NSDictionary *candidate in [overview objectForKey:@"Targets"])
  {
    if ([[candidate objectForKey:@"Name"] isEqual:targetName]) target = candidate;
  }
  /* Release, as Archive builds it; else the last configuration. */
  for (NSArray *configurations in @[[overview objectForKey:@"Configurations"] ?: @[],
                                    [target objectForKey:@"Configurations"] ?: @[]])
  {
    NSDictionary *chosen = [configurations lastObject];

    for (NSDictionary *configuration in configurations)
    {
      if ([[configuration objectForKey:@"Name"] isEqual:@"Release"]) chosen = configuration;
    }
    [settings addEntriesFromDictionary:[chosen objectForKey:@"Settings"]];
  }
  if (targetName == nil) targetName = @"Application";
  [settings setObject:targetName forKey:@"TARGET_NAME"];
  product = Expanded([settings objectForKey:@"PRODUCT_NAME"], settings);
  if (![product length]) product = [target objectForKey:@"ProductName"];
  if (![product length]) product = targetName;
  [settings setObject:product forKey:@"PRODUCT_NAME"];
  infoFile = Expanded([settings objectForKey:@"INFOPLIST_FILE"], settings);
  if ([infoFile length] && path)
  {
    info = [NSDictionary dictionaryWithContentsOfFile:
            [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:infoFile]];
    if (![info isKindOfClass:[NSDictionary class]]) info = nil;
  }
  version = Expanded([info objectForKey:@"CFBundleShortVersionString"], settings);
  if (![version length]) version = Expanded([settings objectForKey:@"MARKETING_VERSION"], settings);
  if (![version length]) version = @"1.0";
  display = Expanded([info objectForKey:@"CFBundleDisplayName"], settings);
  if (![display length]) display = Expanded([settings objectForKey:@"INFOPLIST_KEY_CFBundleDisplayName"], settings);
  if (![display length]) display = product;
  identifier = Expanded([info objectForKey:@"CFBundleIdentifier"], settings);
  if (![identifier length]) identifier = Expanded([settings objectForKey:@"PRODUCT_BUNDLE_IDENTIFIER"], settings);
  return [NSDictionary dictionaryWithObjectsAndKeys:targetName, @"Target", product, @"Product",
          display, @"DisplayName", version, @"Version", identifier ?: @"", @"Identifier", nil];
}

/* A package name: lowercase letters, digits, "+", "-" and ".". */
static NSString *PackageName(NSString *name)
{
  NSMutableString *package = [NSMutableString string];
  NSCharacterSet  *allowed = [NSCharacterSet characterSetWithCharactersInString:
                              @"abcdefghijklmnopqrstuvwxyz0123456789+-."];
  NSUInteger      i;

  name = [name lowercaseString];
  for (i = 0; i < [name length]; i++)
  {
    unichar c = [name characterAtIndex:i];

    if ([allowed characterIsMember:c]) [package appendFormat:@"%C", c];
    else if ([package length] && ![package hasSuffix:@"-"]) [package appendString:@"-"];
  }
  while ([package hasSuffix:@"-"]) [package deleteCharactersInRange:NSMakeRange([package length] - 1, 1)];
  return [package length] > 1 ? package : @"application";
}

+ (NSString *)defaultValueForKey:(NSString *)key
                    ofDeployment:(NSDictionary *)deployment
                         project:(NSDictionary *)projectDict
{
  NSString *kind = [deployment objectForKey:@"Kind"];
  NSString *platform = [[self kindNamed:kind] objectForKey:@"Platform"];

  if ([key isEqual:@"Name"])
  {
    return [[self kindNamed:kind] objectForKey:@"Title"];
  }
  if ([key isEqual:@"Enabled"] || [key isEqual:@"AutomaticDependencies"] || [key isEqual:@"Launcher"]
      || [key isEqual:@"IncludeLibraries"] || [key isEqual:@"IncludeGNUstep"])
  {
    return @"YES";
  }
  if ([key isEqual:@"Build"])
  {
    NSString *toolchain;

    if (!IsGNUstepKind(kind)) return @"";
    if ([[self hostPlatform] isEqual:platform]) return @"Native";
    if ([kind isEqual:@"Windows"]) return @"Toolchain";
    /* A toolchain made with Make Toolchain... is used once it is there. */
    toolchain = [self standardToolchainForDeployment:deployment project:projectDict];
    if (toolchain && [[NSFileManager defaultManager]
                      fileExistsAtPath:[toolchain stringByAppendingPathComponent:@"GNUstep.sh"]])
    {
      return @"Toolchain";
    }
    return @"Container";
  }
  if ([key isEqual:@"Toolchain"])
  {
    NSString *toolchain = [self standardToolchainForDeployment:deployment project:projectDict];

    return toolchain ? toolchain : @"";
  }
  if ([key isEqual:@"Architecture"])
  {
    NSString *native;

    if (!IsGNUstepKind(kind)) return @"";
    native = ArchitectureOfMachine(kind, [self hostMachine]);
    return [Architectures(kind) containsObject:native] ? native : [Architectures(kind) objectAtIndex:0];
  }
  if ([key isEqual:@"Configuration"])
  {
    NSString *configuration = nil;

    if ([kind isEqual:@"macOS"] && projectDict)
    {
      NSString *scheme = [self valueForKey:@"Scheme" ofDeployment:deployment project:projectDict];

      for (NSDictionary *entry in [PCXcodeProject schemesOfProjectAtPath:
                                   [projectDict objectForKey:@"XCODE_PROJECT_PATH"]])
      {
        if ([[entry objectForKey:@"Name"] isEqual:scheme])
        {
          configuration = [[entry objectForKey:@"Configurations"] objectForKey:@"Archive"];
        }
      }
    }
    return [configuration length] ? configuration : @"Release";
  }
  if ([key isEqual:@"Scheme"])
  {
    NSString *scheme = projectDict ? [[[PCXcodeProject buildSelectionForProject:projectDict]
                                       objectForKey:@"Scheme"] objectForKey:@"Name"] : nil;

    return scheme ? scheme : [[self productOfProject:projectDict] objectForKey:@"Target"];
  }
  if ([key isEqual:@"Format"]) return @"zip";
  if ([key isEqual:@"Image"])
  {
    return [kind isEqual:@"RPM"] ? @"projectcenter-gnustep:fedora" : @"projectcenter-gnustep:debian";
  }
  if ([key isEqual:@"Setup"])
  {
    /* ProjectCenter's image has everything. */
    if (IsOwnImage([self valueForKey:@"Image" ofDeployment:deployment project:projectDict])) return @"";
    if ([kind isEqual:@"RPM"])
    {
      return @"dnf install -y -q make gcc-objc gnustep-make gnustep-base-devel gnustep-gui-devel "
      @"gnustep-back rpm-build";
    }
    return @"apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "
    @"gnustep-devel >/dev/null";
  }
  if ([key isEqual:@"Version"]) return [[self productOfProject:projectDict] objectForKey:@"Version"];
  if ([key isEqual:@"PackageName"])
  {
    return PackageName([[self productOfProject:projectDict] objectForKey:@"Product"]);
  }
  if ([key isEqual:@"Summary"]) return [[self productOfProject:projectDict] objectForKey:@"DisplayName"];
  if ([key isEqual:@"Maintainer"])
  {
    NSString *name = NSFullUserName();

    return [name length] ? name : NSUserName();
  }
  if ([key isEqual:@"Section"]) return @"gnustep";
  if ([key isEqual:@"Release"]) return @"1";
  if ([key isEqual:@"License"]) return @"Proprietary";
  if ([key isEqual:@"InstallFolder"]) return @"/usr/lib/GNUstep/Applications";
  if ([key isEqual:@"Categories"]) return @"Utility;";
  if ([key isEqual:@"FileName"]) return [self _defaultFileNameOfDeployment:deployment project:projectDict];
  return @"";
}

+ (NSString *)valueForKey:(NSString *)key
             ofDeployment:(NSDictionary *)deployment
                  project:(NSDictionary *)projectDict
{
  NSString *value = Trimmed([deployment objectForKey:key]);

  return [value length] ? value : [self defaultValueForKey:key ofDeployment:deployment project:projectDict];
}

+ (NSString *)_defaultFileNameOfDeployment:(NSDictionary *)deployment
                                   project:(NSDictionary *)projectDict
{
  NSString *kind = [deployment objectForKey:@"Kind"];
  NSString *product = [[[self productOfProject:projectDict] objectForKey:@"Product"]
                       stringByReplacingOccurrencesOfString:@" " withString:@""];
  NSString *version = [self valueForKey:@"Version" ofDeployment:deployment project:projectDict];
  NSString *architecture = [self valueForKey:@"Architecture" ofDeployment:deployment project:projectDict];

  if ([kind isEqual:@"macOS"])
  {
    return [NSString stringWithFormat:@"%@-%@.%@", product, version,
            [self valueForKey:@"Format" ofDeployment:deployment project:projectDict]];
  }
  if ([kind isEqual:@"Debian"])
  {
    return [NSString stringWithFormat:@"%@_%@_%@.deb",
            [self valueForKey:@"PackageName" ofDeployment:deployment project:projectDict], version, architecture];
  }
  if ([kind isEqual:@"RPM"])
  {
    return [NSString stringWithFormat:@"%@-%@-%@.%@.rpm",
            [self valueForKey:@"PackageName" ofDeployment:deployment project:projectDict],
            [version stringByReplacingOccurrencesOfString:@"-" withString:@"_"],
            [self valueForKey:@"Release" ofDeployment:deployment project:projectDict], architecture];
  }
  return [NSString stringWithFormat:@"%@-%@-%@-%@.%@", product, version,
          [kind isEqual:@"Windows"] ? @"windows" : @"linux", architecture,
          [kind isEqual:@"Windows"] ? @"zip" : @"tar.gz"];
}

+ (NSString *)fileNameOfDeployment:(NSDictionary *)deployment
                           project:(NSDictionary *)projectDict
{
  return [[self valueForKey:@"FileName" ofDeployment:deployment project:projectDict] lastPathComponent];
}

// --- Themes

+ (NSArray *)themeSources
{
  id             value = [[NSUserDefaults standardUserDefaults] objectForKey:@"GNUstepThemes"];
  NSArray        *list = [value isKindOfClass:[NSArray class]] ? value
    : [value isKindOfClass:[NSString class]] ? [NSArray arrayWithObject:value] : [NSArray array];
  NSMutableArray *sources = [NSMutableArray array];

  for (id entry in list)
  {
    NSString *source = Trimmed(entry);

    if (![source length]) continue;
    /* A folder, unless it is a URL (https://..., git@host:...). */
    if ([source rangeOfString:@"://"].location == NSNotFound && ![source hasPrefix:@"git@"])
    {
      source = [source stringByExpandingTildeInPath];
    }
    if (![sources containsObject:source]) [sources addObject:source];
  }
  return sources;
}

+ (NSString *)nameOfThemeSource:(NSString *)source
{
  NSString *makefile = [NSString stringWithContentsOfFile:[source stringByAppendingPathComponent:@"GNUmakefile"]
                                                 encoding:NSUTF8StringEncoding error:NULL];
  NSString *name;

  for (NSString *line in [makefile componentsSeparatedByString:@"\n"])
  {
    NSString *trimmed = Trimmed(line);
    NSRange  equals = [trimmed rangeOfString:@"="];

    if ([trimmed hasPrefix:@"GNUSTEP_THEME_NAME"] && equals.location != NSNotFound
        && [Trimmed([[trimmed substringToIndex:equals.location]
                     stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@":?+"]])
            isEqual:@"GNUSTEP_THEME_NAME"])
    {
      name = Trimmed([trimmed substringFromIndex:NSMaxRange(equals)]);
      if ([name length]) return name;
    }
  }
  name = [source lastPathComponent];
  return [[name pathExtension] isEqual:@"git"] ? [name stringByDeletingPathExtension] : name;
}

+ (NSArray *)themesForDeployment:(NSDictionary *)deployment project:(NSDictionary *)projectDict
{
  NSString     *build = [self valueForKey:@"Build" ofDeployment:deployment project:projectDict];
  NSMutableSet *names;

  if (!IsGNUstepKind([deployment objectForKey:@"Kind"])) return [NSArray array];
  if ([build isEqual:@"Toolchain"])
  {
    NSString *folder = [[self valueForKey:@"Toolchain" ofDeployment:deployment project:projectDict]
                        stringByExpandingTildeInPath];

    if (![folder length]) return [NSArray array];
    return [PCXcodeProject themesInPkgConfigFolders:
            @[[folder stringByAppendingPathComponent:@"sysroot/opt/gnustep/lib/pkgconfig"],
              [folder stringByAppendingPathComponent:@"lib/pkgconfig"]]];
  }
  if ([build isEqual:@"Container"])
  {
    /* ProjectCenter's image is built with these; another image is unknown. */
    if (!IsOwnImage([self valueForKey:@"Image" ofDeployment:deployment project:projectDict])) return nil;
    names = [NSMutableSet setWithObjects:@"Default", @"Classic", @"GTK4Native", nil];
    for (NSString *source in [self themeSources])
    {
      [names addObject:[self nameOfThemeSource:source]];
    }
    return [[names allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
  }
  return [PCXcodeProject installedThemes];
}

// --- This computer

/* The kind of this system: macOS, Windows, or on Linux, Debian for Debian,
 * Ubuntu and their derivatives, RPM for Fedora, openSUSE and Red Hat's, and
 * Linux for the others (from /etc/os-release). */
+ (NSString *)hostKind
{
  NSString *platform = [self hostPlatform];
  NSString *release;
  NSMutableSet *words = [NSMutableSet set];

  if (![platform isEqual:@"Linux"]) return platform;
  release = [NSString stringWithContentsOfFile:@"/etc/os-release" encoding:NSUTF8StringEncoding error:NULL];
  for (NSString *line in [release componentsSeparatedByString:@"\n"])
  {
    if ([line hasPrefix:@"ID="] || [line hasPrefix:@"ID_LIKE="])
    {
      NSString *value = [[line substringFromIndex:[line rangeOfString:@"="].location + 1]
                         stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"' "]];

      [words addObjectsFromArray:[[value lowercaseString] componentsSeparatedByString:@" "]];
    }
  }
  if ([words containsObject:@"debian"] || [words containsObject:@"ubuntu"]) return @"Debian";
  for (NSString *word in words)
  {
    if ([word isEqual:@"fedora"] || [word isEqual:@"rhel"] || [word isEqual:@"centos"]
        || [word hasPrefix:@"suse"] || [word hasPrefix:@"opensuse"])
    {
      return @"RPM";
    }
  }
  return @"Linux";
}

+ (NSDictionary *)deploymentOfTarget:(NSDictionary *)target forKind:(NSString *)hostKind
{
  NSArray *deployments = [self deploymentsOfTarget:target];

  for (NSDictionary *deployment in deployments)
  {
    if ([[deployment objectForKey:@"Kind"] isEqual:hostKind]) return deployment;
  }
  /* The Linux tarball fits any Linux system. */
  if ([[[self kindNamed:hostKind] objectForKey:@"Platform"] isEqual:@"Linux"])
  {
    for (NSDictionary *deployment in deployments)
    {
      if ([[deployment objectForKey:@"Kind"] isEqual:@"Linux"]) return deployment;
    }
  }
  return nil;
}

+ (NSDictionary *)nativeDeploymentOfTarget:(NSDictionary *)target
{
  return [self deploymentOfTarget:target forKind:[self hostKind]];
}

+ (NSString *)hostPlatform
{
#if defined(__APPLE__)
  return @"macOS";
#elif defined(_WIN32) || defined(__MINGW32__)
  return @"Windows";
#else
  return @"Linux";
#endif
}

+ (NSString *)hostMachine
{
#ifdef _WIN32
  /* Windows has no uname: the machine ProjectCenter was built for, named as
     uname would name it. */
#if defined(__aarch64__)
  return @"aarch64";
#elif defined(__x86_64__)
  return @"x86_64";
#elif defined(__i386__)
  return @"i686";
#else
  return @"";
#endif
#else
  struct utsname name;

  if (uname(&name) != 0) return @"";
  return [NSString stringWithUTF8String:name.machine];
#endif
}

+ (NSArray *)_toolFolders
{
  NSMutableArray *folders = [NSMutableArray arrayWithArray:
                             [[[[NSProcessInfo processInfo] environment] objectForKey:@"PATH"]
                              componentsSeparatedByString:@":"]];

  /* A GUI application has a short PATH. */
  [folders addObjectsFromArray:@[@"/usr/local/bin", @"/opt/homebrew/bin", @"/opt/local/bin",
                                 @"/usr/bin", @"/bin", @"/usr/sbin",
                                 @"/Applications/Docker.app/Contents/Resources/bin"]];
  return folders;
}

+ (NSString *)pathOfTool:(NSString *)name
{
  for (NSString *folder in [self _toolFolders])
  {
    NSString *path = [folder stringByAppendingPathComponent:name];

    if ([folder length] && [[NSFileManager defaultManager] isExecutableFileAtPath:path]) return path;
  }
  return nil;
}

+ (NSString *)pathOfResource:(NSString *)file
{
  NSString *path = [[NSBundle bundleForClass:self] pathForResource:[file stringByDeletingPathExtension]
                                                            ofType:[file pathExtension]];
  NSString *folder = [[[NSProcessInfo processInfo] environment] objectForKey:@"PROJECTCENTER_RESOURCES"];

  if (path == nil && [folder length])
  {
    path = [folder stringByAppendingPathComponent:file];
  }
  return path && [[NSFileManager defaultManager] fileExistsAtPath:path] ? path : nil;
}

+ (NSString *)toolchainsFolder
{
  NSString *folder = [[[NSProcessInfo processInfo] environment] objectForKey:@"PROJECTCENTER_TOOLCHAINS"];

  if ([folder length]) return [folder stringByExpandingTildeInPath];
  return [NSHomeDirectory() stringByAppendingPathComponent:@"gnustep-toolchains"];
}

+ (NSString *)standardToolchainForDeployment:(NSDictionary *)deployment
                                     project:(NSDictionary *)projectDict
{
  NSString *kind = [deployment objectForKey:@"Kind"];
  NSString *architecture = ToolchainArchitecture(kind, [self valueForKey:@"Architecture"
                                                             ofDeployment:deployment project:projectDict]);
  NSString *distribution = ToolchainDistribution(kind);

  if (architecture == nil) return nil;
  return [[self toolchainsFolder] stringByAppendingPathComponent:
          [NSString stringWithFormat:@"%@-%@-%@", distribution, ToolchainRelease(distribution), architecture]];
}

+ (NSArray *)makeToolchainArgumentsForDeployment:(NSDictionary *)deployment
                                         project:(NSDictionary *)projectDict
{
  NSString       *kind = [deployment objectForKey:@"Kind"];
  NSString       *architecture = ToolchainArchitecture(kind, [self valueForKey:@"Architecture"
                                                                   ofDeployment:deployment project:projectDict]);
  NSString       *script = [self pathOfResource:@"make-toolchain.sh"];
  NSString       *folder = [[self valueForKey:@"Toolchain" ofDeployment:deployment project:projectDict]
                            stringByExpandingTildeInPath];
  NSString       *sources = [[[NSUserDefaults standardUserDefaults] stringForKey:@"GNUstepSources"]
                             stringByExpandingTildeInPath];
  NSString       *distribution = ToolchainDistribution(kind);
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString       *swiftCompiler = [[defaults stringForKey:@"GNUstepSwiftCompiler"] stringByExpandingTildeInPath];
  NSString       *swiftResources = [[defaults stringForKey:@"GNUstepSwiftResources"] stringByExpandingTildeInPath];
  NSMutableArray *arguments;

  if (architecture == nil || script == nil || ![folder length]) return nil;
  arguments = [NSMutableArray arrayWithObjects:script, @"--distribution", distribution, @"--arch", architecture,
               @"--release", ToolchainRelease(distribution), nil];
  if ([sources length]) [arguments addObjectsFromArray:@[@"--sources", sources]];
  if ([swiftCompiler length]) [arguments addObjectsFromArray:@[@"--swift-compiler", swiftCompiler]];
  if ([swiftResources length]) [arguments addObjectsFromArray:@[@"--swift-resources", swiftResources]];
  if ([defaults boolForKey:@"GNUstepSwiftObjCInterop"]) [arguments addObject:@"--swift-objc-interop"];
  for (NSString *theme in [self themeSources])
  {
    [arguments addObjectsFromArray:@[@"--theme", theme]];
  }
  [arguments addObject:folder];
  return arguments;
}

+ (NSString *)_containerTool
{
  NSString *tool = [self pathOfTool:@"docker"];

  return tool ? tool : [self pathOfTool:@"podman"];
}

/* The folder of GNUstep.sh for native builds: the GNUstep chosen in the
 * preferences, else the one found (GNUSTEP_MAKEFILES first), or nil. */
+ (NSString *)_nativeMakefiles
{
  return [PCXcodeProject GNUstepMakefiles];
}

+ (NSArray *)problemsWithDeployment:(NSDictionary *)deployment
                            project:(NSDictionary *)projectDict
{
  NSMutableArray *problems = [NSMutableArray array];
  NSString       *kind = [deployment objectForKey:@"Kind"];
  NSString       *platform = [[self kindNamed:kind] objectForKey:@"Platform"];
  NSString       *build = [self valueForKey:@"Build" ofDeployment:deployment project:projectDict];
  NSString       *architecture = [self valueForKey:@"Architecture" ofDeployment:deployment project:projectDict];
  NSString       *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
  BOOL           packagesHere = YES;
  NSString       *brew = [[self hostPlatform] isEqual:@"macOS"] ? @"brew install " : nil;

  if (platform == nil)
  {
    return [NSArray arrayWithObject:[NSString stringWithFormat:@"%@ is not a known platform.", kind]];
  }
  if ([kind isEqual:@"macOS"])
  {
    if (![[self hostPlatform] isEqual:@"macOS"] || [PCXcodeProject xcodebuildPath] == nil)
    {
      [problems addObject:@"macOS applications are archived on a Mac with Xcode."];
    }
    return problems;
  }
  if (root == nil || (![projectDict objectForKey:@"XCODE_BuildScript"]
                      && [self pathOfResource:@"pc-xcode-build.py"] == nil
                      && ![[NSFileManager defaultManager] fileExistsAtPath:
                           [root stringByAppendingPathComponent:@"GNUmakefile"]]))
  {
    [problems addObject:@"The project has no GNUmakefile or GNUstep build script."];
  }
  if ([build isEqual:@"Container"]
      && IsOwnImage([self valueForKey:@"Image" ofDeployment:deployment project:projectDict])
      && [self pathOfResource:@"GNUstep-image.Dockerfile"] == nil)
  {
    [problems addObject:@"ProjectCenter's GNUstep-image.Dockerfile is missing."];
  }
  if ([build isEqual:@"Native"])
  {
    NSString *native = ArchitectureOfMachine(kind, [self hostMachine]);

    if (![[self hostPlatform] isEqual:platform])
    {
      [problems addObject:[NSString stringWithFormat:@"Native builds for %@ need a %@ computer; "
                           @"choose Container or Cross Toolchain.", platform, platform]];
    }
    else if (![native isEqual:architecture])
    {
      [problems addObject:[NSString stringWithFormat:@"This computer builds %@ natively, not %@; "
                           @"choose Container or Cross Toolchain.", native, architecture]];
    }
    if ([PCXcodeProject chosenGNUstep] && [self _nativeMakefiles] == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"There is no GNUstep.sh in %@, the GNUstep chosen "
                           @"in Preferences → Misc.", [PCXcodeProject chosenGNUstep]]];
    }
    else if ([self _nativeMakefiles] == nil && [self pathOfTool:@"gnustep-config"] == nil)
    {
      [problems addObject:@"GNUstep is not installed on this computer, or choose it in Preferences → Misc."];
    }
  }
  else if ([build isEqual:@"Toolchain"])
  {
    NSString *toolchain = [[self valueForKey:@"Toolchain" ofDeployment:deployment project:projectDict]
                           stringByExpandingTildeInPath];

    if (![toolchain length])
    {
      [problems addObject:@"Set Toolchain to the folder of GNUstep.sh of a GNUstep made for the target."];
    }
    else if (![[NSFileManager defaultManager] fileExistsAtPath:[toolchain stringByAppendingPathComponent:@"GNUstep.sh"]])
    {
      BOOL standard = [toolchain isEqual:[self standardToolchainForDeployment:deployment project:projectDict]];

      [problems addObject:[NSString stringWithFormat:standard
                           ? @"There is no toolchain in %@ yet: make it with Make Toolchain... (next to "
                             @"Toolchain)."
                           : @"There is no GNUstep.sh in %@.", toolchain]];
    }
  }
  else if ([build isEqual:@"Container"])
  {
    packagesHere = NO;
    if ([kind isEqual:@"Windows"])
    {
      [problems addObject:@"Windows applications are built natively or with a cross toolchain."];
    }
    else if ([self _containerTool] == nil)
    {
      [problems addObject:@"Container builds need Docker or Podman, which is not installed."];
    }
    if (![[self valueForKey:@"Image" ofDeployment:deployment project:projectDict] length])
    {
      [problems addObject:@"Set the Container Image."];
    }
    if (ContainerPlatform(architecture) == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"Containers don't run %@.", architecture]];
    }
  }
  else
  {
    [problems addObject:[NSString stringWithFormat:@"%@ is not a way to build.", build]];
  }

  /* The package is made where the build runs. */
  if (packagesHere)
  {
    if ([kind isEqual:@"Debian"] && [self pathOfTool:@"dpkg-deb"] == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"dpkg-deb is not installed%@.",
                           brew ? @" (brew install dpkg)" : @""]];
    }
    if ([kind isEqual:@"RPM"] && [self pathOfTool:@"rpmbuild"] == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"rpmbuild is not installed%@.",
                           brew ? @" (brew install rpm)" : @""]];
    }
    if ([kind isEqual:@"Windows"] && ![self pathOfTool:@"zip"] && ![self pathOfTool:@"ditto"]
        && ![self pathOfTool:@"bsdtar"])
    {
      [problems addObject:@"zip is not installed."];
    }
  }
  return problems;
}

// --- Scripts

+ (NSString *)archiveFolderForProject:(NSDictionary *)projectDict
{
  NSString        *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
  NSDateFormatter *formatter = [[[NSDateFormatter alloc] init] autorelease];
  NSString        *name;

  [formatter setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease]];
  [formatter setDateFormat:@"yyyy-MM-dd HH.mm.ss"];
  name = [NSString stringWithFormat:@"%@ %@", [[self productOfProject:projectDict] objectForKey:@"Product"],
          [formatter stringFromDate:[NSDate date]]];
  return [[root stringByAppendingPathComponent:@"build/Archives"] stringByAppendingPathComponent:name];
}

/* The start of each deployment's script: ROOT and OUT from the arguments,
 * the files made in a container given to the user who archives. */
static void AppendPrologue(NSMutableString *s, NSString *name, NSString *identifier)
{
  [s appendFormat:@"#!/bin/sh\n# %@: written by ProjectCenter for Archive.\n", name];
  [s appendString:@"ROOT=\"$1\"\nOUT=\"$2\"\ncd \"$ROOT\" || exit 1\n"];
  [s appendFormat:@"BUILD=\"$ROOT/build/Deployment/%@\"\n", identifier];
  [s appendString:@"finish() {\n"
   @"  if [ -n \"$HOST_UID\" ] && [ \"$(id -u)\" = 0 ]; then\n"
   @"    chown -R \"$HOST_UID:$HOST_GID\" \"$BUILD\" \"$OUT\" 2>/dev/null\n"
   @"  fi\n"
   @"}\n"
   @"trap finish EXIT\n"];
}

/* The commands that build a GNUstep application and set APP, APPNAME and
 * EXE to the bundle, its name and its executable's name. */
static void AppendGNUstepBuild(NSMutableString *s, NSDictionary *deployment, NSDictionary *projectDict,
                               NSString *makeTool, NSString *nativeMakefiles)
{
  NSString *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
  NSString *build = [PCDeployment valueForKey:@"Build" ofDeployment:deployment project:projectDict];
  NSString *script = [projectDict objectForKey:@"XCODE_BuildScript"];
  NSString *executable = [projectDict objectForKey:@"XCODE_Executable"];
  NSString *target = [[PCDeployment productOfProject:projectDict] objectForKey:@"Target"];
	NSString *archiveTarget = Trimmed([deployment objectForKey:@"Target"]);
  NSString *configuration = [PCDeployment valueForKey:@"Configuration" ofDeployment:deployment project:projectDict];
  NSString *arguments = Trimmed([deployment objectForKey:@"MakeArguments"]);
  NSString *makefiles = nil;
  NSString *candidates = @"";

  if ([build isEqual:@"Toolchain"])
  {
    makefiles = [[PCDeployment valueForKey:@"Toolchain" ofDeployment:deployment project:projectDict]
                 stringByExpandingTildeInPath];
  }
  else if ([build isEqual:@"Native"])
  {
    makefiles = nativeMakefiles;
  }
  /* GNUstep's environment: the toolchain's, else the one in place or
   * gnustep-config's. */
  if (makefiles)
  {
    [s appendFormat:@"GNUSTEP_MAKEFILES=%@\n", SQ(makefiles)];
  }
  else
  {
    [s appendString:@"if [ -z \"$GNUSTEP_MAKEFILES\" ]; then\n"
     @"  GNUSTEP_MAKEFILES=$(gnustep-config --variable=GNUSTEP_MAKEFILES 2>/dev/null)\n"
     @"fi\n"];
  }
  [s appendString:@"if [ ! -f \"$GNUSTEP_MAKEFILES/GNUstep.sh\" ]; then\n"
   @"  echo \"error: GNUstep.sh not found (GNUSTEP_MAKEFILES=$GNUSTEP_MAKEFILES)\" >&2\n"
   @"  exit 1\n"
   @"fi\n"
   @". \"$GNUSTEP_MAKEFILES/GNUstep.sh\"\n"
   @"set -e\n"
   @"rm -rf \"$BUILD\"\n"
   @"mkdir -p \"$BUILD\" \"$OUT\"\n"];
	[s appendFormat:@"echo %@\n", SQ([NSString stringWithFormat:@"Building %@ (%@)...",
		[archiveTarget length] ? archiveTarget : target, configuration])];
  if (script == nil && [PCDeployment pathOfResource:@"pc-xcode-build.py"]
      && [projectDict objectForKey:@"XCODE_PROJECT_PATH"])
  {
    /* ProjectCenter's compiler, as Build uses it: the target's sources and
     * settings from the Xcode project, no GNUmakefile. */
    NSString *theme = Trimmed([PCDeployment valueForKey:@"Theme" ofDeployment:deployment project:projectDict]);

    [s appendFormat:@"python3 \"$ROOT/build/Deployment/pc-xcode-build.py\" --project %@ --configuration %@",
     RootPath([projectDict objectForKey:@"XCODE_PROJECT_PATH"], root), SQ(configuration)];
	if ([archiveTarget length]) [s appendFormat:@" --target %@", SQ(archiveTarget)];
    if ([theme length]) [s appendFormat:@" --theme %@", SQ(theme)];
    [s appendString:@" --build-dir \"$BUILD/obj\" --action build\n"];
  }
  else
  {
    NSString *theme = Trimmed([PCDeployment valueForKey:@"Theme" ofDeployment:deployment project:projectDict]);

    /* The platform's theme, as Build passes it. */
    [s appendString:[theme length] ? [NSString stringWithFormat:@"GNUSTEP_APPLICATION_THEME=%@ ", SQ(theme)]
                                   : @"env -u GNUSTEP_APPLICATION_THEME "];
    if (script)
    {
      [s appendFormat:@"/bin/bash %@ all", RootPath(script, root)];
    }
    else
    {
      [s appendFormat:@"%@", [build isEqual:@"Container"] || ![makeTool length] ? @"make" : SQ(makeTool)];
    }
    [s appendFormat:@" %@ messages=yes GNUSTEP_BUILD_DIR=\"$BUILD/obj\"%@%@\n",
     [[configuration lowercaseString] hasPrefix:@"debug"] ? @"debug=yes" : @"debug=no",
     [arguments length] ? @" " : @"", arguments];
  }

  /* The bundle: in the build folder, else where Run finds it. */
  candidates = [NSString stringWithFormat:@"\"$BUILD/obj/\"%@", SQ([target stringByAppendingPathExtension:@"app"])];
  if ([[[executable stringByDeletingLastPathComponent] pathExtension] isEqual:@"app"])
  {
    candidates = [candidates stringByAppendingFormat:@" %@",
                  RootPath([executable stringByDeletingLastPathComponent], root)];
  }
  candidates = [candidates stringByAppendingFormat:@" \"$ROOT/\"%@", SQ([target stringByAppendingPathExtension:@"app"])];
  [s appendFormat:@"APP=''\n"
   @"for candidate in %@; do\n"
   @"  if [ -d \"$candidate\" ]; then APP=\"$candidate\"; break; fi\n"
   @"done\n"
   @"if [ -z \"$APP\" ]; then\n"
   @"  APP=$(find \"$BUILD/obj\" -maxdepth 2 -type d -name '*.app' | head -n 1)\n"
   @"fi\n"
   @"if [ -z \"$APP\" ]; then\n"
   @"  echo \"error: the build made no application bundle\" >&2\n"
   @"  exit 1\n"
   @"fi\n"
   @"APPNAME=$(basename \"$APP\")\n"
   @"EXE=\"${APPNAME%%.app}\"\n"
   @"echo \"Built $APP\"\n", candidates];
}

static BOOL IncludesGNUstep(NSDictionary *deployment, NSDictionary *projectDict)
{
  return [[PCDeployment valueForKey:@"IncludeGNUstep" ofDeployment:deployment project:projectDict] boolValue];
}

/* GNUstep inside the bundle $BUNDLE, in $BUNDLE/GNUstep: the shared
 * libraries, the Library folder (the back end, fonts, images, the
 * libraries' resources) and the tools the libraries start (gpbs, gdnc), of
 * the GNUstep the application was built with: a cross toolchain's in its
 * sysroot. Its GNUstep.conf names them relative to itself, and
 * GNUstep/run starts the application with it and its libraries. */
static void AppendIncludeGNUstep(NSMutableString *s)
{
  [s appendString:@"RUNTIME=\"$BUNDLE/GNUstep\"\n"
   @"rm -rf \"$RUNTIME\"\n"
   @"mkdir -p \"$RUNTIME/lib/GNUstep\" \"$RUNTIME/bin\" \"$RUNTIME/etc/GNUstep\"\n"
   @"copied=' '\n"
   @"for domain in SYSTEM NETWORK LOCAL; do\n"
   @"  for kind in LIBRARIES LIBRARY TOOLS; do\n"
   @"    folder=$(gnustep-config --variable=\"GNUSTEP_${domain}_$kind\" 2>/dev/null)\n"
   @"    [ -n \"$folder\" ] || continue\n"
   @"    folder=\"${GNUSTEP_SYSROOT:-}$folder\"\n"
   @"    case \"$copied\" in *\" $kind:$folder \"*) continue ;; esac\n"
   @"    copied=\"$copied$kind:$folder \"\n"
   @"    [ -d \"$folder\" ] || continue\n"
   @"    case $kind in\n"
   @"      LIBRARIES)\n"
   @"        find \"$folder/\" -maxdepth 1 -name 'lib*.so*' \\( -type f -o -type l \\) -exec cp -P {} \"$RUNTIME/lib/\" \\; ;;\n"
   @"      LIBRARY)\n"
   @"        (cd \"$folder\" && tar -cf - --exclude ThemeSDK --exclude Headers --exclude Makefiles \\\n"
   @"          --exclude Documentation --exclude Applications --exclude WebApplications --exclude '*.a' \\\n"
   @"          --exclude .DS_Store .) | (cd \"$RUNTIME/lib/GNUstep\" && tar -xf -) ;;\n"
   @"      TOOLS)\n"
   @"        for tool in gpbs gdnc gdomap make_services; do\n"
   @"          if [ -f \"$folder/$tool\" ]; then cp \"$folder/$tool\" \"$RUNTIME/bin/\"; fi\n"
   @"        done ;;\n"
   @"    esac\n"
   @"  done\n"
   @"done\n"
   @"if ! ls \"$RUNTIME/lib\"/libgnustep-base.so* >/dev/null 2>&1; then\n"
   @"  echo \"error: no GNUstep libraries in gnustep-config's GNUSTEP_SYSTEM_LIBRARIES; turn off Include GNUstep\" >&2\n"
   @"  exit 1\n"
   @"fi\n"
   @"{\n"
   @"  echo '# The GNUstep inside the application bundle (written by ProjectCenter):'\n"
   @"  echo '# its folders, relative to this one.'\n"
   @"  echo 'GNUSTEP_USER_CONFIG_FILE=.GNUstep.conf'\n"
   @"  echo 'GNUSTEP_USER_DEFAULTS_DIR=GNUstep/Defaults'\n"
   @"  for domain in SYSTEM NETWORK LOCAL; do\n"
   @"    echo \"GNUSTEP_${domain}_USERS_DIR=/home\"\n"
   @"    echo \"GNUSTEP_${domain}_APPS=../../lib/GNUstep/Applications\"\n"
   @"    echo \"GNUSTEP_${domain}_ADMIN_APPS=../../lib/GNUstep/Applications\"\n"
   @"    echo \"GNUSTEP_${domain}_WEB_APPS=../../lib/GNUstep/WebApplications\"\n"
   @"    echo \"GNUSTEP_${domain}_TOOLS=../../bin\"\n"
   @"    echo \"GNUSTEP_${domain}_ADMIN_TOOLS=../../bin\"\n"
   @"    echo \"GNUSTEP_${domain}_LIBRARY=../../lib/GNUstep\"\n"
   @"    echo \"GNUSTEP_${domain}_HEADERS=../../include\"\n"
   @"    echo \"GNUSTEP_${domain}_LIBRARIES=../../lib\"\n"
   @"    echo \"GNUSTEP_${domain}_RESOURCES=../../share\"\n"
   @"    echo \"GNUSTEP_${domain}_DOC=../../share/doc\"\n"
   @"    echo \"GNUSTEP_${domain}_DOC_MAN=../../share/man\"\n"
   @"    echo \"GNUSTEP_${domain}_DOC_INFO=../../share/info\"\n"
   @"  done\n"
   @"  for dir in APPS:Applications ADMIN_APPS:Applications/Admin WEB_APPS:WebApplications TOOLS:Tools \\\n"
   @"      ADMIN_TOOLS:Tools/Admin LIBRARY:Library HEADERS:Library/Headers LIBRARIES:Library/Libraries \\\n"
   @"      RESOURCES:Library/Resources DOC:Library/Documentation DOC_MAN:Library/Documentation/man \\\n"
   @"      DOC_INFO:Library/Documentation/info; do\n"
   @"    echo \"GNUSTEP_USER_DIR_${dir%%:*}=GNUstep/${dir#*:}\"\n"
   @"  done\n"
   @"} > \"$RUNTIME/etc/GNUstep/GNUstep.conf\"\n"
   @"{\n"
   @"  echo '#!/bin/sh'\n"
   @"  echo '# Starts the application with the GNUstep inside its bundle (written by ProjectCenter).'\n"
   @"  echo 'here=$(dirname \"$(readlink -f \"$0\")\")'\n"
   @"  echo 'GNUSTEP_CONFIG_FILE=\"$here/etc/GNUstep/GNUstep.conf\"'\n"
   @"  echo 'LD_LIBRARY_PATH=\"$here/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\"'\n"
   @"  echo 'export GNUSTEP_CONFIG_FILE LD_LIBRARY_PATH'\n"
   @"  echo \"exec \\\"\\$here/../$EXE\\\" \\\"\\$@\\\"\"\n"
   @"} > \"$RUNTIME/run\"\n"
   @"chmod 755 \"$RUNTIME/run\"\n"
   @"echo \"Included GNUstep in $(basename \"$BUNDLE\")/GNUstep ($(du -sk \"$RUNTIME\" | cut -f1) KB)\"\n"];
}

/* $APPID, the application's ID (AppStream's and the desktop entry's): the
 * bundle's CFBundleIdentifier, else the project's, in the characters
 * AppStream allows; and plist_value, which reads the bundle's
 * Info-gnustep.plist: XML from the compiler and OpenStep from gnustep-make,
 * the line after <key>KEY</key>, or KEY = value;. */
static void AppendLinuxIdentifier(NSMutableString *s, NSDictionary *projectDict)
{
  NSString *identifier = [[PCDeployment productOfProject:projectDict] objectForKey:@"Identifier"];

  [s appendString:@"plist_value() {\n"
   @"  sed -n -e \"/<key>$1<\\/key>/{n;s/.*<string>\\(.*\\)<\\/string>.*/\\1/p;}\" \\\n"
   @"    -e \"s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\\\"\\{0,1\\}\\([^\\\";]*\\)\\\"\\{0,1\\};.*/\\1/p\" \\\n"
   @"    \"$APP/Resources/Info-gnustep.plist\" 2>/dev/null | head -n 1\n"
   @"}\n"
   @"APPID=$(plist_value CFBundleIdentifier)\n"
   @"case \"$APPID\" in *'$'*|'') APPID="];
  [s appendString:SQ([identifier rangeOfString:@"$"].location == NSNotFound ? identifier : @"")];
  [s appendString:@" ;; esac\n"
   @"if [ -z \"$APPID\" ]; then APPID=\"org.gnustep.$PKG\"; fi\n"
   @"APPID=$(printf '%s' \"$APPID\" | tr -c 'A-Za-z0-9._-' '_')\n"];
}

/* The icon of the desktop entry, with $ICON set to it: the Icon field's
 * file, else the application's own icon, which the bundle's
 * Info-gnustep.plist names: CFBundleIconFile, else NSIcon, the order in
 * which GNUstep looks (the compiler sets NSIcon from the target's app icon
 * set). Desktops show PNG, SVG and XPM icons. It goes in the hicolor icon
 * theme, named $APPID as AppStream wants it, in its size's folder; one of
 * a size the theme has no folder for in /usr/share/pixmaps. */
static void AppendLinuxIcon(NSMutableString *s, NSString *icon, NSDictionary *projectDict)
{
  if ([icon length])
  {
    NSString *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
    NSString *path = [icon isAbsolutePath] ? icon : [root stringByAppendingPathComponent:icon];

    [s appendFormat:@"ICON=%@\n", RootPath(path, root)];
  }
  else
  {
    [s appendString:@"ICON=''\n"
     @"for key in CFBundleIconFile NSIcon; do\n"
     @"  name=$(plist_value \"$key\")\n"
     @"  case \"$name\" in\n"
     @"    *.png|*.svg|*.xpm) if [ -f \"$APP/Resources/$name\" ]; then ICON=\"$APP/Resources/$name\"; break; fi ;;\n"
     @"  esac\n"
     @"done\n"];
  }
  [s appendString:@"if [ -n \"$ICON\" ]; then\n"
   @"  ICONDIR=/usr/share/pixmaps\n"
   @"  case \"$ICON\" in\n"
   @"    *.svg) ICONDIR=/usr/share/icons/hicolor/scalable/apps ;;\n"
   @"    *.png)\n"
   @"      WIDTH=$(od -An -j16 -N4 -tu1 \"$ICON\" | awk 'NF { print $1 * 16777216 + $2 * 65536 + $3 * 256 + $4; exit }')\n"
   @"      case \" 16 22 24 32 48 64 96 128 192 256 512 \" in\n"
   @"        *\" $WIDTH \"*) ICONDIR=\"/usr/share/icons/hicolor/${WIDTH}x$WIDTH/apps\" ;;\n"
   @"      esac ;;\n"
   @"  esac\n"
   @"  mkdir -p \"$STAGE$ICONDIR\"\n"
   @"  cp \"$ICON\" \"$STAGE$ICONDIR/$APPID.${ICON##*.}\"\n"
   @"fi\n"];
}

/* Text for an XML element. */
static NSString *XMLText(NSString *text)
{
  text = [text stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
  text = [text stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
  text = [text stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
  return [text stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
}

/* The AppStream metadata, /usr/share/metainfo/$APPID.metainfo.xml, with
 * which software centers (GNOME's Software, KDE's Discover) show and
 * install the package: name, summary, license, developer, its desktop
 * entry, command and release. */
static void AppendLinuxMetainfo(NSMutableString *s, NSDictionary *deployment, NSDictionary *projectDict,
                                NSString *display, NSString *categories, BOOL launcher)
{
  NSString *(^value)(NSString *) = ^NSString *(NSString *key) {
    return [PCDeployment valueForKey:key ofDeployment:deployment project:projectDict];
  };
  NSString *summary = value(@"Summary");
  NSString *license = value(@"License");
  NSString *homepage = value(@"Homepage");
  NSString *developer = value(@"Maintainer");
  NSRange  mail = [developer rangeOfString:@"<"];
  NSArray  *lines;
  NSMutableString *registered = [NSMutableString string];

  /* The desktop entry's categories, without those of its own (X-...) and
   * GNUstep, which freedesktop.org doesn't list. */
  for (NSString *category in [categories componentsSeparatedByString:@";"])
  {
    category = Trimmed(category);
    if ([category length] && ![category hasPrefix:@"X-"] && ![category isEqual:@"GNUstep"])
    {
      [registered appendFormat:@"<category>%@</category>", XMLText(category)];
    }
  }

  /* AppStream's license is an SPDX expression. */
  if ([[license lowercaseString] isEqual:@"proprietary"]) license = @"LicenseRef-proprietary";
  if (mail.location != NSNotFound) developer = Trimmed([developer substringToIndex:mail.location]);
  lines = @[@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            @"<component type=\"desktop-application\">"];
  [s appendString:@"mkdir -p \"$STAGE/usr/share/metainfo\"\n{\n"];
  for (NSString *line in lines) [s appendFormat:@"  echo %@\n", SQ(line)];
  [s appendString:@"  echo \"  <id>$APPID</id>\"\n"];
  lines = @[@"  <metadata_license>CC0-1.0</metadata_license>",
            [NSString stringWithFormat:@"  <project_license>%@</project_license>", XMLText(license)],
            [NSString stringWithFormat:@"  <name>%@</name>", XMLText(display)],
            [NSString stringWithFormat:@"  <summary>%@</summary>", XMLText(summary)],
            [NSString stringWithFormat:@"  <description><p>%@</p></description>", XMLText(summary)]];
  for (NSString *line in lines) [s appendFormat:@"  echo %@\n", SQ(line)];
  if ([developer length])
  {
    /* Its ID: the application's reverse domain, com.example of
     * com.example.App. */
    [s appendFormat:@"  echo \"  <developer id=\\\"${APPID%%.*}\\\">\"%@\n",
     SQ([NSString stringWithFormat:@"<name>%@</name></developer>", XMLText(developer)])];
  }
  if ([registered length])
  {
    [s appendFormat:@"  echo %@\n", SQ([NSString stringWithFormat:@"  <categories>%@</categories>", registered])];
  }
  if ([homepage length])
  {
    [s appendFormat:@"  echo %@\n", SQ([NSString stringWithFormat:@"  <url type=\"homepage\">%@</url>", XMLText(homepage)])];
  }
  [s appendString:@"  echo \"  <launchable type=\\\"desktop-id\\\">$APPID.desktop</launchable>\"\n"];
  if (launcher) [s appendString:@"  echo \"  <provides><binary>$PKG</binary></provides>\"\n"];
  /* A stock icon is one in the icon theme. */
  [s appendString:@"  case \"${ICONDIR:-}\" in */hicolor/*) echo \"  <icon type=\\\"stock\\\">$APPID</icon>\" ;; esac\n"
   @"  echo \"  <releases><release version=\\\"$VERSION\\\" date=\\\"$(date +%Y-%m-%d)\\\"/></releases>\"\n"
   @"  echo '  <content_rating type=\"oars-1.1\"/>'\n"
   @"  echo '</component>'\n"
   @"} > \"$STAGE/usr/share/metainfo/$APPID.metainfo.xml\"\n"];
}

/* The files of a Linux package in $STAGE: the bundle in the install
 * folder, the command and the desktop entry. */
static void AppendLinuxStage(NSMutableString *s, NSDictionary *deployment, NSDictionary *projectDict)
{
  NSString *install = [PCDeployment valueForKey:@"InstallFolder" ofDeployment:deployment project:projectDict];
  NSString *categories = [PCDeployment valueForKey:@"Categories" ofDeployment:deployment project:projectDict];
  NSString *icon = Trimmed([deployment objectForKey:@"Icon"]);
  NSString *display = [[PCDeployment productOfProject:projectDict] objectForKey:@"DisplayName"];
  BOOL     launcher = [[PCDeployment valueForKey:@"Launcher" ofDeployment:deployment project:projectDict] boolValue];
  BOOL     included = IncludesGNUstep(deployment, projectDict);
  NSString *start = included ? @"$DEST/$APPNAME/GNUstep/run" : @"$DEST/$APPNAME/$EXE";

  if (![install hasPrefix:@"/"]) install = [@"/" stringByAppendingString:install];
  [s appendFormat:@"DEST=%@\n", SQ(install)];
  [s appendString:@"STAGE=\"$BUILD/package\"\n"
   @"mkdir -p \"$STAGE$DEST\"\n"
   @"cp -R \"$APP\" \"$STAGE$DEST/\"\n"
   @"BUNDLE=\"$STAGE$DEST/$APPNAME\"\n"];
  if (included) AppendIncludeGNUstep(s);
  AppendLinuxIdentifier(s, projectDict);
  AppendLinuxIcon(s, icon, projectDict);
  if (launcher)
  {
    [s appendFormat:@"mkdir -p \"$STAGE/usr/bin\"\n"
     @"printf '#!/bin/sh\\nexec \"%%s\" \"$@\"\\n' \"%@\" > \"$STAGE/usr/bin/$PKG\"\n"
     @"chmod 755 \"$STAGE/usr/bin/$PKG\"\n"
     @"COMMAND=\"$PKG\"\n", start];
  }
  else
  {
    [s appendFormat:@"COMMAND=\"%@\"\n", start];
  }
  if ([categories length])
  {
    if (![categories hasSuffix:@";"]) categories = [categories stringByAppendingString:@";"];
    [s appendString:@"mkdir -p \"$STAGE/usr/share/applications\"\n"];
    [s appendFormat:@"{\n"
     @"  echo '[Desktop Entry]'\n"
     @"  echo 'Type=Application'\n"
     @"  echo %@\n"
     @"  echo \"Exec=$COMMAND %%F\"\n"
     @"  echo %@\n"
     @"  echo 'Terminal=false'\n",
     SQ([@"Name=" stringByAppendingString:display]), SQ([@"Categories=" stringByAppendingString:categories])];
    [s appendString:@"  if [ -n \"$ICON\" ]; then echo \"Icon=$APPID\"; fi\n"
     @"} > \"$STAGE/usr/share/applications/$APPID.desktop\"\n"];
    AppendLinuxMetainfo(s, deployment, projectDict, display, categories, launcher);
  }
}

/* In ProjectCenter's image, GNUstep is a package of its own, which the
 * application's package depends on: it goes next to it. */
static void AppendRuntimePackage(NSMutableString *s, NSString *extension)
{
  /* The container's, or a cross toolchain's (make-toolchain.sh). */
  [s appendFormat:@"for runtime in /opt/projectcenter/packages/*.%@ ${GNUSTEP_TOOLCHAIN:+\"$GNUSTEP_TOOLCHAIN\"/packages/*.%@}; do\n"
   @"  if [ -f \"$runtime\" ]; then\n"
   @"    cp \"$runtime\" \"$OUT/\"\n"
   @"    echo \"Copied GNUstep's package $(basename \"$runtime\"), which the application needs\"\n"
   @"  fi\n"
   @"done\n", extension, extension];
}

static NSString *DebianScript(NSDictionary *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(NSString *) = ^NSString *(NSString *key) {
    return [PCDeployment valueForKey:key ofDeployment:deployment project:projectDict];
  };
  NSString        *homepage = value(@"Homepage");

  [s appendFormat:@"PKG=%@\nVERSION=%@\nARCH=%@\n", SQ(value(@"PackageName")), SQ(value(@"Version")),
   SQ(value(@"Architecture"))];
  AppendLinuxStage(s, deployment, projectDict);
  [s appendFormat:@"DEPENDS=%@\n", SQ(value(@"Depends"))];
  if ([value(@"AutomaticDependencies") boolValue])
  {
    BOOL included = IncludesGNUstep(deployment, projectDict);

    /* The packages of the linked libraries and of GNUstep's back end, other
     * than the libraries in the bundle: a cross toolchain's debian-depends
     * answers from its sysroot. */
    [s appendString:@"if [ -n \"${GNUSTEP_TOOLCHAIN:-}\" ] && [ -x \"$GNUSTEP_TOOLCHAIN/bin/debian-depends\" ]; then\n"
     @"  FOUND=$(\"$GNUSTEP_TOOLCHAIN/bin/debian-depends\" \"$BUNDLE\")\n"
     @"  if [ -n \"$FOUND\" ]; then DEPENDS=\"${DEPENDS:+$DEPENDS, }$FOUND\"; fi\n"
     @"elif command -v dpkg-query >/dev/null 2>&1 && command -v ldd >/dev/null 2>&1; then\n"
     @"  FOUND=$( {\n"
     @"    for binary in \"$BUNDLE/$EXE\" $(find \"$BUNDLE\" -type f \\( -name '*.so*' -o -path '*/GNUstep/bin/*' \\)); do\n"
     @"      LD_LIBRARY_PATH=\"$BUNDLE/GNUstep/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\" ldd \"$binary\" 2>/dev/null \\\n"
     @"        | awk '$3 ~ /^\\// { print $3 }'\n"
     @"    done | sort -u | while read -r library; do\n"
     @"      [ -n \"$library\" ] || continue\n"
     @"      [ -e \"$BUNDLE/GNUstep/lib/$(basename \"$library\")\" ] && continue\n"
     @"      dpkg -S \"$library\" 2>/dev/null || dpkg -S \"$(readlink -f \"$library\")\" 2>/dev/null\n"
     @"    done\n"];
    if (!included)
    {
      [s appendString:@"    dpkg -S '*/Bundles/libgnustep-back*' 2>/dev/null | head -n 1\n"];
    }
    [s appendString:@"  } | cut -d: -f1 | sort -u | paste -sd, - | sed 's/,/, /g')\n"
     @"  if [ -n \"$FOUND\" ]; then DEPENDS=\"${DEPENDS:+$DEPENDS, }$FOUND\"; fi\n"
     @"fi\n"];
  }
  [s appendString:@"mkdir -p \"$STAGE/DEBIAN\"\n"
   @"SIZE=$(du -sk \"$STAGE\" | cut -f1)\n"
   @"{\n"
   @"  echo \"Package: $PKG\"\n"
   @"  echo \"Version: $VERSION\"\n"
   @"  echo \"Architecture: $ARCH\"\n"];
  [s appendFormat:@"  echo %@\n", SQ([@"Maintainer: " stringByAppendingString:value(@"Maintainer")])];
  [s appendFormat:@"  echo %@\n", SQ([@"Section: " stringByAppendingString:value(@"Section")])];
  [s appendString:@"  echo 'Priority: optional'\n"
   @"  echo \"Installed-Size: $SIZE\"\n"
   @"  if [ -n \"$DEPENDS\" ]; then echo \"Depends: $DEPENDS\"; fi\n"];
  if ([homepage length]) [s appendFormat:@"  echo %@\n", SQ([@"Homepage: " stringByAppendingString:homepage])];
  [s appendFormat:@"  echo %@\n", SQ([@"Description: " stringByAppendingString:value(@"Summary")])];
  [s appendString:@"} > \"$STAGE/DEBIAN/control\"\n"];
  [s appendFormat:@"FILE=%@\n", SQ([PCDeployment fileNameOfDeployment:deployment project:projectDict])];
  [s appendString:@"echo \"Packaging $FILE...\"\n"
   @"if dpkg-deb --help 2>/dev/null | grep -q root-owner-group; then\n"
   @"  dpkg-deb --root-owner-group --build \"$STAGE\" \"$OUT/$FILE\"\n"
   @"else\n"
   @"  dpkg-deb --build \"$STAGE\" \"$OUT/$FILE\"\n"
   @"fi\n"];
  if (!IncludesGNUstep(deployment, projectDict)) AppendRuntimePackage(s, @"deb");
  return s;
}

static NSString *RPMScript(NSDictionary *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(NSString *) = ^NSString *(NSString *key) {
    return [PCDeployment valueForKey:key ofDeployment:deployment project:projectDict];
  };
  NSString        *homepage = value(@"Homepage");
  BOOL            launcher = [value(@"Launcher") boolValue];

  [s appendFormat:@"PKG=%@\nVERSION=%@\nARCH=%@\n", SQ(value(@"PackageName")),
   SQ([value(@"Version") stringByReplacingOccurrencesOfString:@"-" withString:@"_"]), SQ(value(@"Architecture"))];
  AppendLinuxStage(s, deployment, projectDict);
  if (IncludesGNUstep(deployment, projectDict))
  {
    [s appendString:@"OWN=$(ls \"$BUNDLE/GNUstep/lib\" | sed 's/\\.so.*//' | sort -u | paste -sd'|' -)\n"];
  }
  [s appendFormat:@"REQUIRES=%@\n", SQ(value(@"Depends"))];
  if ([value(@"AutomaticDependencies") boolValue])
  {
    /* rpmbuild finds them on Fedora. A cross toolchain's rpmbuild (on a
     * Mac) has no ELF reader: its rpm-requires answers from the sysroot. */
    [s appendString:@"if [ -n \"${GNUSTEP_TOOLCHAIN:-}\" ] && [ -x \"$GNUSTEP_TOOLCHAIN/bin/rpm-requires\" ]; then\n"
     @"  FOUND=$(\"$GNUSTEP_TOOLCHAIN/bin/rpm-requires\" \"$BUNDLE\")\n"
     @"  if [ -n \"$FOUND\" ]; then REQUIRES=\"${REQUIRES:+$REQUIRES, }$FOUND\"; fi\n"
     @"fi\n"];
  }
  /* rpmbuild's tree is a temporary folder: rpmbuild removes its build
   * folder with an rm that fails when Finder, showing the folder, writes a
   * .DS_Store into it meanwhile. */
  [s appendString:@"TOP=$(mktemp -d \"${TMPDIR:-/tmp}/projectcenter-rpm.XXXXXX\")\n"
   @"mkdir -p \"$TOP/SPECS\" \"$TOP/RPMS\" \"$TOP/BUILD\"\n"
   @"SPEC=\"$TOP/SPECS/$PKG.spec\"\n"
   @"{\n"
   @"  echo \"Name: $PKG\"\n"
   @"  echo \"Version: $VERSION\"\n"];
  if (IncludesGNUstep(deployment, projectDict))
  {
    /* GNUstep in the bundle: its libraries are the package's own. */
    [s appendString:@"  echo \"%global __provides_exclude_from ^$DEST/$APPNAME/GNUstep/\"\n"
     @"  echo \"%global __requires_exclude ^($OWN)\\\\.so\"\n"];
  }
  [s appendFormat:@"  echo %@\n", SQ([@"Release: " stringByAppendingString:value(@"Release")])];
  [s appendFormat:@"  echo %@\n", SQ([@"Summary: " stringByAppendingString:value(@"Summary")])];
  [s appendFormat:@"  echo %@\n", SQ([@"License: " stringByAppendingString:value(@"License")])];
  if ([homepage length]) [s appendFormat:@"  echo %@\n", SQ([@"URL: " stringByAppendingString:homepage])];
  [s appendString:@"  if [ -n \"$REQUIRES\" ]; then echo \"Requires: $REQUIRES\"; fi\n"];
  [s appendFormat:@"  echo 'AutoReqProv: %@'\n", [value(@"AutomaticDependencies") boolValue] ? @"yes" : @"no"];
  [s appendFormat:@"  echo; echo '%%description'; echo %@; echo\n", SQ(value(@"Summary"))];
  [s appendString:@"  echo '%install'\n"
   @"  echo 'mkdir -p %{buildroot}'\n"
   @"  echo \"cp -R '$STAGE'/. %{buildroot}/\"\n"
   @"  echo; echo '%files'\n"
   @"  echo \"\\\"$DEST/$APPNAME\\\"\"\n"];
  if (launcher) [s appendString:@"  echo \"/usr/bin/$PKG\"\n"];
  /* The desktop entry, icon and metadata. */
  [s appendString:@"  if [ -d \"$STAGE/usr/share\" ]; then\n"
   @"    (cd \"$STAGE\" && find usr/share -type f ! -path \"${DEST#/}/*\") | sed 's|^\\(.*\\)$|\"/\\1\"|'\n"
   @"  fi\n"
   @"} > \"$SPEC\"\n"];
  [s appendFormat:@"FILE=%@\n", SQ([PCDeployment fileNameOfDeployment:deployment project:projectDict])];
  /* No post-install processing: a cross build's binaries are not for this
   * computer's strip. The target's system is Linux, also on a Mac, whose
   * rpm has no platform for it. In the C locale, as libmagic's patterns are
   * invalid ranges in a macOS UTF-8 one. In the v4 format that Fedora and
   * openSUSE ship, which rpm 6 (Homebrew's) doesn't write by default and
   * Fedora's Software can't open. */
  [s appendString:@"echo \"Packaging $FILE...\"\n"
   @"LC_ALL=C rpmbuild -bb --target \"$ARCH-linux\" --define \"_topdir $TOP\" --define '__os_install_post %{nil}' "
   @"--define '__arch_install_post %{nil}' --define '_build_id_links none' --define '_rpmformat 4' "
   @"--define \"_target_platform $ARCH-linux-gnu\" \"$SPEC\"\n"
   @"MADE=$(find \"$TOP/RPMS\" -type f -name '*.rpm' | head -n 1)\n"
   @"if [ -z \"$MADE\" ]; then echo \"error: rpmbuild made no package\" >&2; exit 1; fi\n"
   @"cp \"$MADE\" \"$OUT/$FILE\"\n"
   @"rm -rf \"$TOP\" 2>/dev/null || true\n"];
  if (!IncludesGNUstep(deployment, projectDict)) AppendRuntimePackage(s, @"rpm");
  return s;
}

static NSString *TarScript(NSDictionary *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];

  [s appendString:@"TARDIR=\"$(dirname \"$APP\")\"\n"];
  if (IncludesGNUstep(deployment, projectDict))
  {
    [s appendString:@"TARDIR=\"$BUILD/tar\"\n"
     @"rm -rf \"$TARDIR\"\n"
     @"mkdir -p \"$TARDIR\"\n"
     @"cp -R \"$APP\" \"$TARDIR/\"\n"
     @"BUNDLE=\"$TARDIR/$APPNAME\"\n"];
    AppendIncludeGNUstep(s);
  }
  [s appendFormat:@"FILE=%@\n"
   @"echo \"Packaging $FILE...\"\n"
   @"tar -czf \"$OUT/$FILE\" -C \"$TARDIR\" \"$APPNAME\"\n",
   SQ([PCDeployment fileNameOfDeployment:deployment project:projectDict])];
  return s;
}

static NSString *WindowsScript(NSDictionary *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *folders = [PCDeployment valueForKey:@"LibraryFolders" ofDeployment:deployment project:projectDict];
  NSString        *architecture = [PCDeployment valueForKey:@"Architecture" ofDeployment:deployment project:projectDict];

  [s appendString:@"PACKAGE=\"$BUILD/package\"\n"
   @"mkdir -p \"$PACKAGE/$EXE\"\n"
   @"cp -R \"$APP\" \"$PACKAGE/$EXE/\"\n"
   @"DLLDIR=\"$PACKAGE/$EXE/$APPNAME\"\n"];
  if ([[PCDeployment valueForKey:@"IncludeLibraries" ofDeployment:deployment project:projectDict] boolValue])
  {
    /* The DLLs the executable needs, and theirs, from GNUstep's folders;
     * Windows' own are not found there and stay out. */
    [s appendFormat:@"OBJDUMP=''\n"
     @"for tool in %@-w64-mingw32-objdump objdump llvm-objdump; do\n"
     @"  if command -v \"$tool\" >/dev/null 2>&1; then OBJDUMP=\"$tool\"; break; fi\n"
     @"done\n"
     @"DIRS=\"$GNUSTEP_SYSTEM_TOOLS:$GNUSTEP_LOCAL_TOOLS:$GNUSTEP_SYSTEM_LIBRARIES:$GNUSTEP_LOCAL_LIBRARIES:\"%@\":$PATH\"\n",
     architecture, SQ(folders)];
    [s appendString:@"if [ -z \"$OBJDUMP\" ]; then\n"
     @"  echo \"warning: no objdump, so the DLLs are not included\"\n"
     @"else\n"
     @"  find \"$DLLDIR\" -maxdepth 1 -iname '*.exe' > \"$BUILD/todo\"\n"
     @"  while [ -s \"$BUILD/todo\" ]; do\n"
     @"    binary=$(head -n 1 \"$BUILD/todo\")\n"
     @"    sed '1d' \"$BUILD/todo\" > \"$BUILD/todo.next\"; mv \"$BUILD/todo.next\" \"$BUILD/todo\"\n"
     @"    for dll in $(\"$OBJDUMP\" -p \"$binary\" 2>/dev/null | sed -n 's/^[[:space:]]*DLL Name: //p' | tr -d '\\r'); do\n"
     @"      [ -f \"$DLLDIR/$dll\" ] && continue\n"
     @"      found=''\n"
     @"      OLDIFS=\"$IFS\"; IFS=:\n"
     @"      for dir in $DIRS; do\n"
     @"        if [ -n \"$dir\" ] && [ -f \"$dir/$dll\" ]; then found=\"$dir/$dll\"; break; fi\n"
     @"      done\n"
     @"      IFS=\"$OLDIFS\"\n"
     @"      [ -n \"$found\" ] || continue\n"
     @"      cp \"$found\" \"$DLLDIR/\"\n"
     @"      echo \"Included $dll\"\n"
     @"      echo \"$DLLDIR/$dll\" >> \"$BUILD/todo\"\n"
     @"    done\n"
     @"  done\n"
     @"fi\n"];
  }
  [s appendFormat:@"FILE=%@\n", SQ([PCDeployment fileNameOfDeployment:deployment project:projectDict])];
  [s appendString:@"echo \"Packaging $FILE...\"\n"
   @"cd \"$PACKAGE\"\n"
   @"if command -v zip >/dev/null 2>&1; then\n"
   @"  zip -qr \"$OUT/$FILE\" \"$EXE\"\n"
   @"elif command -v ditto >/dev/null 2>&1; then\n"
   @"  ditto -c -k --keepParent \"$EXE\" \"$OUT/$FILE\"\n"
   @"else\n"
   @"  bsdtar -a -cf \"$OUT/$FILE\" \"$EXE\"\n"
   @"fi\n"
   @"cd \"$ROOT\"\n"];
  return s;
}

static NSString *MacScript(NSDictionary *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(NSString *) = ^NSString *(NSString *key) {
    return [PCDeployment valueForKey:key ofDeployment:deployment project:projectDict];
  };
  NSString        *project = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString        *root = [project stringByDeletingLastPathComponent];
  NSString        *architecture = value(@"Architecture");
  NSString        *identity = value(@"SigningIdentity");
  NSString        *notary = value(@"NotaryProfile");
  NSString        *product = [[PCDeployment productOfProject:projectDict] objectForKey:@"Product"];
  BOOL            dmg = [value(@"Format") isEqual:@"dmg"];

  [s appendString:@"set -e\n"
   @"rm -rf \"$BUILD\"\n"
   @"mkdir -p \"$BUILD\" \"$OUT\"\n"];
  [s appendFormat:@"ARCHIVE=\"$BUILD/\"%@\n", SQ([product stringByAppendingPathExtension:@"xcarchive"])];
  [s appendFormat:@"echo \"Archiving the scheme %@ (%@)...\"\n", value(@"Scheme"), value(@"Configuration")];
  [s appendFormat:@"xcodebuild -project %@ -scheme %@ -configuration %@ -destination 'generic/platform=macOS' "
   @"-archivePath \"$ARCHIVE\"", RootPath(project, root), SQ(value(@"Scheme")), SQ(value(@"Configuration"))];
  if ([architecture isEqual:@"universal"]) [s appendString:@" ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO"];
  else if ([architecture length]) [s appendFormat:@" ARCHS=%@ ONLY_ACTIVE_ARCH=NO", SQ(architecture)];
  [s appendString:@" archive\n"
   @"APP=$(find \"$ARCHIVE/Products\" -type d -name '*.app' -prune | head -n 1)\n"
   @"if [ -z \"$APP\" ]; then echo \"error: the archive holds no application\" >&2; exit 1; fi\n"
   @"APPNAME=$(basename \"$APP\")\n"];
  if ([identity length])
  {
    [s appendFormat:@"IDENTITY=%@\n"
     @"echo \"Signing $APPNAME...\"\n"
     @"codesign --force --deep --options runtime --timestamp --sign \"$IDENTITY\" \"$APP\"\n", SQ(identity)];
  }
  [s appendFormat:@"FILE=%@\n", SQ([PCDeployment fileNameOfDeployment:deployment project:projectDict])];
  if ([notary length]) [s appendFormat:@"NOTARY=%@\n", SQ(notary)];
  if (dmg)
  {
    [s appendFormat:@"echo \"Making the disk image $FILE...\"\n"
     @"STAGE=\"$BUILD/dmg\"\n"
     @"mkdir -p \"$STAGE\"\n"
     @"cp -R \"$APP\" \"$STAGE/\"\n"
     @"ln -s /Applications \"$STAGE/Applications\"\n"
     @"hdiutil create -volname %@ -srcfolder \"$STAGE\" -ov -format UDZO \"$OUT/$FILE\"\n",
     SQ([[PCDeployment productOfProject:projectDict] objectForKey:@"DisplayName"])];
    if ([identity length]) [s appendString:@"codesign --force --timestamp --sign \"$IDENTITY\" \"$OUT/$FILE\"\n"];
    if ([notary length])
    {
      [s appendString:@"echo \"Notarizing $FILE...\"\n"
       @"xcrun notarytool submit \"$OUT/$FILE\" --keychain-profile \"$NOTARY\" --wait\n"
       @"xcrun stapler staple \"$OUT/$FILE\"\n"];
    }
  }
  else
  {
    [s appendString:@"echo \"Making the zip archive $FILE...\"\n"
     @"ditto -c -k --keepParent \"$APP\" \"$OUT/$FILE\"\n"];
    if ([notary length])
    {
      /* The ticket is stapled to the application, which is zipped again. */
      [s appendString:@"echo \"Notarizing $APPNAME...\"\n"
       @"xcrun notarytool submit \"$OUT/$FILE\" --keychain-profile \"$NOTARY\" --wait\n"
       @"xcrun stapler staple \"$APP\"\n"
       @"rm -f \"$OUT/$FILE\"\n"
       @"ditto -c -k --keepParent \"$APP\" \"$OUT/$FILE\"\n"];
    }
  }
  return s;
}

/* A file name for a deployment's script. */
static NSString *Identifier(NSDictionary *deployment, NSUInteger index)
{
  NSMutableString *name = [NSMutableString stringWithFormat:@"%lu-", (unsigned long)index + 1];
  NSString        *title = Trimmed([deployment objectForKey:@"Name"]);
  NSCharacterSet  *allowed = [NSCharacterSet alphanumericCharacterSet];
  NSUInteger      i;

  if (![title length]) title = [deployment objectForKey:@"Kind"];
  for (i = 0; i < [title length] && [name length] < 40; i++)
  {
    unichar c = [title characterAtIndex:i];

    if (c < 128 && [allowed characterIsMember:c]) [name appendFormat:@"%C", c];
    else if (![name hasSuffix:@"-"]) [name appendString:@"-"];
  }
  while ([name hasSuffix:@"-"]) [name deleteCharactersInRange:NSMakeRange([name length] - 1, 1)];
  return name;
}

+ (NSDictionary *)archiveScriptsForProject:(NSDictionary *)projectDict
                               deployments:(NSArray *)deployments
                                    folder:(NSString *)folder
                                  makeTool:(NSString *)makeTool
{
  NSString            *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
  NSString            *prefix = [root stringByAppendingString:@"/"];
  BOOL                outInside = [folder hasPrefix:prefix];
  BOOL                containers = NO;
  NSString            *nativeMakefiles = [self _nativeMakefiles];
  NSString            *containerTool = [self _containerTool];
  NSMutableDictionary *scripts = [NSMutableDictionary dictionary];
  NSMutableString     *main = [NSMutableString string];
  NSUInteger          index = 0;

  [main appendString:@"#!/bin/sh\n# Archive: written by ProjectCenter.\n"
   @"PATH=\"$PATH:/usr/local/bin:/opt/homebrew/bin:/opt/local/bin:"
   @"/Applications/Docker.app/Contents/Resources/bin\"\n"
   @"export PATH\n"];
  [main appendFormat:@"ROOT=%@\nOUT=%@\n", SQ(root), SQ(folder)];
  [main appendString:@"mkdir -p \"$OUT\" || exit 1\n"
   @"FAILED=''\n"
   @"DONE=0\n"];
  for (NSDictionary *deployment in deployments)
  {
    if ([[self valueForKey:@"Build" ofDeployment:deployment project:projectDict] isEqual:@"Container"]
        && IsGNUstepKind([deployment objectForKey:@"Kind"]))
    {
      containers = YES;
    }
  }
  if (containers)
  {
    NSString *sources = [[[NSUserDefaults standardUserDefaults] stringForKey:@"GNUstepSources"]
                         stringByExpandingTildeInPath];

    /* The container tool, whether it runs, and ProjectCenter's image, built
     * once for each platform when it is missing (others are pulled). */
    [main appendFormat:@"CONTAINER=${CONTAINER:-%@}\n", SQ(containerTool ? [containerTool lastPathComponent] : @"docker")];
    [main appendFormat:@"GNUSTEP_SOURCES=${GNUSTEP_SOURCES:-%@}\n", SQ(sources)];
    NSMutableArray *themeFolders = [NSMutableArray array];
    NSMutableArray *themeURLs = [NSMutableArray array];
    BOOL           folder;

    for (NSString *theme in [self themeSources])
    {
      [([[NSFileManager defaultManager] fileExistsAtPath:theme isDirectory:&folder] && folder
        ? themeFolders : themeURLs) addObject:theme];
    }
    [main appendFormat:@"IMAGE_VERSION=%@\n", SQ(ImageVersion)];
    /* The other themes (GNUstepThemes): folders copied into the image's
     * context, git URLs cloned in it; THEMES is the image's themes label. */
    [main appendFormat:@"THEME_FOLDERS=%@\n", SQ([themeFolders componentsJoinedByString:@"\n"])];
    [main appendFormat:@"THEME_URLS=%@\n", SQ([themeURLs componentsJoinedByString:@" "])];
    [main appendFormat:@"THEMES=%@\n", SQ([[self themeSources] componentsJoinedByString:@" "])];
    [main appendString:@"container_ready() {\n"
     @"  if ! command -v \"$CONTAINER\" >/dev/null 2>&1; then\n"
     @"    echo \"error: $CONTAINER is not installed (on a Mac: brew install colima docker)\" >&2\n"
     @"    return 1\n"
     @"  fi\n"
     @"  if ! diagnostic=$(\"$CONTAINER\" info 2>&1 >/dev/null); then\n"
     @"    echo \"error: cannot connect to $CONTAINER. Check that its engine is running.\" >&2\n"
     @"    if [ -n \"$diagnostic\" ]; then printf '%s\\n' \"$diagnostic\" >&2; fi\n"
     @"    return 1\n"
     @"  fi\n"
     @"}\n"
     @"container_image() {\n"
     @"  image=\"$1\"\n"
     @"  platform=\"$2\"\n"
     @"  case \"$image\" in\n"
     @"    projectcenter-gnustep:debian-*) base=debian:trixie ;;\n"
     @"    projectcenter-gnustep:ubuntu-*) base=ubuntu:noble ;;\n"
     @"    projectcenter-gnustep:fedora-*) base=fedora:latest ;;\n"
     @"    projectcenter-gnustep:*)\n"
     @"      echo \"error: ProjectCenter makes the images projectcenter-gnustep:debian, :ubuntu and :fedora, not $image\" >&2\n"
     @"      return 1 ;;\n"
     @"    *) return 0 ;;\n"
     @"  esac\n"
     @"  version=\"$(\"$CONTAINER\" image inspect --format '{{ index .Config.Labels \"org.gnustep.projectcenter.image\" }}' \"$image\" 2>/dev/null)\"\n"
     @"  themes=\"$(\"$CONTAINER\" image inspect --format '{{ index .Config.Labels \"org.gnustep.projectcenter.themes\" }}' \"$image\" 2>/dev/null)\"\n"
     @"  case \"$version\" in\n"
     @"    \"$IMAGE_VERSION\")\n"
     @"      [ \"$themes\" = \"$THEMES\" ] && return 0\n"
     @"      echo \"The image $image has the themes '$themes', not '$THEMES': building it again\" ;;\n"
     @"    '') ;;\n"
     @"    *) echo \"The image $image is of version $version, not $IMAGE_VERSION: building it again\" ;;\n"
     @"  esac\n"
     @"  context=\"$ROOT/build/Deployment/image\"\n"
     @"  rm -rf \"$context\"\n"
     @"  mkdir -p \"$context/sources\" || return 1\n"
     @"  : > \"$context/sources/.keep\"\n"
     @"  mkdir -p \"$context/themes\" || return 1\n"
     @"  : > \"$context/themes/.keep\"\n"
     @"  printf '%s\\n' \"$THEME_FOLDERS\" | while IFS= read -r folder; do\n"
     @"    [ -n \"$folder\" ] && [ -d \"$folder\" ] || continue\n"
     @"    mkdir -p \"$context/themes/$(basename \"$folder\")\"\n"
     @"    (cd \"$folder\" && tar -cf - --exclude .git --exclude ./obj --exclude ./build --exclude .DS_Store .) \\\n"
     @"      | (cd \"$context/themes/$(basename \"$folder\")\" && tar -xf -) || exit 1\n"
     @"  done || return 1\n"
     @"  cp \"$ROOT/build/Deployment/GNUstep-image.Dockerfile\" \"$context/Dockerfile\" || return 1\n"
     @"  cp \"$ROOT/build/Deployment/gnustep-image.sh\" \"$context/\" || return 1\n"
     @"  from='clones of the GNUstep repositories'\n"
     @"  if [ -n \"$GNUSTEP_SOURCES\" ] && [ -d \"$GNUSTEP_SOURCES\" ]; then\n"
     @"    for source in \"$GNUSTEP_SOURCES\"/libdispatch \"$GNUSTEP_SOURCES\"/libobjc2 \"$GNUSTEP_SOURCES\"/tools-make \"$GNUSTEP_SOURCES\"/libs-base \\\n"
     @"        \"$GNUSTEP_SOURCES\"/libs-gui \"$GNUSTEP_SOURCES\"/libs-back \"$GNUSTEP_SOURCES\"/[Gg][Tt][Kk]4[Nn]ative*; do\n"
     @"      [ -d \"$source\" ] || continue\n"
     @"      mkdir -p \"$context/sources/$(basename \"$source\")\"\n"
     @"      (cd \"$source\" && tar -cf - --exclude .git --exclude ./build --exclude ./obj --exclude .DS_Store .) \\\n"
     @"        | (cd \"$context/sources/$(basename \"$source\")\" && tar -xf -) || return 1\n"
     @"    done\n"
     @"    from=\"$GNUSTEP_SOURCES (clones for what it lacks)\"\n"
     @"  fi\n"
     @"  echo \"Building the image $image for $platform from $from; this is done once and takes a while...\"\n"
     @"  \"$CONTAINER\" build --platform \"$platform\" --build-arg \"BASE=$base\" --build-arg \"THEME_URLS=$THEME_URLS\" \\\n"
     @"    --build-arg \"THEMES=$THEMES\" -t \"$image\" \"$context\"\n"
     @"  status=$?\n"
     @"  rm -rf \"$context\"\n"
     @"  if [ \"$status\" != 0 ]; then echo \"error: the image $image could not be built\" >&2; fi\n"
     @"  return \"$status\"\n"
     @"}\n"];
  }

  for (NSDictionary *deployment in deployments)
  {
    NSString        *kind = [deployment objectForKey:@"Kind"];
    NSString        *name = [self valueForKey:@"Name" ofDeployment:deployment project:projectDict];
    NSString        *identifier = Identifier(deployment, index++);
    NSString        *file = [identifier stringByAppendingPathExtension:@"sh"];
    NSString        *build = [self valueForKey:@"Build" ofDeployment:deployment project:projectDict];
    NSMutableString *s = [NSMutableString string];
    NSString        *command;

    if ([self kindNamed:kind] == nil) continue;
    AppendPrologue(s, name, identifier);
    if ([kind isEqual:@"macOS"])
    {
      [s appendString:MacScript(deployment, projectDict)];
    }
    else
    {
      AppendGNUstepBuild(s, deployment, projectDict, makeTool, nativeMakefiles);
      if ([kind isEqual:@"Debian"]) [s appendString:DebianScript(deployment, projectDict)];
      else if ([kind isEqual:@"RPM"]) [s appendString:RPMScript(deployment, projectDict)];
      else if ([kind isEqual:@"Windows"]) [s appendString:WindowsScript(deployment, projectDict)];
      else [s appendString:TarScript(deployment, projectDict)];
    }
    [s appendString:@"echo \"Made $OUT/$FILE\"\n"];
    [scripts setObject:s forKey:file];

    if ([build isEqual:@"Container"] && IsGNUstepKind(kind))
    {
      NSString *setup = Trimmed([self valueForKey:@"Setup" ofDeployment:deployment project:projectDict]);
      NSString *platform = ContainerPlatform([self valueForKey:@"Architecture" ofDeployment:deployment
                                                       project:projectDict]);
      NSString *image = ContainerImage([self valueForKey:@"Image" ofDeployment:deployment project:projectDict],
                                       platform);
      /* The project is mounted where it is on this computer, so the
       * compiler's messages name its files as a native build does. */
      NSString *inner = [NSString stringWithFormat:@"%@exec /bin/sh \"$0\" \"$1\" \"$2\"",
                         [setup length] ? [setup stringByAppendingString:@" && "] : @""];

      command = [NSString stringWithFormat:@"container_ready && container_image %@ %@ && "
                 @"\"$CONTAINER\" run --rm --platform %@ -e HOST_UID=\"$(id -u)\" -e HOST_GID=\"$(id -g)\" "
                 @"-v \"$ROOT:$ROOT\"%@ -w \"$ROOT\" %@ /bin/sh -c %@ \"$ROOT/build/Deployment/\"%@ \"$ROOT\" \"$OUT\"",
                 SQ(image), SQ(platform), SQ(platform), outInside ? @"" : @" -v \"$OUT:$OUT\"", SQ(image),
                 SQ(inner), SQ(file)];
    }
    else
    {
      command = [NSString stringWithFormat:@"/bin/sh \"$ROOT/build/Deployment/\"%@ \"$ROOT\" \"$OUT\"", SQ(file)];
    }
    [main appendFormat:@"\necho %@\n", SQ([NSString stringWithFormat:@"=== %@ ===", name])];
    [main appendFormat:@"if %@; then\n"
     @"  DONE=$((DONE + 1))\n"
     @"else\n"
     @"  echo %@ >&2\n"
     @"  FAILED=\"$FAILED\"%@\n"
     @"fi\n", command, SQ([NSString stringWithFormat:@"error: %@ failed", name]),
     SQ([NSString stringWithFormat:@"\n  %@", name])];
  }
  [main appendString:@"\necho\n"
   @"echo \"Archived $DONE platform(s) to $OUT\"\n"
   @"if [ -n \"$FAILED\" ]; then\n"
   @"  printf 'Failed:%b\\n' \"$FAILED\"\n"
   @"  exit 1\n"
   @"fi\n"];
  [scripts setObject:main forKey:@"archive.sh"];
  return scripts;
}

+ (NSString *)writeArchiveScriptsForProject:(NSDictionary *)projectDict
                                deployments:(NSArray *)deployments
                                     folder:(NSString *)folder
                                   makeTool:(NSString *)makeTool
                                      error:(NSString **)error
{
  NSString      *root = [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
  NSString      *directory = [root stringByAppendingPathComponent:@"build/Deployment"];
  NSDictionary  *scripts = [self archiveScriptsForProject:projectDict deployments:deployments
                                                   folder:folder makeTool:makeTool];
  NSFileManager *fm = [NSFileManager defaultManager];

  if (error) *error = nil;
  if (root == nil)
  {
    if (error) *error = @"Archive needs an Xcode project.";
    return nil;
  }
  if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL])
  {
    if (error) *error = [NSString stringWithFormat:@"Cannot make %@.", directory];
    return nil;
  }
  for (NSString *name in scripts)
  {
    NSString *path = [directory stringByAppendingPathComponent:name];

    if (![[scripts objectForKey:name] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL])
    {
      if (error) *error = [NSString stringWithFormat:@"Cannot write %@.", path];
      return nil;
    }
    [fm setAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithShort:0755]
                                                  forKey:NSFilePosixPermissions]
         ofItemAtPath:path error:NULL];
  }
  /* ProjectCenter's compiler and image, where the container finds them. */
  for (NSString *name in DeploymentResources())
  {
    NSString *source = [self pathOfResource:name];
    NSString *path = [directory stringByAppendingPathComponent:name];

    if (source == nil) continue;
    [fm removeItemAtPath:path error:NULL];
    if (![fm copyItemAtPath:source toPath:path error:NULL])
    {
      if (error) *error = [NSString stringWithFormat:@"Cannot copy %@ to %@.", name, directory];
      return nil;
    }
  }
  return [directory stringByAppendingPathComponent:@"archive.sh"];
}

@end
