/*
 PCDeployment.m

 Deployment of an Xcode project: the packages that Archive builds of its
 targets, and the scripts that build and make them.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCToolchain.h"
#import "PCDeployment.h"
#import "PCPackageKind.h"
#import "PCXcodeProject.h"
#import "PCXcodeTarget.h"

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

/* ProjectCenter's own image, made from GNUstep-image.Dockerfile. */
static NSString *const OwnImagePrefix = @"projectcenter-gnustep:";

/* The org.gnustep.projectcenter.image label of GNUstep-image.Dockerfile:
 * archive.sh builds the image again when it has another one. Raise both
 * together when what the image holds changes. */
static NSString *const ImageVersion = @"10";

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

static NSString *ProjectFolder(NSDictionary *projectDict)
{
  return [[projectDict objectForKey:@"XCODE_PROJECT_PATH"] stringByDeletingLastPathComponent];
}

/* Whether the project has .swift files, which pc-xcode-build.py compiles
 * with SWIFTC: a cross toolchain sets it when it has Swift. */
static BOOL HasSwiftSources(NSDictionary *projectDict)
{
  for (NSString *file in [projectDict objectForKey:@"OTHER_SOURCES"])
  {
    if ([[[file pathExtension] lowercaseString] isEqual:@"swift"]) return YES;
  }
  return NO;
}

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

// --- The product

@implementation PCDeploymentProduct

static NSDate *ModificationDate(NSString *file)
{
  return [[[NSFileManager defaultManager] attributesOfItemAtPath:file error:NULL] fileModificationDate];
}

/* The files as they are now: path -> modification date, NSNull for a
 * missing one. */
static NSDictionary *Sources(NSArray *files)
{
  NSMutableDictionary *sources = [NSMutableDictionary dictionary];

  for (NSString *file in files)
  {
    NSDate *date = ModificationDate(file);

    [sources setObject:(date ? (id)date : (id)[NSNull null]) forKey:file];
  }
  return sources;
}

+ (PCDeploymentProduct *)productOfProject:(NSDictionary *)projectDict
{
  static NSMutableDictionary *products = nil;
  NSString            *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString            *name = [projectDict objectForKey:@"XCODE_TARGET"] ?: [projectDict objectForKey:@"PROJECT_NAME"];
  NSString            *key = [NSString stringWithFormat:@"%@\n%@", path ?: @"", name ?: @""];
  PCDeploymentProduct *product;

  @synchronized (self)
  {
    if (products == nil) products = [[NSMutableDictionary alloc] init];
    product = [[[products objectForKey:key] retain] autorelease];
    if (product == nil || ![Sources([product->sources allKeys]) isEqual:product->sources])
    {
      product = [self _readProductOfProject:projectDict];
      [products setObject:product forKey:key];
    }
  }
  return product;
}

+ (PCDeploymentProduct *)_readProductOfProject:(NSDictionary *)projectDict
{
  PCDeploymentProduct *product = [[[self alloc] init] autorelease];
  NSString            *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString            *name = [projectDict objectForKey:@"XCODE_TARGET"] ?: [projectDict objectForKey:@"PROJECT_NAME"];
  NSDictionary        *overview = path ? [PCXcodeProject overviewOfProjectAtPath:path error:NULL] : nil;
  NSMutableDictionary *settings = [NSMutableDictionary dictionary];
  PCXcodeTarget       *target = nil;
  NSDictionary        *info = nil;
  NSString            *productName, *version, *display, *identifier, *infoFile;
  NSMutableArray      *files = [NSMutableArray array];

  for (PCXcodeTarget *candidate in [PCXcodeTarget targetsOfOverview:overview])
  {
    if ([[candidate name] isEqual:name]) target = candidate;
  }
  /* Release, as Archive builds it; else the last configuration. */
  for (NSArray *configurations in @[[overview objectForKey:@"Configurations"] ?: @[],
                                    [target configurations] ?: @[]])
  {
    NSDictionary *chosen = [configurations lastObject];

    for (NSDictionary *configuration in configurations)
    {
      if ([[configuration objectForKey:@"Name"] isEqual:@"Release"]) chosen = configuration;
    }
    [settings addEntriesFromDictionary:[chosen objectForKey:@"ResolvedSettings"] ?: [chosen objectForKey:@"Settings"]];
  }
  if (name == nil) name = @"Application";
  [settings setObject:name forKey:@"TARGET_NAME"];
  productName = Expanded([settings objectForKey:@"PRODUCT_NAME"], settings);
  if (![productName length]) productName = [target productName];
  if (![productName length]) productName = name;
  [settings setObject:productName forKey:@"PRODUCT_NAME"];
  infoFile = Expanded([settings objectForKey:@"INFOPLIST_FILE"], settings);
  if (path) [files addObject:[path stringByAppendingPathComponent:@"project.pbxproj"]];
  if ([infoFile length] && path)
  {
    infoFile = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:infoFile];
    [files addObject:infoFile];
    info = [NSDictionary dictionaryWithContentsOfFile:infoFile];
    if (![info isKindOfClass:[NSDictionary class]]) info = nil;
  }
  version = Expanded([info objectForKey:@"CFBundleShortVersionString"], settings);
  if (![version length]) version = Expanded([settings objectForKey:@"MARKETING_VERSION"], settings);
  if (![version length]) version = @"1.0";
  display = Expanded([info objectForKey:@"CFBundleDisplayName"], settings);
  if (![display length]) display = Expanded([settings objectForKey:@"INFOPLIST_KEY_CFBundleDisplayName"], settings);
  if (![display length]) display = productName;
  identifier = Expanded([info objectForKey:@"CFBundleIdentifier"], settings);
  if (![identifier length]) identifier = Expanded([settings objectForKey:@"PRODUCT_BUNDLE_IDENTIFIER"], settings);

  product->targetName = [name copy];
  product->productName = [productName copy];
  product->displayName = [display copy];
  product->version = [version copy];
  product->identifier = [(identifier ?: @"") copy];
  product->sources = [Sources(files) retain];
  return product;
}

- (void)dealloc
{
  [targetName release];
  [productName release];
  [displayName release];
  [version release];
  [identifier release];
  [sources release];
  [super dealloc];
}

- (NSString *)targetName { return targetName; }
- (NSString *)productName { return productName; }
- (NSString *)displayName { return displayName; }
- (NSString *)version { return version; }
- (NSString *)identifier { return identifier; }

@end

// --- A deployment

@implementation PCDeployment

+ (instancetype)deploymentWithFormat:(PCPackageFormat)format values:(NSDictionary *)someValues
{
  PCPackageKind *aKind = [PCPackageKind kindWithFormat:format];

  return aKind ? [[[self alloc] initWithKind:aKind values:someValues] autorelease] : nil;
}

- (instancetype)initWithKind:(PCPackageKind *)aKind values:(NSDictionary *)someValues
{
  if ((self = [super init]))
  {
    kind = [aKind retain];
    enabled = YES;
    values = [[NSMutableDictionary alloc] init];
    for (PCDeploymentSetting setting in someValues)
    {
      [self setOwnValue:[someValues objectForKey:setting] forSetting:setting];
    }
  }
  return self;
}

