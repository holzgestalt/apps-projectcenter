/*
 PCPackageKind.m

 The kinds of package Archive makes, and the settings form of each.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCPackageKind.h"

#ifndef _WIN32
#include <sys/utsname.h>
#endif

PCTargetSDK const PCTargetSDKMacOS = @"macosx";
PCTargetSDK const PCTargetSDKGNUstep = @"gnustep";

PCOperatingSystem const PCOperatingSystemMacOS = @"macOS";
PCOperatingSystem const PCOperatingSystemLinux = @"Linux";
PCOperatingSystem const PCOperatingSystemWindows = @"Windows";

PCPackageFormat const PCPackageFormatMacApp = @"macOS";
PCPackageFormat const PCPackageFormatDebian = @"Debian";
PCPackageFormat const PCPackageFormatRPM = @"RPM";
PCPackageFormat const PCPackageFormatTarball = @"Linux";
PCPackageFormat const PCPackageFormatWindows = @"Windows";

PCBuildMethod const PCBuildMethodNative = @"Native";
PCBuildMethod const PCBuildMethodToolchain = @"Toolchain";
PCBuildMethod const PCBuildMethodContainer = @"Container";

PCDeploymentSetting const PCDeploymentSettingPackageFormat = @"Kind";
PCDeploymentSetting const PCDeploymentSettingArchitectures = @"Architectures";
PCDeploymentSetting const PCDeploymentSettingBuild = @"Build";
PCDeploymentSetting const PCDeploymentSettingTheme = @"Theme";
PCDeploymentSetting const PCDeploymentSettingConfiguration = @"Configuration";
PCDeploymentSetting const PCDeploymentSettingToolchain = @"Toolchain";
PCDeploymentSetting const PCDeploymentSettingImage = @"Image";
PCDeploymentSetting const PCDeploymentSettingSetup = @"Setup";
PCDeploymentSetting const PCDeploymentSettingMakeArguments = @"MakeArguments";
PCDeploymentSetting const PCDeploymentSettingPackageName = @"PackageName";
PCDeploymentSetting const PCDeploymentSettingVersion = @"Version";
PCDeploymentSetting const PCDeploymentSettingRelease = @"Release";
PCDeploymentSetting const PCDeploymentSettingLicense = @"License";
PCDeploymentSetting const PCDeploymentSettingMaintainer = @"Maintainer";
PCDeploymentSetting const PCDeploymentSettingSection = @"Section";
PCDeploymentSetting const PCDeploymentSettingSummary = @"Summary";
PCDeploymentSetting const PCDeploymentSettingHomepage = @"Homepage";
PCDeploymentSetting const PCDeploymentSettingDepends = @"Depends";
PCDeploymentSetting const PCDeploymentSettingAutomaticDependencies = @"AutomaticDependencies";
PCDeploymentSetting const PCDeploymentSettingInstallFolder = @"InstallFolder";
PCDeploymentSetting const PCDeploymentSettingLauncher = @"Launcher";
PCDeploymentSetting const PCDeploymentSettingIncludeGNUstep = @"IncludeGNUstep";
PCDeploymentSetting const PCDeploymentSettingCategories = @"Categories";
PCDeploymentSetting const PCDeploymentSettingIcon = @"Icon";
PCDeploymentSetting const PCDeploymentSettingIncludeLibraries = @"IncludeLibraries";
PCDeploymentSetting const PCDeploymentSettingLibraryFolders = @"LibraryFolders";
PCDeploymentSetting const PCDeploymentSettingFileName = @"FileName";
PCDeploymentSetting const PCDeploymentSettingScheme = @"Scheme";
PCDeploymentSetting const PCDeploymentSettingMacArchiveFormat = @"Format";
PCDeploymentSetting const PCDeploymentSettingSigningIdentity = @"SigningIdentity";
PCDeploymentSetting const PCDeploymentSettingNotaryProfile = @"NotaryProfile";

// --- Fields

@implementation PCDeploymentChoice

+ (instancetype)choiceWithTitle:(NSString *)aTitle value:(NSString *)aValue
{
  PCDeploymentChoice *choice = [[[self alloc] init] autorelease];

  choice->title = [aTitle copy];
  choice->value = [aValue copy];
  return choice;
}

- (void)dealloc
{
  [title release];
  [value release];
  [super dealloc];
}

- (NSString *)title { return title; }
- (NSString *)value { return value; }

@end

@implementation PCDeploymentField

+ (instancetype)fieldWithSetting:(PCDeploymentSetting)aSetting
                           title:(NSString *)aTitle
                            type:(PCDeploymentFieldType)aType
                            help:(NSString *)aHelp
{
  PCDeploymentField *field = [[[self alloc] init] autorelease];

  field->setting = [aSetting copy];
  field->title = [aTitle copy];
  field->type = aType;
  field->help = [aHelp copy];
  return field;
}

+ (instancetype)choiceFieldWithSetting:(PCDeploymentSetting)aSetting
                                 title:(NSString *)aTitle
                               choices:(NSArray *)someChoices
                                  help:(NSString *)aHelp
{
  PCDeploymentField *field = [self fieldWithSetting:aSetting title:aTitle type:PCDeploymentFieldChoice help:aHelp];

  field->choices = [someChoices copy];
  return field;
}

- (void)dealloc
{
  [setting release];
  [title release];
  [choices release];
  [help release];
  [super dealloc];
}

- (PCDeploymentSetting)setting { return setting; }
- (NSString *)title { return title; }
- (PCDeploymentFieldType)type { return type; }
- (NSArray *)choices { return choices; }
- (NSString *)help { return help; }

@end

@implementation PCDeploymentSection

+ (instancetype)sectionWithTitle:(NSString *)aTitle fields:(NSArray *)someFields
{
  PCDeploymentSection *section = [[[self alloc] init] autorelease];

  section->title = [aTitle copy];
  section->fields = [someFields copy];
  return section;
}

- (void)dealloc
{
  [title release];
  [fields release];
  [super dealloc];
}

- (NSString *)title { return title; }
- (NSArray *)fields { return fields; }

@end

static PCDeploymentField *Text(PCDeploymentSetting setting, NSString *title, NSString *help)
{
  return [PCDeploymentField fieldWithSetting:setting title:title type:PCDeploymentFieldText help:help];
}

static PCDeploymentField *Check(PCDeploymentSetting setting, NSString *title, NSString *help)
{
  return [PCDeploymentField fieldWithSetting:setting title:title type:PCDeploymentFieldCheck help:help];
}

/* Choices from [title, value] pairs. */
static PCDeploymentField *Choice(PCDeploymentSetting setting, NSString *title, NSArray *pairs, NSString *help)
{
  NSMutableArray *choices = [NSMutableArray array];

  for (NSArray *pair in pairs)
  {
    [choices addObject:[PCDeploymentChoice choiceWithTitle:[pair objectAtIndex:0] value:[pair objectAtIndex:1]]];
  }
  return [PCDeploymentField choiceFieldWithSetting:setting title:title choices:choices help:help];
}

