/*
 PCPackageKind.h

 The kinds of package Archive makes (a macOS application, Debian and RPM
 packages, Linux tarballs, Windows zip archives), and the settings form of
 each.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import <Foundation/Foundation.h>
#import "PCDeploymentTypes.h"

typedef NS_ENUM(NSInteger, PCDeploymentFieldType)
{
  PCDeploymentFieldText,
  PCDeploymentFieldChoice, // one of -choices
  PCDeploymentFieldCheck,  // YES or NO
  PCDeploymentFieldTheme   // a GNUstep theme of the deployment's GNUstep; empty for none
};

/* An entry of a Choice field's menu. */
@interface PCDeploymentChoice : NSObject
{
  NSString *title;
  NSString *value;
}
+ (instancetype)choiceWithTitle:(NSString *)aTitle value:(NSString *)aValue;
- (NSString *)title;
- (NSString *)value;
@end

/* A field of the Deployment tab's form: one setting. */
@interface PCDeploymentField : NSObject
{
  PCDeploymentSetting   setting;
  NSString              *title;
  PCDeploymentFieldType type;
  NSArray               *choices;
  NSString              *help;
}
+ (instancetype)fieldWithSetting:(PCDeploymentSetting)aSetting
                           title:(NSString *)aTitle
                            type:(PCDeploymentFieldType)aType
                            help:(NSString *)aHelp;
+ (instancetype)choiceFieldWithSetting:(PCDeploymentSetting)aSetting
                                 title:(NSString *)aTitle
                               choices:(NSArray *)someChoices
                                  help:(NSString *)aHelp;
- (PCDeploymentSetting)setting;
- (NSString *)title;
- (PCDeploymentFieldType)type;
/* PCDeploymentChoice each, for a Choice field; else nil. */
- (NSArray *)choices;
- (NSString *)help;
@end

/* A titled group of fields. */
@interface PCDeploymentSection : NSObject
{
  NSString *title;
  NSArray  *fields;
}
+ (instancetype)sectionWithTitle:(NSString *)aTitle fields:(NSArray *)someFields;
- (NSString *)title;
- (NSArray *)fields;
@end

/* A kind of package: what it is called, the system it runs on, the
 * architectures it has (in its own words: amd64 for Debian, x86_64 for
 * RPM), the settings it has, and how they are kept in the target. The
 * kinds are registered once; +registerKind: adds another. */
@interface PCPackageKind : NSObject
{
  PCPackageFormat   format;
  NSString          *title;
  NSString          *summary;
  PCOperatingSystem operatingSystem;
  NSString          *settingWord;
  NSArray           *architectures;
  NSString          *toolchainDistribution;
  NSString          *toolchainRelease;
  NSDictionary      *toolchainArchitectures;
  NSDictionary      *machineNames;
  NSString          *containerImage;
  NSString          *containerSetup;
  NSString          *fileNameTemplate;
  NSArray           *packageTools;
  NSString          *packageToolFormula;
  NSArray           *sections;
}

/* All kinds, in menu order. */
+ (NSArray *)kinds;
+ (PCPackageKind *)kindWithFormat:(PCPackageFormat)aFormat;
/* The kinds whose packages run on the system, in menu order. */
+ (NSArray *)kindsForOperatingSystem:(PCOperatingSystem)system;
+ (void)registerKind:(PCPackageKind *)kind;

/* This computer: its system, its architecture as uname says it (arm64,
 * x86_64, aarch64...), and the kind of package that installs on it: macOS,
 * Windows, or on Linux Debian for Debian, Ubuntu and their derivatives, RPM
 * for Fedora, openSUSE and Red Hat's, the tarball for the others (from
 * /etc/os-release). */
+ (PCOperatingSystem)hostOperatingSystem;
+ (NSString *)hostMachine;
+ (PCPackageKind *)hostKind;

/* settingWord is the KIND of its build settings, GNUSTEP_<KIND>_<SETTING>;
 * architectures, in its words, the first being the default. */
- (instancetype)initWithFormat:(PCPackageFormat)aFormat
                         title:(NSString *)aTitle
                       summary:(NSString *)aSummary
               operatingSystem:(PCOperatingSystem)system
                   settingWord:(NSString *)word
                 architectures:(NSArray *)someArchitectures;
/* The distribution of ProjectCenter's cross toolchains for it
 * (make-toolchain.sh --distribution), their release, and their
 * architectures by this kind's names; nil without one. */
- (void)setToolchainDistribution:(NSString *)distribution
                         release:(NSString *)release
                   architectures:(NSDictionary *)names;
/* The kind's names of machines as uname says them (x86_64 -> amd64);
 * others are named as uname does. */
- (void)setMachineNames:(NSDictionary *)names;
/* The default image of Container builds, and the command that installs
 * GNUstep in an image that is not ProjectCenter's; no image: the kind is
 * not built in containers. */
- (void)setContainerImage:(NSString *)image setup:(NSString *)setup;
/* The default file name: $(PackageName), $(Product), $(Version),
 * $(UnderscoredVersion) ("-" as "_"), $(Release), $(Architecture) and
 * $(Format) are replaced
 * (-[PCDeployment fileNameForProject:]). */
- (void)setFileNameTemplate:(NSString *)template;
/* The tools that make the package here, any one of them, and the Homebrew
 * formula that installs the first. */
- (void)setPackageTools:(NSArray *)tools formula:(NSString *)formula;
- (void)setSections:(NSArray *)someSections;

- (PCPackageFormat)format;
/* "Debian / Ubuntu", and ".deb package". */
- (NSString *)title;
- (NSString *)summary;
- (PCOperatingSystem)operatingSystem;
/* The KIND of its build settings, GNUSTEP_<KIND>_<SETTING>: DEBIAN,
 * TARBALL. */
- (NSString *)settingWord;
/* Every kind but macOS's is built with GNUstep. */
- (BOOL)buildsWithGNUstep;
- (NSArray *)architectures;
/* A machine as uname says it (arm64, x86_64, i686) in the kind's words. */
- (NSString *)architectureForMachine:(NSString *)machine;
/* The architecture this computer builds natively, if the kind has it, else
 * the kind's first. Empty for macOS (Xcode's choice). */
- (NSString *)defaultArchitecture;

- (NSString *)containerImage;
- (NSString *)containerSetup;
- (NSString *)fileNameTemplate;
- (NSArray *)packageTools;
- (NSString *)packageToolFormula;

- (NSString *)toolchainDistribution;
- (BOOL)acceptsToolchainDistribution:(NSString *)distribution;
- (NSString *)toolchainRelease;
/* The toolchain's name of an architecture of this kind, or nil. */
- (NSString *)toolchainArchitectureFor:(NSString *)architecture;

/* The form: PCDeploymentSection each. */
- (NSArray *)sections;
/* The fields of all sections, in order. */
- (NSArray *)fields;
- (NSArray *)settings;
- (BOOL)hasSetting:(PCDeploymentSetting)setting;
/* The build setting a setting is kept in: ARCHS for Architectures,
 * GNUSTEP_<KIND>_<SETTING> for the other settings of a GNUstep kind
 * (GNUSTEP_DEBIAN_PACKAGE_NAME); nil for those that are not kept. */
- (NSString *)buildSettingForSetting:(PCDeploymentSetting)setting;
@end