- (void)dealloc
{
  [kind release];
  [targetName release];
  [name release];
  [architecture release];
  [values release];
  [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
  PCDeployment *copy = [[PCDeployment allocWithZone:zone] initWithKind:kind values:values];

  [copy setTargetName:targetName];
  [copy setName:name];
  [copy setArchitecture:architecture];
  [copy setEnabled:enabled];
  return copy;
}

static BOOL Same(id a, id b)
{
  return a == b || [a isEqual:b];
}

- (BOOL)isEqual:(id)other
{
  PCDeployment *o = other;

  if (![other isKindOfClass:[PCDeployment class]]) return NO;
  return Same(kind, o->kind) && Same(targetName, o->targetName) && Same(name, o->name)
    && Same(architecture, o->architecture) && enabled == o->enabled && [values isEqual:o->values];
}

- (NSUInteger)hash
{
  return [[kind format] hash] ^ [targetName hash] ^ [architecture hash];
}

- (NSString *)description
{
  return [NSString stringWithFormat:@"<%@ %@ of %@ (%@) %@>", [self class], [self name], targetName,
          architecture ?: @"default", values];
}

- (PCPackageKind *)kind { return kind; }
- (PCPackageFormat)format { return [kind format]; }
- (NSString *)targetName { return targetName; }
- (void)setTargetName:(NSString *)aName { ASSIGNCOPY(targetName, aName); }
- (NSString *)name { return [name length] ? name : [kind title]; }
- (void)setName:(NSString *)aName { ASSIGNCOPY(name, aName); }
- (BOOL)isEnabled { return enabled; }
- (void)setEnabled:(BOOL)flag { enabled = flag; }

- (NSString *)architecture
{
  return [architecture length] ? architecture : [kind defaultArchitecture];
}

- (void)setArchitecture:(NSString *)anArchitecture
{
  ASSIGNCOPY(architecture, anArchitecture);
}

- (NSDictionary *)values
{
  return [NSDictionary dictionaryWithDictionary:values];
}

- (NSString *)ownValueForSetting:(PCDeploymentSetting)setting
{
  return [values objectForKey:setting];
}

- (void)setOwnValue:(NSString *)value forSetting:(PCDeploymentSetting)setting
{
  value = Trimmed(value);
  if ([value length]) [values setObject:value forKey:setting];
  else [values removeObjectForKey:setting];
}

/* The defaults that don't depend on the project or the computer. */
static NSDictionary *FixedDefaults(void)
{
  return @{PCDeploymentSettingAutomaticDependencies: @"YES",
           PCDeploymentSettingLauncher: @"YES",
           PCDeploymentSettingIncludeLibraries: @"YES",
           PCDeploymentSettingIncludeGNUstep: @"YES",
           PCDeploymentSettingMacArchiveFormat: @"zip",
           PCDeploymentSettingSection: @"gnustep",
           PCDeploymentSettingRelease: @"1",
           PCDeploymentSettingLicense: @"Proprietary",
           PCDeploymentSettingInstallFolder: @"/usr/lib/GNUstep/Applications",
           PCDeploymentSettingCategories: @"Utility;"};
}

- (NSString *)defaultValueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict
{
  NSString *fixed = [FixedDefaults() objectForKey:setting];

  if (fixed) return fixed;
  if ([setting isEqual:PCDeploymentSettingBuild])
  {
    NSString *toolchain;

    if (![kind buildsWithGNUstep]) return @"";
    if ([[PCPackageKind hostOperatingSystem] isEqual:[kind operatingSystem]]) return PCBuildMethodNative;
    if ([kind containerImage] == nil) return PCBuildMethodToolchain;
    /* A toolchain made with Make Toolchain... is used once it is there. */
    toolchain = [self standardToolchainForProject:projectDict];
    if (toolchain && [[NSFileManager defaultManager]
                      fileExistsAtPath:[toolchain stringByAppendingPathComponent:@"GNUstep.sh"]])
    {
      return PCBuildMethodToolchain;
    }
    return PCBuildMethodContainer;
  }
  if ([setting isEqual:PCDeploymentSettingToolchain])
  {
    return [self standardToolchainForProject:projectDict] ?: @"";
  }
  if ([setting isEqual:PCDeploymentSettingConfiguration])
  {
    NSString *configuration = nil;

    if (![kind buildsWithGNUstep] && projectDict)
    {
      NSString *scheme = [self valueForSetting:PCDeploymentSettingScheme project:projectDict];

      for (NSDictionary *entry in [PCXcodeProject schemesOfProjectAtPath:[projectDict objectForKey:@"XCODE_PROJECT_PATH"]])
      {
        if ([[entry objectForKey:@"Name"] isEqual:scheme])
        {
          configuration = [[entry objectForKey:@"Configurations"] objectForKey:@"Archive"];
        }
      }
    }
    return [configuration length] ? configuration : @"Release";
  }
  if ([setting isEqual:PCDeploymentSettingScheme])
  {
    NSString *scheme = projectDict ? [[[PCXcodeProject buildSelectionForProject:projectDict]
                                       objectForKey:@"Scheme"] objectForKey:@"Name"] : nil;

    return scheme ? scheme : [[PCDeploymentProduct productOfProject:projectDict] targetName];
  }
  if ([setting isEqual:PCDeploymentSettingImage]) return [kind containerImage] ?: @"";
  if ([setting isEqual:PCDeploymentSettingSetup])
  {
    /* ProjectCenter's image has everything. */
    if (IsOwnImage([self valueForSetting:PCDeploymentSettingImage project:projectDict])) return @"";
    return [kind containerSetup] ?: @"";
  }
  if ([setting isEqual:PCDeploymentSettingVersion]) return [[PCDeploymentProduct productOfProject:projectDict] version];
  if ([setting isEqual:PCDeploymentSettingPackageName])
  {
    return PackageName([[PCDeploymentProduct productOfProject:projectDict] productName]);
  }
  if ([setting isEqual:PCDeploymentSettingSummary])
  {
    return [[PCDeploymentProduct productOfProject:projectDict] displayName];
  }
  if ([setting isEqual:PCDeploymentSettingMaintainer])
  {
    NSString *fullName = NSFullUserName();

    return [fullName length] ? fullName : NSUserName();
  }
  if ([setting isEqual:PCDeploymentSettingFileName]) return [self _defaultFileNameForProject:projectDict];
  return @"";
}

- (NSString *)valueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict
{
  NSString *value = [values objectForKey:setting];

  return [value length] ? value : [self defaultValueForSetting:setting project:projectDict];
}

- (BOOL)boolValueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict
{
  return [[self valueForSetting:setting project:projectDict] boolValue];
}

- (PCBuildMethod)buildMethodForProject:(NSDictionary *)projectDict
{
  return [self valueForSetting:PCDeploymentSettingBuild project:projectDict];
}

- (PCDeployment *)deploymentChangedToFormat:(PCPackageFormat)format
{
  PCPackageKind *other = [PCPackageKind kindWithFormat:format];
  PCDeployment  *changed;

  if (other == nil) return nil;
  if (other == kind) return self;
  changed = [[[PCDeployment alloc] initWithKind:other values:nil] autorelease];
  [changed setTargetName:targetName];
  [changed setEnabled:enabled];
  /* The settings the new kind has too. */
  for (PCDeploymentSetting setting in values)
  {
    if ([other hasSetting:setting]) [changed setOwnValue:[values objectForKey:setting] forSetting:setting];
  }
  return changed;
}

- (NSSet *)unusedSettings
{
  PCBuildMethod build = [self buildMethodForProject:nil];
  NSMutableSet  *settings = [NSMutableSet set];

  if (![kind buildsWithGNUstep]) return settings;
  if (![build isEqual:PCBuildMethodToolchain]) [settings addObject:PCDeploymentSettingToolchain];
  if (![build isEqual:PCBuildMethodContainer])
  {
    [settings addObject:PCDeploymentSettingImage];
    [settings addObject:PCDeploymentSettingSetup];
  }
  return settings;
}

/* The kind's file name template, filled in. */
- (NSString *)_defaultFileNameForProject:(NSDictionary *)projectDict
{
  NSString *version = [self valueForSetting:PCDeploymentSettingVersion project:projectDict];

  return Expanded([kind fileNameTemplate], @{
    @"Product": [[[PCDeploymentProduct productOfProject:projectDict] productName]
                 stringByReplacingOccurrencesOfString:@" " withString:@""],
    @"PackageName": [self valueForSetting:PCDeploymentSettingPackageName project:projectDict],
    @"Version": version,
    @"UnderscoredVersion": [version stringByReplacingOccurrencesOfString:@"-" withString:@"_"],
    @"Release": [self valueForSetting:PCDeploymentSettingRelease project:projectDict],
    @"Architecture": [self architecture],
    @"Format": [self valueForSetting:PCDeploymentSettingMacArchiveFormat project:projectDict]});
}

- (NSString *)fileNameForProject:(NSDictionary *)projectDict
{
  return [[self valueForSetting:PCDeploymentSettingFileName project:projectDict] lastPathComponent];
}

- (NSArray *)themesForProject:(NSDictionary *)projectDict
{
  PCBuildMethod build = [self buildMethodForProject:projectDict];
  NSMutableSet  *names;

  if (![kind buildsWithGNUstep]) return [NSArray array];
  if ([build isEqual:PCBuildMethodToolchain])
  {
    NSString *folder = [[self valueForSetting:PCDeploymentSettingToolchain project:projectDict]
                        stringByExpandingTildeInPath];

    if (![folder length]) return [NSArray array];
    return [PCXcodeProject themesInPkgConfigFolders:
            @[[folder stringByAppendingPathComponent:@"sysroot/opt/gnustep/lib/pkgconfig"],
              [folder stringByAppendingPathComponent:@"lib/pkgconfig"]]];
  }
  if ([build isEqual:PCBuildMethodContainer])
  {
    /* ProjectCenter's image is built with these; another image is unknown. */
    if (!IsOwnImage([self valueForSetting:PCDeploymentSettingImage project:projectDict])) return nil;
    names = [NSMutableSet setWithObjects:@"Default", @"Classic", @"GTK4Native", nil];
    for (NSString *source in [PCDeployment themeSources])
    {
      [names addObject:[PCDeployment nameOfThemeSource:source]];
    }
    return [[names allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
  }
  return [PCXcodeProject installedThemes];
}

- (NSString *)standardToolchainForProject:(NSDictionary *)projectDict
{
  NSString *arch = [kind toolchainArchitectureFor:[self architecture]];

  if (arch == nil) return nil;
  return [[PCDeployment toolchainsFolder] stringByAppendingPathComponent:
          [NSString stringWithFormat:@"%@-%@-%@", [kind toolchainDistribution], [kind toolchainRelease], arch]];
}

- (NSArray *)makeToolchainArgumentsForProject:(NSDictionary *)projectDict
{
  return [PCToolchain setupArgumentsForDistribution:[kind toolchainDistribution]
                                            release:[kind toolchainRelease]
                                       architecture:[kind toolchainArchitectureFor:[self architecture]]
                                             folder:[self valueForSetting:PCDeploymentSettingToolchain project:projectDict]];
}

+ (NSString *)_containerTool
{
  NSString *tool = [self pathOfTool:@"docker"];

  return tool ? tool : [self pathOfTool:@"podman"];
}

- (NSArray *)problemsForProject:(NSDictionary *)projectDict
{
  NSMutableArray    *problems = [NSMutableArray array];
  PCOperatingSystem system = [kind operatingSystem];
  PCOperatingSystem host = [PCPackageKind hostOperatingSystem];
  PCBuildMethod     build = [self buildMethodForProject:projectDict];
  NSString          *arch = [self architecture];
  NSString          *root = ProjectFolder(projectDict);
  BOOL              packagesHere = YES;
  BOOL              brew = [host isEqual:PCOperatingSystemMacOS];

  if (![kind buildsWithGNUstep])
  {
    if (!brew || [PCXcodeProject xcodebuildPath] == nil)
    {
      [problems addObject:@"macOS applications are archived on a Mac with Xcode."];
    }
    return problems;
  }
  if (root == nil || (![projectDict objectForKey:@"XCODE_BuildScript"]
                      && [PCDeployment pathOfResource:@"pc-xcode-build.py"] == nil
                      && ![[NSFileManager defaultManager] fileExistsAtPath:
                           [root stringByAppendingPathComponent:@"GNUmakefile"]]))
  {
    [problems addObject:@"The project has no GNUmakefile or GNUstep build script."];
  }
  if ([build isEqual:PCBuildMethodContainer]
      && IsOwnImage([self valueForSetting:PCDeploymentSettingImage project:projectDict])
      && [PCDeployment pathOfResource:@"GNUstep-image.Dockerfile"] == nil)
  {
    [problems addObject:@"ProjectCenter's GNUstep-image.Dockerfile is missing."];
  }
  if ([build isEqual:PCBuildMethodNative])
  {
    NSString *native = [kind architectureForMachine:[PCPackageKind hostMachine]];

    if (![host isEqual:system])
    {
      [problems addObject:[NSString stringWithFormat:@"Native builds for %@ need a %@ computer; "
                           @"choose Container or Cross Toolchain.", system, system]];
    }
    else if (![native isEqual:arch])
    {
      [problems addObject:[NSString stringWithFormat:@"This computer builds %@ natively, not %@; "
                           @"choose Container or Cross Toolchain.", native, arch]];
    }
    if ([PCXcodeProject chosenGNUstep] && [PCXcodeProject GNUstepMakefiles] == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"There is no GNUstep.sh in %@, the GNUstep chosen "
                           @"in Preferences → Misc.", [PCXcodeProject chosenGNUstep]]];
    }
    else if ([PCXcodeProject GNUstepMakefiles] == nil && [PCDeployment pathOfTool:@"gnustep-config"] == nil)
    {
      [problems addObject:@"GNUstep is not installed on this computer, or choose it in Preferences → Misc."];
    }
  }
  else if ([build isEqual:PCBuildMethodToolchain])
  {
    NSString *toolchain = [[self valueForSetting:PCDeploymentSettingToolchain project:projectDict]
                           stringByExpandingTildeInPath];

    if (![toolchain length])
    {
      [problems addObject:@"Choose a toolchain folder in Archive Target."];
    }
    else if (![[NSFileManager defaultManager] fileExistsAtPath:[toolchain stringByAppendingPathComponent:@"GNUstep.sh"]])
    {
      BOOL standard = [toolchain isEqual:[self standardToolchainForProject:projectDict]];

      [problems addObject:[NSString stringWithFormat:standard
                           ? @"There is no toolchain in %@ yet. Open Toolchains and choose Make Toolchain."
                           : @"There is no GNUstep.sh in %@.", toolchain]];
    }
    else
    {
      NSDictionary *installation = [PCToolchain installationAtPath:toolchain];
      NSString *machine = [kind toolchainArchitectureFor:arch];
      NSString *cpu = [@[@"aarch64", @"arm64"] containsObject:machine ?: @""] ? @"arm64" : @"x86_64";
      if (installation && ![kind acceptsToolchainDistribution:[installation objectForKey:@"Distribution"]])
        [problems addObject:[NSString stringWithFormat:@"The %@ toolchain cannot produce a %@ package.",
                             [installation objectForKey:@"Name"], [kind title]]];
      if (installation && machine && ![[installation objectForKey:@"CPU"] isEqual:cpu])
        [problems addObject:[NSString stringWithFormat:@"The toolchain in %@ targets %@, but this deployment uses %@.",
                             toolchain, [installation objectForKey:@"CPU"], arch]];
      if (HasSwiftSources(projectDict) && ![[NSFileManager defaultManager] isExecutableFileAtPath:
                                          [toolchain stringByAppendingPathComponent:@"bin/swiftc"]])
        [problems addObject:[NSString stringWithFormat:@"The project has Swift sources, and the toolchain in %@ has no Swift: "
                             @"update it in Toolchains with GNUstepSwift enabled.", toolchain]];
    }
  }
  else if ([build isEqual:PCBuildMethodContainer])
  {
    packagesHere = NO;
    if ([kind containerImage] == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"%@ is built natively or with a cross toolchain, "
                           @"not in a container.", [kind title]]];
    }
    else if ([PCDeployment _containerTool] == nil)
    {
      [problems addObject:@"Container builds need Docker or Podman, which is not installed."];
    }
    if (![[self valueForSetting:PCDeploymentSettingImage project:projectDict] length])
    {
      [problems addObject:@"Set the Container Image."];
    }
    if (ContainerPlatform(arch) == nil)
    {
      [problems addObject:[NSString stringWithFormat:@"Containers don't run %@.", arch]];
    }
  }
  else
  {
    [problems addObject:[NSString stringWithFormat:@"%@ is not a way to build.", build]];
  }

  /* The package is made where the build runs. */
  if (packagesHere)
  {
    NSArray *tools = [kind packageTools];
    BOOL    found = [tools count] == 0;

    for (NSString *tool in tools)
    {
      if ([PCDeployment pathOfTool:tool]) found = YES;
    }
    if (!found)
    {
      [problems addObject:[NSString stringWithFormat:@"%@ is not installed%@.", [tools objectAtIndex:0],
                           brew && [kind packageToolFormula]
                           ? [NSString stringWithFormat:@" (brew install %@)", [kind packageToolFormula]] : @""]];
    }
  }
  return problems;
}