static PCDeploymentSection *Section(NSString *title, NSArray *fields)
{
  return [PCDeploymentSection sectionWithTitle:title fields:fields];
}

/* Everything else of a Mac application comes from the Xcode project and
 * its scheme. */
static NSArray *MacSections(void)
{
  return @[Section(@"Build", @[
    Choice(PCDeploymentSettingArchitectures, @"Architectures",
           @[@[@"Universal (Apple silicon and Intel)", @""], @[@"Apple silicon (arm64)", @"arm64"],
             @[@"Intel (x86_64)", @"x86_64"]],
           @"ARCHS of the target. Universal leaves it to Xcode's standard architectures.")])];
}

static NSArray *GNUstepSections(PCPackageFormat format)
{
  BOOL           deb = [format isEqual:PCPackageFormatDebian];
  BOOL           rpm = [format isEqual:PCPackageFormatRPM];
  BOOL           windows = [format isEqual:PCPackageFormatWindows];
  NSMutableArray *sections = [NSMutableArray array];
  NSMutableArray *build = [NSMutableArray array];
  NSMutableArray *package = [NSMutableArray array];

  [sections addObject:Section(@"Archive", @[
    /* Its choices are the kinds of the same system. */
    [PCDeploymentField choiceFieldWithSetting:PCDeploymentSettingPackageFormat title:@"Archive Target" choices:nil
                                         help:@"Choose a package format and its toolchain together. Automatic uses "
                                              @"the default toolchain for each architecture when cross-building."],
    Choice(PCDeploymentSettingArchitectures, @"Architectures",
           @[@[@"This Computer", @""], @[@"x86_64", @"x86_64"], @[@"aarch64", @"aarch64"],
             @[@"x86_64 and aarch64", @"x86_64 aarch64"]],
           @"ARCHS of the target, for all its distributions: Archive packages each "
           @"distribution once for every architecture.")])];

  [build addObject:Choice(PCDeploymentSettingBuild, @"Build",
                          @[@[@"Native", PCBuildMethodNative], @[@"Cross Toolchain", PCBuildMethodToolchain],
                            @[@"Container", PCBuildMethodContainer]],
                          @"Native builds with this computer's GNUstep; Cross Toolchain with a GNUstep "
                          @"made for the target; Container in a Docker or Podman container.")];
  /* There is no Native theme: a Mac target, built with Xcode, has the
   * native UI. */
  [build addObject:[PCDeploymentField fieldWithSetting:PCDeploymentSettingTheme title:@"Theme"
                                                  type:PCDeploymentFieldTheme
                                                  help:@"The GNUstep theme the application is built with for this "
                                                       @"platform (Archive), and run with when Build and Run use this "
                                                       @"computer's GNUstep on this system. Application Default uses "
                                                       @"the application's own default. Rebuild after changing it."]];
  [build addObject:Text(PCDeploymentSettingConfiguration, @"Configuration",
                        @"Debug builds with debug=yes, any other configuration with debug=no.")];
  [build addObject:Text(PCDeploymentSettingToolchain, @"Toolchain",
                        @"For Cross Toolchain: the folder of GNUstep.sh of a GNUstep installation "
                        @"made for the target. Choose an installation here or open Toolchains to make one.")];
  if (!windows)
  {
    [build addObject:Text(PCDeploymentSettingImage, @"Container Image",
                          @"For Container: the image to build in. ProjectCenter's own, projectcenter-gnustep:debian, "
                          @":ubuntu or :fedora, is built once for each architecture when it is missing; any "
                          @"other image needs GNUstep, or a Setup command that installs it.")];
    [build addObject:Text(PCDeploymentSettingSetup, @"Container Setup",
                          @"For Container: a shell command run in the container before the build. "
                          @"Empty for an image that has everything.")];
  }
  [build addObject:Text(PCDeploymentSettingMakeArguments, @"Make Arguments",
                        @"More arguments for make or the build script, such as \"strip=yes\".")];
  [sections addObject:Section(@"Build", build)];

  if (deb || rpm)
  {
    [package addObject:Text(PCDeploymentSettingPackageName, @"Package Name", @"The name of the package, in lowercase.")];
    [package addObject:Text(PCDeploymentSettingVersion, @"Version", @"The package version; by default the project's.")];
    if (rpm)
    {
      [package addObject:Text(PCDeploymentSettingRelease, @"Release", @"The release of this version of the package.")];
      [package addObject:Text(PCDeploymentSettingLicense, @"License", @"The license, such as GPL-2.0-or-later.")];
    }
    else
    {
      [package addObject:Text(PCDeploymentSettingMaintainer, @"Maintainer", @"Name and email address, \"Name <address>\".")];
      [package addObject:Text(PCDeploymentSettingSection, @"Section", @"The archive section of the package.")];
    }
    [package addObject:Text(PCDeploymentSettingSummary, @"Summary", @"One line that describes the application.")];
    [package addObject:Text(PCDeploymentSettingHomepage, @"Homepage", @"The application's web site.")];
    [package addObject:Text(PCDeploymentSettingDepends, deb ? @"Depends" : @"Requires",
                            @"More packages the application needs, separated by commas.")];
    [package addObject:Check(PCDeploymentSettingAutomaticDependencies, @"Find Dependencies",
                             deb ? @"Adds the packages of the libraries the application links, and of "
                                   @"GNUstep's back end, where dpkg knows them (Native and Container)."
                                 : @"Lets rpmbuild add the libraries the application links.")];
    [sections addObject:Section(@"Package", package)];
    [sections addObject:Section(@"Installation", @[
      Text(PCDeploymentSettingInstallFolder, @"Install Folder", @"Where the package installs the application bundle."),
      Check(PCDeploymentSettingLauncher, @"Command", @"Installs a command in /usr/bin that starts the application."),
      Check(PCDeploymentSettingIncludeGNUstep, @"Include GNUstep",
            @"Puts the GNUstep the application is built with (its libraries, back end, resources and tools) "
            @"inside the bundle, with GNUstep/run to start it: the package needs no GNUstep of its own. "
            @"Off, it depends on projectcenter-gnustep, which Archive puts next to it."),
      Text(PCDeploymentSettingCategories, @"Menu Categories",
           @"Categories of the desktop entry, separated by semicolons; empty makes no entry."),
      Text(PCDeploymentSettingIcon, @"Icon", @"A PNG or SVG file of the project for the desktop entry; empty uses "
           @"the application's icon (the target's App Icon set)."),
      Text(PCDeploymentSettingFileName, @"File Name", @"The name of the file Archive makes.")])];
    return sections;
  }
  [package addObject:Text(PCDeploymentSettingVersion, @"Version", @"The version in the file name; by default the project's.")];
  if (windows)
  {
    [package addObject:Check(PCDeploymentSettingIncludeLibraries, @"Include DLLs",
                             @"Copies the DLLs the application needs from GNUstep's folders next to it.")];
    [package addObject:Text(PCDeploymentSettingLibraryFolders, @"Library Folders",
                            @"More folders to find DLLs in, separated by colons.")];
  }
  else
  {
    [package addObject:Check(PCDeploymentSettingIncludeGNUstep, @"Include GNUstep",
                             @"Puts the GNUstep the application is built with inside the bundle, with "
                             @"GNUstep/run to start it, so it runs where no GNUstep is installed.")];
  }
  [package addObject:Text(PCDeploymentSettingFileName, @"File Name", @"The name of the file Archive makes.")];
  [sections addObject:Section(@"Package", package)];
  return sections;
}