// --- Kept in the targets

+ (NSArray *)packageKindsOfTarget:(PCXcodeTarget *)target
{
  NSMutableArray *kinds = [NSMutableArray array];
  NSArray        *known = [PCPackageKind kinds];

  for (NSString *word in [[target buildSetting:@"GNUSTEP_DISTRIBUTIONS"]
                          componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]])
  {
    for (PCPackageKind *aKind in known)
    {
      /* Its format or the word of its build settings: Linux or TARBALL. */
      BOOL named = [word caseInsensitiveCompare:[aKind format]] == NSOrderedSame
        || [word caseInsensitiveCompare:[aKind settingWord]] == NSOrderedSame;

      if (named && [aKind buildsWithGNUstep] && ![kinds containsObject:aKind]) [kinds addObject:aKind];
    }
  }
  return kinds;
}

/* Whether a target can be packaged for Linux: a GNUstep target, or a Mac
 * application, which is cross built for Linux as it is (a desktop target). */
static BOOL TargetTakesDistributions(PCXcodeTarget *target)
{
  return [target buildsWithGNUstep] || [target isApplication];
}

/* The build setting that keeps a kind's architectures in a target: ARCHS,
 * except for the Linux distributions of a Mac target, where ARCHS is Xcode's
 * (arm64, x86_64) and GNUSTEP_ARCHS has the Linux ones. */
static NSString *ArchitecturesBuildSetting(PCPackageKind *aKind, PCXcodeTarget *target)
{
  return [aKind buildsWithGNUstep] && ![target buildsWithGNUstep] ? @"GNUSTEP_ARCHS" : @"ARCHS";
}

/* A target's architectures for a kind as the Architectures setting: empty
 * when unset or Xcode's standard set. */
static NSString *TargetArchitectures(PCXcodeTarget *target, PCPackageKind *aKind)
{
  NSString *archs = Trimmed([target buildSetting:ArchitecturesBuildSetting(aKind, target)]);

  if ([archs isEqual:@"$(ARCHS_STANDARD)"] || [archs isEqual:@"${ARCHS_STANDARD}"]) return @"";
  return archs;
}

/* A deployment of a target with the settings it keeps for it. */
static PCDeployment *DeploymentOfTarget(PCPackageKind *aKind, PCXcodeTarget *target)
{
  PCDeployment *deployment = [[[PCDeployment alloc] initWithKind:aKind values:nil] autorelease];

  [deployment setTargetName:[target name]];
  [deployment setOwnValue:TargetArchitectures(target, aKind) forSetting:PCDeploymentSettingArchitectures];
  for (PCDeploymentSetting setting in [aKind settings])
  {
    NSString *buildSetting = [aKind buildSettingForSetting:setting];

    if (buildSetting == nil || [setting isEqual:PCDeploymentSettingArchitectures]) continue;
    [deployment setOwnValue:[target buildSetting:buildSetting] forSetting:setting];
  }
  return deployment;
}

+ (NSArray *)deploymentsOfTarget:(PCXcodeTarget *)target
{
  NSMutableArray *deployments = [NSMutableArray array];

  if (target == nil) return deployments;
  /* A Mac target: macOS first, then the Linux distributions of an
   * application. */
  if (![target buildsWithGNUstep])
  {
    [deployments addObject:DeploymentOfTarget([PCPackageKind kindWithFormat:PCPackageFormatMacApp], target)];
  }
  if (!TargetTakesDistributions(target)) return deployments;
  for (PCPackageKind *aKind in [self packageKindsOfTarget:target])
  {
    [deployments addObject:DeploymentOfTarget(aKind, target)];
  }
  return deployments;
}

/* The deployments Archive makes from one of a target: a GNUstep one once
 * for each of its architectures, named "Title (architecture)". */
static NSArray *ArchiveDeployments(PCDeployment *deployment, NSUInteger macTargets)
{
  PCPackageKind  *aKind = [deployment kind];
  NSString       *title = [aKind title];
  NSString       *archs = [deployment ownValueForSetting:PCDeploymentSettingArchitectures];
  NSMutableArray *result = [NSMutableArray array];
  PCDeployment   *entry;

  if (![aKind buildsWithGNUstep])
  {
    entry = [[deployment copy] autorelease];
    [entry setName:(macTargets > 1 ? [NSString stringWithFormat:@"%@ (%@)", title, [deployment targetName]] : title)];
    [entry setArchitecture:archs];
    [result addObject:entry];
    return result;
  }
  for (NSString *arch in [Trimmed(archs) componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]])
  {
    if (![arch length]) continue;
    entry = [[deployment copy] autorelease];
    [entry setArchitecture:[aKind architectureForMachine:arch]];
    [entry setName:[NSString stringWithFormat:@"%@ (%@)", title, [entry architecture]]];
    [result addObject:entry];
  }
  if ([result count] == 0)
  {
    entry = [[deployment copy] autorelease];
    [entry setName:[NSString stringWithFormat:@"%@ (%@)", title, [entry architecture]]];
    [result addObject:entry];
  }
  return result;
}

+ (NSArray *)deploymentsOfProjectAtPath:(NSString *)path
{
  NSArray        *targets;
  NSMutableArray *macTargets = [NSMutableArray array];
  NSMutableArray *deployments = [NSMutableArray array];
  NSArray        *schemes;

  if (![path length]) return deployments;
  targets = [PCXcodeTarget targetsOfOverview:[PCXcodeProject overviewOfProjectAtPath:path error:NULL]];
  schemes = [[PCXcodeProject schemesOfProjectAtPath:path] valueForKey:@"Name"];
  for (PCXcodeTarget *target in targets)
  {
    if (![target buildsWithGNUstep] && [target isApplication]) [macTargets addObject:target];
  }
  for (PCXcodeTarget *target in targets)
  {
    BOOL mac = ![target buildsWithGNUstep];

    if (mac && ![macTargets containsObject:target]) continue;
    for (PCDeployment *deployment in [self deploymentsOfTarget:target])
    {
      for (PCDeployment *entry in ArchiveDeployments(deployment, [macTargets count]))
      {
        /* A Mac target is archived with its own scheme, where it has one. */
        if (mac && ![[entry kind] buildsWithGNUstep] && [schemes containsObject:[target name]])
        {
          [entry setOwnValue:[target name] forSetting:PCDeploymentSettingScheme];
        }
        [deployments addObject:entry];
      }
    }
  }
  return deployments;
}

+ (NSArray *)deploymentsForProject:(NSDictionary *)projectDict scheme:(NSDictionary *)scheme
{
  NSArray        *targets = [scheme objectForKey:@"ArchiveTargets"];
  NSMutableArray *deployments = [NSMutableArray array];
  BOOL           addedMacArchive = NO;

  if (targets == nil)
  {
    NSString *runTarget = [scheme objectForKey:@"RunTarget"];

    targets = runTarget ? @[runTarget] : [scheme objectForKey:@"Targets"];
  }
  for (PCDeployment *deployment in [self deploymentsOfProjectAtPath:[projectDict objectForKey:@"XCODE_PROJECT_PATH"]])
  {
    if (![targets containsObject:[deployment targetName]]) continue;
    if (![[deployment kind] buildsWithGNUstep])
    {
      /* One macOS archive, of the selected scheme. */
      if (addedMacArchive) continue;
      NSString *archiveScheme = [scheme objectForKey:@"Name"];
      if ([[scheme objectForKey:@"ProjectCenter"] boolValue])
      {
        archiveScheme = [deployment targetName];
        for (NSDictionary *original in [PCXcodeProject schemesOfProjectAtPath:[projectDict objectForKey:@"XCODE_PROJECT_PATH"]])
          if ([[original objectForKey:@"RunTarget"] isEqual:[deployment targetName]])
          { archiveScheme = [original objectForKey:@"Name"]; break; }
      }
      [deployment setOwnValue:archiveScheme forSetting:PCDeploymentSettingScheme];
      addedMacArchive = YES;
    }
    [deployments addObject:deployment];
  }
  return deployments;
}