// --- Kinds

static NSMutableArray *Kinds = nil;

/* PackageName -> PACKAGE_NAME. */
static NSString *SettingWord(NSString *key)
{
  NSMutableString *word = [NSMutableString string];
  NSCharacterSet  *upper = [NSCharacterSet uppercaseLetterCharacterSet];
  NSUInteger      i;

  for (i = 0; i < [key length]; i++)
  {
    unichar c = [key characterAtIndex:i];

    if (i > 0 && [upper characterIsMember:c] && ![upper characterIsMember:[key characterAtIndex:i - 1]])
    {
      [word appendString:@"_"];
    }
    [word appendString:[[NSString stringWithCharacters:&c length:1] uppercaseString]];
  }
  return word;
}

@implementation PCPackageKind

+ (void)initialize
{
  NSDictionary  *debian = @{@"amd64": @"amd64", @"x86_64": @"amd64", @"arm64": @"arm64", @"aarch64": @"arm64"};
  NSDictionary  *fedora = @{@"amd64": @"x86_64", @"x86_64": @"x86_64", @"arm64": @"aarch64", @"aarch64": @"aarch64"};
  NSDictionary  *gnu = @{@"arm64": @"aarch64", @"i386": @"i686"};
  NSString      *apt = @"apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "
                       @"gnustep-devel >/dev/null";
  NSString      *dnf = @"dnf install -y -q make gcc-objc gnustep-make gnustep-base-devel gnustep-gui-devel "
                       @"gnustep-back rpm-build";
  PCPackageKind *kind;

  if (self != [PCPackageKind class] || Kinds) return;
  Kinds = [[NSMutableArray alloc] init];

  kind = [[self alloc] initWithFormat:PCPackageFormatMacApp title:@"macOS"
                              summary:@"Application, as a zip archive or disk image"
                      operatingSystem:PCOperatingSystemMacOS settingWord:@"MACOS" architectures:@[]];
  [kind setFileNameTemplate:@"$(Product)-$(Version).$(Format)"];
  [kind setSections:MacSections()];
  [self registerKind:[kind autorelease]];

  /* Debian packages and tarballs run on Debian's glibc: Debian toolchains. */
  kind = [[self alloc] initWithFormat:PCPackageFormatDebian title:@"Debian / Ubuntu" summary:@".deb package"
                      operatingSystem:PCOperatingSystemLinux settingWord:@"DEBIAN"
                        architectures:@[@"amd64", @"arm64", @"armhf", @"i386", @"riscv64"]];
  [kind setMachineNames:@{@"x86_64": @"amd64", @"aarch64": @"arm64", @"armv7": @"armhf", @"i686": @"i386"}];
  [kind setToolchainDistribution:@"debian" release:@"trixie" architectures:debian];
  [kind setContainerImage:@"projectcenter-gnustep:debian" setup:apt];
  [kind setFileNameTemplate:@"$(PackageName)_$(Version)_$(Architecture).deb"];
  [kind setPackageTools:@[@"dpkg-deb"] formula:@"dpkg"];
  [kind setSections:GNUstepSections(PCPackageFormatDebian)];
  [self registerKind:[kind autorelease]];

  kind = [[self alloc] initWithFormat:PCPackageFormatRPM title:@"Fedora / openSUSE" summary:@".rpm package"
                      operatingSystem:PCOperatingSystemLinux settingWord:@"RPM"
                        architectures:@[@"x86_64", @"aarch64"]];
  [kind setMachineNames:gnu];
  [kind setToolchainDistribution:@"fedora" release:@"45" architectures:fedora];
  [kind setContainerImage:@"projectcenter-gnustep:fedora" setup:dnf];
  /* rpm's version has no "-". */
  [kind setFileNameTemplate:@"$(PackageName)-$(UnderscoredVersion)-$(Release).$(Architecture).rpm"];
  [kind setPackageTools:@[@"rpmbuild"] formula:@"rpm"];
  [kind setSections:GNUstepSections(PCPackageFormatRPM)];
  [self registerKind:[kind autorelease]];

  kind = [[self alloc] initWithFormat:PCPackageFormatTarball title:@"Linux"
                              summary:@".tar.gz archive of the application"
                      operatingSystem:PCOperatingSystemLinux settingWord:@"TARBALL"
                        architectures:@[@"x86_64", @"aarch64"]];
  [kind setMachineNames:gnu];
  [kind setToolchainDistribution:@"debian" release:@"trixie" architectures:debian];
  [kind setContainerImage:@"projectcenter-gnustep:debian" setup:apt];
  [kind setFileNameTemplate:@"$(Product)-$(Version)-linux-$(Architecture).tar.gz"];
  [kind setSections:GNUstepSections(PCPackageFormatTarball)];
  [self registerKind:[kind autorelease]];

  /* No containers: natively or with a cross toolchain. */
  kind = [[self alloc] initWithFormat:PCPackageFormatWindows title:@"Windows"
                              summary:@".zip archive of the application"
                      operatingSystem:PCOperatingSystemWindows settingWord:@"WINDOWS"
                        architectures:@[@"x86_64", @"i686"]];
  [kind setMachineNames:gnu];
  [kind setFileNameTemplate:@"$(Product)-$(Version)-windows-$(Architecture).zip"];
  [kind setPackageTools:@[@"zip", @"ditto", @"bsdtar"] formula:@"zip"];
  [kind setSections:GNUstepSections(PCPackageFormatWindows)];
  [self registerKind:[kind autorelease]];
}