+ (PCDeployment *)deploymentOfTarget:(PCXcodeTarget *)target forHostKind:(PCPackageKind *)hostKind
{
  NSArray *deployments = [self deploymentsOfTarget:target];

  for (PCDeployment *deployment in deployments)
  {
    if ([deployment kind] == hostKind) return deployment;
  }
  /* The Linux tarball fits any Linux system. */
  if ([[hostKind operatingSystem] isEqual:PCOperatingSystemLinux])
  {
    for (PCDeployment *deployment in deployments)
    {
      if ([[deployment format] isEqual:PCPackageFormatTarball]) return deployment;
    }
  }
  return nil;
}

+ (PCDeployment *)nativeDeploymentOfTarget:(PCXcodeTarget *)target
{
  return [self deploymentOfTarget:target forHostKind:[PCPackageKind hostKind]];
}

+ (BOOL)setValue:(NSString *)value
      forSetting:(PCDeploymentSetting)setting
    ofDeployment:(PCDeployment *)deployment
          target:(PCXcodeTarget *)target
   projectAtPath:(NSString *)path
           error:(NSString **)error
{
  NSString *buildSetting = [setting isEqual:PCDeploymentSettingArchitectures]
    ? ArchitecturesBuildSetting([deployment kind], target) : [[deployment kind] buildSettingForSetting:setting];

  if (buildSetting == nil)
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not kept for %@.", setting, [deployment format]];
    return NO;
  }
  return [target setBuildSetting:buildSetting to:Trimmed(value) ofProjectAtPath:path error:error];
}

+ (BOOL)_setPackageKinds:(NSArray *)kinds
                ofTarget:(PCXcodeTarget *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error
{
  if (![target setBuildSetting:@"GNUSTEP_DISTRIBUTIONS" to:[[kinds valueForKey:@"format"] componentsJoinedByString:@" "]
                ofProjectAtPath:path error:error]) return NO;
  /* A Mac target without distributions has no Linux architectures either. */
  if ([kinds count] == 0 && ![target buildsWithGNUstep] && [target buildSetting:@"GNUSTEP_ARCHS"])
    return [target setBuildSetting:@"GNUSTEP_ARCHS" to:nil ofProjectAtPath:path error:error];
  return YES;
}

/* Removes the settings of a package kind from the target. */
static BOOL RemoveSettings(PCPackageKind *aKind, PCXcodeTarget *target, NSString *path, NSString **error)
{
  for (PCDeploymentSetting setting in [aKind settings])
  {
    NSString *buildSetting = [aKind buildSettingForSetting:setting];

    if (buildSetting == nil || [setting isEqual:PCDeploymentSettingArchitectures]) continue;
    if ([target buildSetting:buildSetting] == nil) continue;
    if (![target setBuildSetting:buildSetting to:nil ofProjectAtPath:path error:error]) return NO;
  }
  return YES;
}

/* A kind a GNUstep target can have, or nil with an error. */
static PCPackageKind *GNUstepKind(PCPackageFormat format, NSString **error)
{
  PCPackageKind *aKind = [PCPackageKind kindWithFormat:format];

  if (aKind == nil || ![aKind buildsWithGNUstep])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not a package GNUstep makes.", format];
    return nil;
  }
  return aKind;
}