+ (NSArray *)kinds
{
  return [NSArray arrayWithArray:Kinds];
}

+ (PCPackageKind *)kindWithFormat:(PCPackageFormat)aFormat
{
  for (PCPackageKind *kind in Kinds)
  {
    if ([[kind format] isEqual:aFormat]) return kind;
  }
  return nil;
}

+ (NSArray *)kindsForOperatingSystem:(PCOperatingSystem)system
{
  NSMutableArray *kinds = [NSMutableArray array];

  for (PCPackageKind *kind in Kinds)
  {
    if ([[kind operatingSystem] isEqual:system]) [kinds addObject:kind];
  }
  return kinds;
}

+ (void)registerKind:(PCPackageKind *)kind
{
  [self kinds];
  if (kind && [self kindWithFormat:[kind format]] == nil) [Kinds addObject:kind];
}

// --- This computer

+ (PCOperatingSystem)hostOperatingSystem
{
#if defined(__APPLE__)
  return PCOperatingSystemMacOS;
#elif defined(_WIN32) || defined(__MINGW32__)
  return PCOperatingSystemWindows;
#else
  return PCOperatingSystemLinux;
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

+ (PCPackageKind *)hostKind
{
  PCOperatingSystem system = [self hostOperatingSystem];
  NSString          *release;
  NSMutableSet      *words = [NSMutableSet set];

  if ([system isEqual:PCOperatingSystemMacOS]) return [self kindWithFormat:PCPackageFormatMacApp];
  if ([system isEqual:PCOperatingSystemWindows]) return [self kindWithFormat:PCPackageFormatWindows];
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
  if ([words containsObject:@"debian"] || [words containsObject:@"ubuntu"])
  {
    return [self kindWithFormat:PCPackageFormatDebian];
  }
  for (NSString *word in words)
  {
    if ([word isEqual:@"fedora"] || [word isEqual:@"rhel"] || [word isEqual:@"centos"]
        || [word hasPrefix:@"suse"] || [word hasPrefix:@"opensuse"])
    {
      return [self kindWithFormat:PCPackageFormatRPM];
    }
  }
  return [self kindWithFormat:PCPackageFormatTarball];
}

// --- A kind

- (instancetype)initWithFormat:(PCPackageFormat)aFormat
                         title:(NSString *)aTitle
                       summary:(NSString *)aSummary
               operatingSystem:(PCOperatingSystem)system
                   settingWord:(NSString *)word
                 architectures:(NSArray *)someArchitectures
{
  if ((self = [super init]))
  {
    format = [aFormat copy];
    title = [aTitle copy];
    summary = [aSummary copy];
    operatingSystem = [system copy];
    settingWord = [word copy];
    architectures = [someArchitectures copy];
    sections = [[NSArray alloc] init];
  }
  return self;
}

- (void)dealloc
{
  [format release];
  [title release];
  [summary release];
  [operatingSystem release];
  [settingWord release];
  [architectures release];
  [toolchainDistribution release];
  [toolchainRelease release];
  [toolchainArchitectures release];
  [machineNames release];
  [containerImage release];
  [containerSetup release];
  [fileNameTemplate release];
  [packageTools release];
  [packageToolFormula release];
  [sections release];
  [super dealloc];
}

- (NSString *)description
{
  return [NSString stringWithFormat:@"<%@ %@>", [self class], format];
}

- (void)setToolchainDistribution:(NSString *)distribution
                         release:(NSString *)release
                   architectures:(NSDictionary *)names
{
  ASSIGNCOPY(toolchainDistribution, distribution);
  ASSIGNCOPY(toolchainRelease, release);
  ASSIGNCOPY(toolchainArchitectures, names);
}

- (void)setMachineNames:(NSDictionary *)names
{
  ASSIGNCOPY(machineNames, names);
}

- (void)setContainerImage:(NSString *)image setup:(NSString *)setup
{
  ASSIGNCOPY(containerImage, image);
  ASSIGNCOPY(containerSetup, setup);
}

- (void)setFileNameTemplate:(NSString *)template
{
  ASSIGNCOPY(fileNameTemplate, template);
}

- (void)setPackageTools:(NSArray *)tools formula:(NSString *)formula
{
  ASSIGNCOPY(packageTools, tools);
  ASSIGNCOPY(packageToolFormula, formula);
}

- (void)setSections:(NSArray *)someSections
{
  ASSIGNCOPY(sections, someSections ? someSections : [NSArray array]);
}

- (PCPackageFormat)format { return format; }
- (NSString *)title { return title; }
- (NSString *)summary { return summary; }
- (NSString *)settingWord { return settingWord; }
- (PCOperatingSystem)operatingSystem { return operatingSystem; }
- (NSArray *)architectures { return architectures; }
- (NSString *)containerImage { return containerImage; }
- (NSString *)containerSetup { return containerSetup; }
- (NSString *)fileNameTemplate { return fileNameTemplate; }
- (NSArray *)packageTools { return packageTools; }
- (NSString *)packageToolFormula { return packageToolFormula; }
- (NSString *)toolchainDistribution { return toolchainDistribution; }
- (BOOL)acceptsToolchainDistribution:(NSString *)distribution
{
  return [operatingSystem isEqual:PCOperatingSystemLinux]
    && ([format isEqual:PCPackageFormatTarball] || [toolchainDistribution isEqual:distribution]);
}
- (NSString *)toolchainRelease { return toolchainRelease; }
- (NSArray *)sections { return sections; }

- (BOOL)buildsWithGNUstep
{
  return ![operatingSystem isEqual:PCOperatingSystemMacOS];
}

- (NSString *)architectureForMachine:(NSString *)machine
{
  /* armv7l, armv7hl... */
  NSString *name = [machineNames objectForKey:[machine hasPrefix:@"armv7"] ? @"armv7" : machine];

  return name ? name : machine;
}

- (NSString *)defaultArchitecture
{
  NSString *native;

  if (![self buildsWithGNUstep] || [architectures count] == 0) return @"";
  native = [self architectureForMachine:[PCPackageKind hostMachine]];
  return [architectures containsObject:native] ? native : [architectures objectAtIndex:0];
}

- (NSString *)toolchainArchitectureFor:(NSString *)architecture
{
  return architecture ? [toolchainArchitectures objectForKey:architecture] : nil;
}

- (NSArray *)fields
{
  NSMutableArray *fields = [NSMutableArray array];

  for (PCDeploymentSection *section in sections)
  {
    [fields addObjectsFromArray:[section fields]];
  }
  return fields;
}

- (NSArray *)settings
{
  NSMutableArray *settings = [NSMutableArray array];

  for (PCDeploymentField *field in [self fields])
  {
    [settings addObject:[field setting]];
  }
  return settings;
}

- (BOOL)hasSetting:(PCDeploymentSetting)setting
{
  return [[self settings] containsObject:setting];
}

- (NSString *)buildSettingForSetting:(PCDeploymentSetting)setting
{
  if ([setting isEqual:PCDeploymentSettingArchitectures]) return @"ARCHS";
  if ([setting isEqual:PCDeploymentSettingPackageFormat] || ![self buildsWithGNUstep]) return nil;
  /* Only the kind's own settings; not Scheme, Format... */
  if (![self hasSetting:setting]) return nil;
  return [NSString stringWithFormat:@"GNUSTEP_%@_%@", settingWord, SettingWord(setting)];
}

@end