+ (BOOL)addPackageFormat:(PCPackageFormat)format
                toTarget:(PCXcodeTarget *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error
{
  PCPackageKind *aKind = GNUstepKind(format, error);
  NSArray       *kinds;

  if (aKind == nil) return NO;
  if (!TargetTakesDistributions(target))
  {
    if (error) *error = @"Only an application or a GNUstep target is packaged for Linux.";
    return NO;
  }
  target = [target reloadedFromProjectAtPath:path];
  kinds = [self packageKindsOfTarget:target];
  if ([kinds containsObject:aKind]) return YES;
  return [self _setPackageKinds:[kinds arrayByAddingObject:aKind] ofTarget:target projectAtPath:path error:error];
}

+ (BOOL)removePackageFormat:(PCPackageFormat)format
                 fromTarget:(PCXcodeTarget *)target
              projectAtPath:(NSString *)path
                      error:(NSString **)error
{
  PCPackageKind  *aKind = GNUstepKind(format, error);
  NSMutableArray *kinds;

  if (aKind == nil) return NO;
  target = [target reloadedFromProjectAtPath:path];
  kinds = [NSMutableArray arrayWithArray:[self packageKindsOfTarget:target]];
  [kinds removeObject:aKind];
  if (!RemoveSettings(aKind, target, path, error)) return NO;
  return [self _setPackageKinds:kinds ofTarget:target projectAtPath:path error:error];
}

+ (BOOL)changeDeployment:(PCDeployment *)deployment
                toFormat:(PCPackageFormat)format
                ofTarget:(PCXcodeTarget *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error
{
  return [self _changeDeployment:deployment toFormat:format archiveToolchain:nil
                        ofTarget:target projectAtPath:path error:error];
}

+ (BOOL)selectArchiveTargetForDeployment:(PCDeployment *)deployment
                                  format:(PCPackageFormat)format
                               toolchain:(NSString *)folder
                                  target:(PCXcodeTarget *)target
                           projectAtPath:(NSString *)path
                                   error:(NSString **)error
{
  return [self _changeDeployment:deployment toFormat:format archiveToolchain:Trimmed(folder) ?: @""
                        ofTarget:target projectAtPath:path error:error];
}

+ (BOOL)_changeDeployment:(PCDeployment *)deployment
                 toFormat:(PCPackageFormat)format
         archiveToolchain:(NSString *)folder
                 ofTarget:(PCXcodeTarget *)target
            projectAtPath:(NSString *)path
                    error:(NSString **)error
{
  PCPackageKind  *aKind = GNUstepKind(format, error);
  PCPackageKind  *oldKind = [deployment kind];
  NSMutableArray *kinds;
  NSMutableDictionary *edits = [NSMutableDictionary dictionary];
  NSUInteger     index;

  if (aKind == nil || oldKind == nil) return NO;
  target = [target reloadedFromProjectAtPath:path];
  kinds = [NSMutableArray arrayWithArray:[self packageKindsOfTarget:target]];
  if (oldKind != aKind && [kinds containsObject:aKind])
  {
    if (error) *error = [NSString stringWithFormat:@"The target already has %@.", [aKind title]];
    return NO;
  }
  index = [kinds indexOfObject:oldKind];
  if (index == NSNotFound) return NO;
  if (oldKind != aKind)
  {
    PCDeployment *current = DeploymentOfTarget(oldKind, target);
    PCDeployment *changed = [current deploymentChangedToFormat:format];

    [kinds replaceObjectAtIndex:index withObject:aKind];
    [edits setObject:[[kinds valueForKey:@"format"] componentsJoinedByString:@" "]
              forKey:@"GNUSTEP_DISTRIBUTIONS"];
    for (PCDeploymentSetting setting in [oldKind settings])
    {
      NSString *key = [oldKind buildSettingForSetting:setting];
      if (key && ![setting isEqual:PCDeploymentSettingArchitectures])
        [edits setObject:[NSNull null] forKey:key];
    }
    for (PCDeploymentSetting setting in [changed values])
    {
      NSString *key = [aKind buildSettingForSetting:setting];
      if (key && ![setting isEqual:PCDeploymentSettingArchitectures])
        [edits setObject:[changed ownValueForSetting:setting] forKey:key];
    }
  }
  if (folder != nil)
  {
    NSString *toolchainSetting = [aKind buildSettingForSetting:PCDeploymentSettingToolchain];
    if (toolchainSetting == nil) return NO;
    if (folder.length)
    {
      NSDictionary *installation = [PCToolchain installationAtPath:folder];
      if (installation && ![aKind acceptsToolchainDistribution:[installation objectForKey:@"Distribution"]])
      {
        if (error) *error = [NSString stringWithFormat:@"Choose a toolchain for %@.", [aKind title]];
        return NO;
      }
    }
    [edits setObject:folder.length ? (id)folder : [NSNull null] forKey:toolchainSetting];
    if (folder.length)
      [edits setObject:PCBuildMethodToolchain forKey:[aKind buildSettingForSetting:PCDeploymentSettingBuild]];
  }
  if ([edits count] == 0) return YES;
  NSArray *configurations = [[target configurations] valueForKey:@"Identifier"];
  if ([configurations count] == 0)
  {
    if (error) *error = @"The target has no build configurations.";
    return NO;
  }
  return [PCXcodeProject setBuildSettings:edits inConfigurations:configurations ofProjectAtPath:path error:error];
}

// --- Themes and tools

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
  NSString *themeName;

  for (NSString *line in [makefile componentsSeparatedByString:@"\n"])
  {
    NSString *trimmed = Trimmed(line);
    NSRange  equals = [trimmed rangeOfString:@"="];

    if ([trimmed hasPrefix:@"GNUSTEP_THEME_NAME"] && equals.location != NSNotFound
        && [Trimmed([[trimmed substringToIndex:equals.location]
                     stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@":?+"]])
            isEqual:@"GNUSTEP_THEME_NAME"])
    {
      themeName = Trimmed([trimmed substringFromIndex:NSMaxRange(equals)]);
      if ([themeName length]) return themeName;
    }
  }
  themeName = [source lastPathComponent];
  return [[themeName pathExtension] isEqual:@"git"] ? [themeName stringByDeletingPathExtension] : themeName;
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

+ (NSString *)pathOfTool:(NSString *)toolName
{
  for (NSString *folder in [self _toolFolders])
  {
    NSString *path = [folder stringByAppendingPathComponent:toolName];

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

// --- Scripts

+ (NSString *)archiveFolderForProject:(NSDictionary *)projectDict
{
  NSString        *root = ProjectFolder(projectDict);
  NSDateFormatter *formatter = [[[NSDateFormatter alloc] init] autorelease];
  NSString        *name;

  [formatter setLocale:[[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"] autorelease]];
  [formatter setDateFormat:@"yyyy-MM-dd HH.mm.ss"];
  name = [NSString stringWithFormat:@"%@ %@", [[PCDeploymentProduct productOfProject:projectDict] productName],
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

/* Whether a scheme builds a target: runs, archives or builds it. */
static BOOL SchemeBuildsTarget(NSDictionary *scheme, NSString *target)
{
  NSArray *archived = [scheme objectForKey:@"ArchiveTargets"];

  if (archived) return [archived containsObject:target];
  return [[scheme objectForKey:@"RunTarget"] isEqual:target]
    || [[scheme objectForKey:@"Targets"] containsObject:target];
}

/* The targets that Archive builds for a deployment's target, as Build does
 * for the scheme chosen in the toolbar: that scheme's, when it builds the
 * target (the deployment's Scheme setting, which is the toolbar's unless
 * it is set), else those of the scheme that runs the target. The target
 * comes first. Empty without a scheme for the target. */
static NSArray *ArchiveReferences(PCDeployment *deployment, NSDictionary *projectDict, NSString *target)
{
  NSString     *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString     *name = Trimmed([deployment valueForSetting:PCDeploymentSettingScheme project:projectDict]);
  NSArray      *schemes = path ? [PCXcodeProject schemesOfProjectAtPath:path] : nil;
  NSDictionary *chosen = nil;

  if ([target length] == 0) return @[];
  for (NSDictionary *scheme in schemes)
    if ([[scheme objectForKey:@"Name"] isEqual:name] && SchemeBuildsTarget(scheme, target)) chosen = scheme;
  for (NSDictionary *scheme in schemes)
    if (chosen == nil && [[scheme objectForKey:@"RunTarget"] isEqual:target] && SchemeBuildsTarget(scheme, target))
      chosen = scheme;
  for (NSDictionary *scheme in schemes)
    if (chosen == nil && SchemeBuildsTarget(scheme, target)) chosen = scheme;
  if (chosen == nil) return @[];

  NSMutableArray *references = [NSMutableArray array];
  NSDictionary   *own = nil;
  NSMutableArray *all = [NSMutableArray array];
  /* The scheme's Archive entries, when it says which they are; else what
   * it builds for running. */
  if ([[chosen objectForKey:@"ArchiveReferences"] count])
    [all addObjectsFromArray:[chosen objectForKey:@"ArchiveReferences"]];
  else
  {
    if ([chosen objectForKey:@"RunReference"]) [all addObject:[chosen objectForKey:@"RunReference"]];
    for (NSDictionary *reference in [chosen objectForKey:@"BuildReferences"])
      if (![all containsObject:reference]) [all addObject:reference];
  }
  for (NSDictionary *reference in all)
  {
    if ([[reference objectForKey:@"Identifier"] length] == 0) continue;
    NSString *project = [reference objectForKey:@"Project"];
    if (![project length]) project = path;
    else if (![project isAbsolutePath])
      project = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:project];
    NSDictionary *entry = @{@"Project":[project stringByStandardizingPath],
                            @"Identifier":[reference objectForKey:@"Identifier"]};
    if (own == nil && [[reference objectForKey:@"Name"] isEqual:target]
        && [[entry objectForKey:@"Project"] isEqual:[path stringByStandardizingPath]]) own = entry;
    else if (![references containsObject:entry]) [references addObject:entry];
  }
  /* The target by its name, when the scheme names it in another way. */
  [references insertObject:(own ?: @{@"Project":[path stringByStandardizingPath], @"Identifier":target}) atIndex:0];
  return references;
}

/* The commands that build a GNUstep application and set APP, APPNAME and
 * EXE to the bundle, its name and its executable's name. */
static void AppendGNUstepBuild(NSMutableString *s, PCDeployment *deployment, NSDictionary *projectDict,
                               NSString *makeTool, NSString *nativeMakefiles)
{
  NSString *root = ProjectFolder(projectDict);
  PCBuildMethod build = [deployment buildMethodForProject:projectDict];
  NSString *script = [projectDict objectForKey:@"XCODE_BuildScript"];
  NSString *executable = [projectDict objectForKey:@"XCODE_Executable"];
  NSString *target = [[PCDeploymentProduct productOfProject:projectDict] targetName];
	NSString *archiveTarget = Trimmed([deployment targetName]);
  NSString *configuration = [deployment valueForSetting:PCDeploymentSettingConfiguration project:projectDict];
  NSString *arguments = Trimmed([deployment ownValueForSetting:PCDeploymentSettingMakeArguments]);
  NSString *makefiles = nil;
  NSString *candidates = @"";

  if ([build isEqual:PCBuildMethodToolchain])
  {
    makefiles = [[deployment valueForSetting:PCDeploymentSettingToolchain project:projectDict]
                 stringByExpandingTildeInPath];
  }
  else if ([build isEqual:PCBuildMethodNative])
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
    NSString *theme = Trimmed([deployment valueForSetting:PCDeploymentSettingTheme project:projectDict]);

    [s appendFormat:@"python3 \"$ROOT/build/Deployment/pc-xcode-build.py\" --project %@ --configuration %@",
     RootPath([projectDict objectForKey:@"XCODE_PROJECT_PATH"], root), SQ(configuration)];
    /* The scheme's targets, so that a product two targets make (a Mac and a
     * Linux framework, say) is the one the scheme builds, as with Build. */
    NSArray *references = ArchiveReferences(deployment, projectDict,
                                            [archiveTarget length] ? archiveTarget : target);
    for (NSDictionary *reference in references)
      [s appendFormat:@" --target-reference %@ %@", RootPath([reference objectForKey:@"Project"], root),
       SQ([reference objectForKey:@"Identifier"])];
    if ([references count] == 0 && [archiveTarget length]) [s appendFormat:@" --target %@", SQ(archiveTarget)];
    if ([theme length]) [s appendFormat:@" --theme %@", SQ(theme)];
    [s appendString:@" --build-dir \"$BUILD/obj\" --action build\n"];
  }
  else
  {
    NSString *theme = Trimmed([deployment valueForSetting:PCDeploymentSettingTheme project:projectDict]);

    /* The platform's theme, as Build passes it. */
    [s appendString:[theme length] ? [NSString stringWithFormat:@"GNUSTEP_APPLICATION_THEME=%@ ", SQ(theme)]
                                   : @"env -u GNUSTEP_APPLICATION_THEME "];
    if (script)
    {
      [s appendFormat:@"/bin/bash %@ all", RootPath(script, root)];
    }
    else
    {
      [s appendFormat:@"%@", [build isEqual:PCBuildMethodContainer] || ![makeTool length] ? @"make" : SQ(makeTool)];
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

/* GNUstep inside the bundle $BUNDLE, in $BUNDLE/GNUstep: the shared
 * libraries, the Library folder (the back end, fonts, images, the
 * libraries' resources), the tools the libraries start (gpbs, gdnc) and
 * Swift's crash backtracer (lib/libexec/swift, which the Swift runtime
 * looks for next to it), of the GNUstep the application was built with: a cross toolchain's in its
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
   @"        find \"$folder/\" -maxdepth 1 -name 'lib*.so*' \\( -type f -o -type l \\) -exec cp -P {} \"$RUNTIME/lib/\" \\;\n"
   @"        if [ -d \"$folder/libexec/swift\" ]; then\n"
   @"          mkdir -p \"$RUNTIME/lib/libexec\" && cp -R \"$folder/libexec/swift\" \"$RUNTIME/lib/libexec/\"\n"
   @"        fi ;;\n"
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
  NSString *identifier = [[PCDeploymentProduct productOfProject:projectDict] identifier];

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
    NSString *root = ProjectFolder(projectDict);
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
static void AppendLinuxMetainfo(NSMutableString *s, PCDeployment *deployment, NSDictionary *projectDict,
                                NSString *display, NSString *categories, BOOL launcher)
{
  NSString *(^value)(PCDeploymentSetting) = ^NSString *(PCDeploymentSetting key) {
    return [deployment valueForSetting:key project:projectDict];
  };
  NSString *summary = value(PCDeploymentSettingSummary);
  NSString *license = value(PCDeploymentSettingLicense);
  NSString *homepage = value(PCDeploymentSettingHomepage);
  NSString *developer = value(PCDeploymentSettingMaintainer);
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
static void AppendLinuxStage(NSMutableString *s, PCDeployment *deployment, NSDictionary *projectDict)
{
  NSString *install = [deployment valueForSetting:PCDeploymentSettingInstallFolder project:projectDict];
  NSString *categories = [deployment valueForSetting:PCDeploymentSettingCategories project:projectDict];
  NSString *icon = Trimmed([deployment ownValueForSetting:PCDeploymentSettingIcon]);
  NSString *display = [[PCDeploymentProduct productOfProject:projectDict] displayName];
  BOOL     launcher = [[deployment valueForSetting:PCDeploymentSettingLauncher project:projectDict] boolValue];
  BOOL     included = [deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict];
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
     @"  echo 'Terminal=false'\n"
     /* GNUstep's X11 windows have the executable's name as their WM_CLASS,
      * which desktops match against this; on Wayland the app ID, $APPID,
      * matches the entry's name. */
     @"  echo \"StartupWMClass=$EXE\"\n",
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

static NSString *DebianScript(PCDeployment *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(PCDeploymentSetting) = ^NSString *(PCDeploymentSetting key) {
    return [deployment valueForSetting:key project:projectDict];
  };
  NSString        *homepage = value(PCDeploymentSettingHomepage);

  [s appendFormat:@"PKG=%@\nVERSION=%@\nARCH=%@\n", SQ(value(PCDeploymentSettingPackageName)), SQ(value(PCDeploymentSettingVersion)),
   SQ([deployment architecture])];
  AppendLinuxStage(s, deployment, projectDict);
  [s appendFormat:@"DEPENDS=%@\n", SQ(value(PCDeploymentSettingDepends))];
  if ([value(PCDeploymentSettingAutomaticDependencies) boolValue])
  {
    BOOL included = [deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict];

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
     @"      printf '%s\\n%s\\n' \"$library\" \"$(readlink -f \"$library\")\"\n"
     /* One dpkg -S for all of them, by the path ldd gives and the path it
      * resolves to (usrmerge's /lib is /usr/lib): dpkg reads its file
      * lists once, not once a library. */
     @"    done | sort -u | tr '\\n' '\\0' | xargs -0 -r dpkg -S 2>/dev/null\n"];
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
  [s appendFormat:@"  echo %@\n", SQ([@"Maintainer: " stringByAppendingString:value(PCDeploymentSettingMaintainer)])];
  [s appendFormat:@"  echo %@\n", SQ([@"Section: " stringByAppendingString:value(PCDeploymentSettingSection)])];
  [s appendString:@"  echo 'Priority: optional'\n"
   @"  echo \"Installed-Size: $SIZE\"\n"
   @"  if [ -n \"$DEPENDS\" ]; then echo \"Depends: $DEPENDS\"; fi\n"];
  if ([homepage length]) [s appendFormat:@"  echo %@\n", SQ([@"Homepage: " stringByAppendingString:homepage])];
  [s appendFormat:@"  echo %@\n", SQ([@"Description: " stringByAppendingString:value(PCDeploymentSettingSummary)])];
  [s appendString:@"} > \"$STAGE/DEBIAN/control\"\n"];
  [s appendFormat:@"FILE=%@\n", SQ([deployment fileNameForProject:projectDict])];
  [s appendString:@"echo \"Packaging $FILE...\"\n"
   /* zstd, which dpkg reads since 1.21.18 (Debian 12, Ubuntu 21.10):
    * nearly as small as xz and many times faster to make. */
   @"COMPRESS=''\n"
   @"if dpkg-deb --help 2>/dev/null | grep -q zstd; then COMPRESS='-Zzstd'; fi\n"
   @"if dpkg-deb --help 2>/dev/null | grep -q root-owner-group; then\n"
   @"  dpkg-deb $COMPRESS --root-owner-group --build \"$STAGE\" \"$OUT/$FILE\"\n"
   @"else\n"
   @"  dpkg-deb $COMPRESS --build \"$STAGE\" \"$OUT/$FILE\"\n"
   @"fi\n"];
  if (![deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict]) AppendRuntimePackage(s, @"deb");
  return s;
}

static NSString *RPMScript(PCDeployment *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(PCDeploymentSetting) = ^NSString *(PCDeploymentSetting key) {
    return [deployment valueForSetting:key project:projectDict];
  };
  NSString        *homepage = value(PCDeploymentSettingHomepage);
  BOOL            launcher = [value(PCDeploymentSettingLauncher) boolValue];

  [s appendFormat:@"PKG=%@\nVERSION=%@\nARCH=%@\n", SQ(value(PCDeploymentSettingPackageName)),
   SQ([value(PCDeploymentSettingVersion) stringByReplacingOccurrencesOfString:@"-" withString:@"_"]), SQ([deployment architecture])];
  AppendLinuxStage(s, deployment, projectDict);
  if ([deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict])
  {
    [s appendString:@"OWN=$(ls \"$BUNDLE/GNUstep/lib\" | sed 's/\\.so.*//' | sort -u | paste -sd'|' -)\n"];
  }
  [s appendFormat:@"REQUIRES=%@\n", SQ(value(PCDeploymentSettingDepends))];
  if ([value(PCDeploymentSettingAutomaticDependencies) boolValue])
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
  if ([deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict])
  {
    /* GNUstep in the bundle: its libraries are the package's own. */
    [s appendString:@"  echo \"%global __provides_exclude_from ^$DEST/$APPNAME/GNUstep/\"\n"
     @"  echo \"%global __requires_exclude ^($OWN)\\\\.so\"\n"];
  }
  [s appendFormat:@"  echo %@\n", SQ([@"Release: " stringByAppendingString:value(PCDeploymentSettingRelease)])];
  [s appendFormat:@"  echo %@\n", SQ([@"Summary: " stringByAppendingString:value(PCDeploymentSettingSummary)])];
  [s appendFormat:@"  echo %@\n", SQ([@"License: " stringByAppendingString:value(PCDeploymentSettingLicense)])];
  if ([homepage length]) [s appendFormat:@"  echo %@\n", SQ([@"URL: " stringByAppendingString:homepage])];
  [s appendString:@"  if [ -n \"$REQUIRES\" ]; then echo \"Requires: $REQUIRES\"; fi\n"];
  [s appendFormat:@"  echo 'AutoReqProv: %@'\n", [value(PCDeploymentSettingAutomaticDependencies) boolValue] ? @"yes" : @"no"];
  [s appendFormat:@"  echo; echo '%%description'; echo %@; echo\n", SQ(value(PCDeploymentSettingSummary))];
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
  [s appendFormat:@"FILE=%@\n", SQ([deployment fileNameForProject:projectDict])];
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
  if (![deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict]) AppendRuntimePackage(s, @"rpm");
  return s;
}

static NSString *TarScript(PCDeployment *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];

  [s appendString:@"TARDIR=\"$(dirname \"$APP\")\"\n"];
  if ([deployment boolValueForSetting:PCDeploymentSettingIncludeGNUstep project:projectDict])
  {
    [s appendString:@"TARDIR=\"$BUILD/tar\"\n"
     @"rm -rf \"$TARDIR\"\n"
     @"mkdir -p \"$TARDIR\"\n"
     @"cp -R \"$APP\" \"$TARDIR/\"\n"
     @"BUNDLE=\"$TARDIR/$APPNAME\"\n"];
    AppendIncludeGNUstep(s);
  }
  /* Without the Mac's metadata: macOS's tar writes extended attributes
   * (com.apple.provenance...) that GNU tar warns about, and ._ files,
   * which it unpacks into the bundle. GNU tar knows both and ignores
   * COPYFILE_DISABLE. */
  [s appendFormat:@"FILE=%@\n"
   @"echo \"Packaging $FILE...\"\n"
   @"COPYFILE_DISABLE=1 tar --no-xattrs --exclude .DS_Store -czf \"$OUT/$FILE\" -C \"$TARDIR\" \"$APPNAME\"\n",
   SQ([deployment fileNameForProject:projectDict])];
  return s;
}

static NSString *WindowsScript(PCDeployment *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *folders = [deployment valueForSetting:PCDeploymentSettingLibraryFolders project:projectDict];
  NSString        *architecture = [deployment architecture];

  [s appendString:@"PACKAGE=\"$BUILD/package\"\n"
   @"mkdir -p \"$PACKAGE/$EXE\"\n"
   @"cp -R \"$APP\" \"$PACKAGE/$EXE/\"\n"
   @"DLLDIR=\"$PACKAGE/$EXE/$APPNAME\"\n"];
  if ([[deployment valueForSetting:PCDeploymentSettingIncludeLibraries project:projectDict] boolValue])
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
  [s appendFormat:@"FILE=%@\n", SQ([deployment fileNameForProject:projectDict])];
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

static NSString *MacScript(PCDeployment *deployment, NSDictionary *projectDict)
{
  NSMutableString *s = [NSMutableString string];
  NSString        *(^value)(PCDeploymentSetting) = ^NSString *(PCDeploymentSetting key) {
    return [deployment valueForSetting:key project:projectDict];
  };
  NSString        *project = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSString        *root = [project stringByDeletingLastPathComponent];
  NSString        *architecture = [deployment architecture];
  NSString        *identity = value(PCDeploymentSettingSigningIdentity);
  NSString        *notary = value(PCDeploymentSettingNotaryProfile);
  NSString        *product = [[PCDeploymentProduct productOfProject:projectDict] productName];
  BOOL            dmg = [value(PCDeploymentSettingMacArchiveFormat) isEqual:@"dmg"];

  [s appendString:@"set -e\n"
   @"rm -rf \"$BUILD\"\n"
   @"mkdir -p \"$BUILD\" \"$OUT\"\n"];
  [s appendFormat:@"ARCHIVE=\"$BUILD/\"%@\n", SQ([product stringByAppendingPathExtension:@"xcarchive"])];
  [s appendFormat:@"echo \"Archiving the scheme %@ (%@)...\"\n", value(PCDeploymentSettingScheme), value(PCDeploymentSettingConfiguration)];
  [s appendFormat:@"xcodebuild -project %@ -scheme %@ -configuration %@ -destination 'generic/platform=macOS' "
   @"-archivePath \"$ARCHIVE\"", RootPath(project, root), SQ(value(PCDeploymentSettingScheme)), SQ(value(PCDeploymentSettingConfiguration))];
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
  [s appendFormat:@"FILE=%@\n", SQ([deployment fileNameForProject:projectDict])];
  if ([notary length]) [s appendFormat:@"NOTARY=%@\n", SQ(notary)];
  if (dmg)
  {
    [s appendFormat:@"echo \"Making the disk image $FILE...\"\n"
     @"STAGE=\"$BUILD/dmg\"\n"
     @"mkdir -p \"$STAGE\"\n"
     @"cp -R \"$APP\" \"$STAGE/\"\n"
     @"ln -s /Applications \"$STAGE/Applications\"\n"
     @"hdiutil create -volname %@ -srcfolder \"$STAGE\" -ov -format UDZO \"$OUT/$FILE\"\n",
     SQ([[PCDeploymentProduct productOfProject:projectDict] displayName])];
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
static NSString *Identifier(PCDeployment *deployment, NSUInteger index)
{
  NSMutableString *name = [NSMutableString stringWithFormat:@"%lu-", (unsigned long)index + 1];
  NSString        *title = Trimmed([deployment name]);
  NSCharacterSet  *allowed = [NSCharacterSet alphanumericCharacterSet];
  NSUInteger      i;

  if (![title length]) title = [deployment format];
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
  NSString            *root = ProjectFolder(projectDict);
  NSString            *prefix = [root stringByAppendingString:@"/"];
  BOOL                outInside = [folder hasPrefix:prefix];
  BOOL                containers = NO;
  NSString            *nativeMakefiles = [PCXcodeProject GNUstepMakefiles];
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
  for (PCDeployment *deployment in deployments)
  {
    if ([[deployment buildMethodForProject:projectDict] isEqual:PCBuildMethodContainer]
        && [[deployment kind] buildsWithGNUstep])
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
     @"        \"$GNUSTEP_SOURCES\"/libs-gui \"$GNUSTEP_SOURCES\"/libs-back \"$GNUSTEP_SOURCES\"/GSPDFIcons \\\n"
     @"        \"$GNUSTEP_SOURCES\"/[Gg][Tt][Kk]4[Nn]ative*; do\n"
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

  for (PCDeployment *deployment in deployments)
  {
    PCPackageFormat format = [deployment format];
    NSString        *name = [deployment name];
    NSString        *identifier = Identifier(deployment, index++);
    NSString        *file = [identifier stringByAppendingPathExtension:@"sh"];
    PCBuildMethod   build = [deployment buildMethodForProject:projectDict];
    NSMutableString *s = [NSMutableString string];
    NSString        *command;

    AppendPrologue(s, name, identifier);
    if (![[deployment kind] buildsWithGNUstep])
    {
      [s appendString:MacScript(deployment, projectDict)];
    }
    else
    {
      AppendGNUstepBuild(s, deployment, projectDict, makeTool, nativeMakefiles);
      if ([format isEqual:PCPackageFormatDebian]) [s appendString:DebianScript(deployment, projectDict)];
      else if ([format isEqual:PCPackageFormatRPM]) [s appendString:RPMScript(deployment, projectDict)];
      else if ([format isEqual:PCPackageFormatWindows]) [s appendString:WindowsScript(deployment, projectDict)];
      else [s appendString:TarScript(deployment, projectDict)];
    }
    [s appendString:@"echo \"Made $OUT/$FILE\"\n"];
    [scripts setObject:s forKey:file];

    if ([build isEqual:PCBuildMethodContainer] && [[deployment kind] buildsWithGNUstep])
    {
      NSString *setup = Trimmed([deployment valueForSetting:PCDeploymentSettingSetup project:projectDict]);
      NSString *platform = ContainerPlatform([deployment architecture]);
      NSString *image = ContainerImage([deployment valueForSetting:PCDeploymentSettingImage project:projectDict],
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
  NSString      *root = ProjectFolder(projectDict);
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
