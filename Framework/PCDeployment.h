/*
 PCDeployment.h

 Deployment of an Xcode project: the packages that Archive builds of its
 targets, and the scripts that build and make them.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import <Foundation/Foundation.h>
#import "PCDeploymentTypes.h"

@class PCPackageKind;
@class PCXcodeTarget;

/* The product of a project read by +[PCXcodeProject projectAtPath:error:],
 * from its Release build settings and Info.plist. */
@interface PCDeploymentProduct : NSObject
{
  NSString *targetName;
  NSString *productName;
  NSString *displayName;
  NSString *version;
  NSString *identifier;
  NSDictionary *sources; // the files it is read from: path -> modification date
}
/* Read once for each project and target, and again when project.pbxproj or
 * the Info.plist changes. */
+ (PCDeploymentProduct *)productOfProject:(NSDictionary *)projectDict;
- (NSString *)targetName;
- (NSString *)productName;
- (NSString *)displayName;
- (NSString *)version;
/* CFBundleIdentifier; empty without one. */
- (NSString *)identifier;
@end

/* One package of one target: its kind and its settings.
 *
 * The Deployment of an Xcode project lives in the build settings of its
 * targets, where Xcode leaves it alone:
 * - A target that Xcode builds (-[PCXcodeTarget SDK] macosx) has a macOS
 *   application, whose only setting is the target's ARCHS (Architectures);
 *   the rest comes from the Xcode project.
 * - A target that GNUstep builds (SDK gnustep), and a Mac application too,
 *   lists its Linux package kinds in GNUSTEP_DISTRIBUTIONS (Debian, RPM,
 *   Linux: their PCPackageFormat) and keeps each one's settings as
 *   GNUSTEP_<KIND>_<SETTING> (-[PCPackageKind buildSettingForSetting:]). A
 *   Mac application is cross built for Linux as it is, so it needs no second
 *   target. The architectures of all its Linux kinds are in ARCHS, or in
 *   GNUSTEP_ARCHS for a Mac target, whose ARCHS is Xcode's.
 * Each GNUstep deployment has its own Theme, which Archive builds it with,
 * and which a native Build and Run use on a system of its kind
 * (+nativeDeploymentOfTarget:). macOS has none: native UI.
 * Settings are written into every configuration of the target, and only
 * when changed: one that is not there takes its default
 * (-defaultValueForSetting:project:).
 *
 * Without a build script, GNUstep deployments build with ProjectCenter's
 * compiler (pc-xcode-build.py), as Build does; else with make. macOS is
 * built with xcodebuild archive. Foundation only, so the tests can use it. */
@interface PCDeployment : NSObject <NSCopying>
{
  PCPackageKind       *kind;
  NSString            *targetName;
  NSString            *name;
  NSString            *architecture;
  BOOL                enabled;
  NSMutableDictionary *values;
}

/* A deployment of the kind with these settings ({PCDeploymentSetting:
 * NSString}); nil for a format that is not registered. */
+ (instancetype)deploymentWithFormat:(PCPackageFormat)format values:(NSDictionary *)someValues;
- (instancetype)initWithKind:(PCPackageKind *)aKind values:(NSDictionary *)someValues;

- (PCPackageKind *)kind;
- (PCPackageFormat)format;
/* The target it is read from, nil if it is made by hand. */
- (NSString *)targetName;
- (void)setTargetName:(NSString *)aName;
/* For Archive: "Debian / Ubuntu (arm64)"; by default the kind's title. */
- (NSString *)name;
- (void)setName:(NSString *)aName;
/* For Archive: the architecture to build, one of Architectures in the
 * kind's own words; by default this computer's, if the kind has it, else
 * its first. For macOS, ARCHS of xcodebuild, empty for Xcode's choice. */
- (NSString *)architecture;
- (void)setArchitecture:(NSString *)anArchitecture;
- (BOOL)isEnabled;
- (void)setEnabled:(BOOL)flag;

/* The settings as they are set, without defaults. */
- (NSDictionary *)values;
/* A setting as it is set, nil when not. */
- (NSString *)ownValueForSetting:(PCDeploymentSetting)setting;
/* Empty or nil removes it. */
- (void)setOwnValue:(NSString *)value forSetting:(PCDeploymentSetting)setting;
/* The value a setting has when the deployment doesn't set it. projectDict
 * may be nil, which leaves out what the project says. */
- (NSString *)defaultValueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict;
/* The setting, or its default. */
- (NSString *)valueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict;
- (BOOL)boolValueForSetting:(PCDeploymentSetting)setting project:(NSDictionary *)projectDict;
- (PCBuildMethod)buildMethodForProject:(NSDictionary *)projectDict;

/* The deployment as another kind: it keeps the settings the new kind has
 * too. self for its own kind, nil for an unknown one. */
- (PCDeployment *)deploymentChangedToFormat:(PCPackageFormat)format;
/* The settings of the form that its Build doesn't use. */
- (NSSet *)unusedSettings;

/* The file Archive makes (RPM packages are named by rpmbuild, so this is
 * the expected name). */
- (NSString *)fileNameForProject:(NSDictionary *)projectDict;
/* What keeps this computer from archiving it: sentences such as
 * "dpkg-deb is not installed (brew install dpkg).", empty when it can. */
- (NSArray *)problemsForProject:(NSDictionary *)projectDict;
/* The themes it can be built with: those installed in the GNUstep its Build
 * uses. Native: this computer's (+[PCXcodeProject installedThemes]); Cross
 * Toolchain: the toolchain's, in sysroot/opt/gnustep/lib/pkgconfig;
 * Container: what ProjectCenter's image is built with (Default, Classic,
 * GTK4Native and +themeSources), nil for another image, whose themes are
 * unknown. Empty for macOS. Sorted names. */
- (NSArray *)themesForProject:(NSDictionary *)projectDict;

/* Cross toolchains (Make Toolchain..., make-toolchain.sh): the one for this
 * deployment (debian-trixie-arm64), which is the default Toolchain, nil for
 * kinds and architectures there is none of (only Debian packages, RPMs and
 * Linux tarballs, on arm64 and amd64); and the arguments for /bin/sh that
 * make it, or nil. The default Build of a Linux deployment is Cross
 * Toolchain once its toolchain is there, else Container. */
- (NSString *)standardToolchainForProject:(NSDictionary *)projectDict;
- (NSArray *)makeToolchainArgumentsForProject:(NSDictionary *)projectDict;

// --- Kept in the targets

/* The Linux package kinds of a target, in its order. */
+ (NSArray *)packageKindsOfTarget:(PCXcodeTarget *)target;
/* The deployments of a target: macOS for a target that Xcode builds, then
 * one for each Linux package kind of a GNUstep target or Mac application. */
+ (NSArray *)deploymentsOfTarget:(PCXcodeTarget *)target;
/* What Archive makes for the project at path (the .xcodeproj): macOS for
 * every Mac application target (with its own scheme where it has one), and
 * every Linux package kind of each target once for each architecture,
 * with a name and an architecture. */
+ (NSArray *)deploymentsOfProjectAtPath:(NSString *)path;
/* The deployments for the targets that the toolbar scheme archives. */
+ (NSArray *)deploymentsForProject:(NSDictionary *)projectDict scheme:(NSDictionary *)scheme;

/* The deployment of the target that describes this computer's system, which
 * a native Build and Run take their settings (Theme) from: the one of
 * +[PCPackageKind hostKind], or on Linux, the tarball. nil when the target
 * has none: on the Mac, a Mac target's macOS (whose UI is native) or
 * nothing. */
+ (PCDeployment *)nativeDeploymentOfTarget:(PCXcodeTarget *)target;
+ (PCDeployment *)deploymentOfTarget:(PCXcodeTarget *)target forHostKind:(PCPackageKind *)hostKind;

/* Edits, written into the target's build settings at once. An empty or nil
 * value removes the setting. */
+ (BOOL)setValue:(NSString *)value
      forSetting:(PCDeploymentSetting)setting
    ofDeployment:(PCDeployment *)deployment
          target:(PCXcodeTarget *)target
   projectAtPath:(NSString *)path
           error:(NSString **)error;
+ (BOOL)addPackageFormat:(PCPackageFormat)format
                toTarget:(PCXcodeTarget *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error;
/* Removes the package kind and its settings. */
+ (BOOL)removePackageFormat:(PCPackageFormat)format
                 fromTarget:(PCXcodeTarget *)target
              projectAtPath:(NSString *)path
                      error:(NSString **)error;
/* Changes a deployment of a target into another kind, in its place; refused
 * if the target has that one already. */
+ (BOOL)changeDeployment:(PCDeployment *)deployment
                toFormat:(PCPackageFormat)format
                ofTarget:(PCXcodeTarget *)target
           projectAtPath:(NSString *)path
                   error:(NSString **)error;
/* Change the package format and toolchain together. An empty path restores
 * the automatic toolchain. Choosing an installation selects Cross Toolchain. */
+ (BOOL)selectArchiveTargetForDeployment:(PCDeployment *)deployment
                                  format:(PCPackageFormat)format
                               toolchain:(NSString *)folder
                                  target:(PCXcodeTarget *)target
                           projectAtPath:(NSString *)path
                                   error:(NSString **)error;

// --- Archive

/* The scripts that archive the deployments into folder: {File name: text},
 * archive.sh running the others, one for each deployment. They are kept in
 * build/Deployment of the project folder, which the container mounts, and
 * folder must be inside the project folder too. makeTool is GNUstep's make
 * for native and toolchain builds. */
+ (NSDictionary *)archiveScriptsForProject:(NSDictionary *)projectDict
                               deployments:(NSArray *)deployments
                                    folder:(NSString *)folder
                                  makeTool:(NSString *)makeTool;
/* Writes them and returns the path of archive.sh, or nil. */
+ (NSString *)writeArchiveScriptsForProject:(NSDictionary *)projectDict
                                deployments:(NSArray *)deployments
                                     folder:(NSString *)folder
                                   makeTool:(NSString *)makeTool
                                      error:(NSString **)error;
/* A new folder for an archive: build/Archives/<Product> <date and time>. */
+ (NSString *)archiveFolderForProject:(NSDictionary *)projectDict;

// --- Themes and tools

/* The themes, besides GTK4Native, that make-toolchain.sh (--theme) and
 * ProjectCenter's image build into the GNUstep they make: the
 * GNUstepThemes user default, a list of source folders and git URLs. */
+ (NSArray *)themeSources;
/* A theme source's name: GNUSTEP_THEME_NAME in its GNUmakefile, else its
 * folder's name (a git URL's, without .git). */
+ (NSString *)nameOfThemeSource:(NSString *)source;
/* A file of ProjectCenter's resources (pc-xcode-build.py,
 * GNUstep-image.Dockerfile, gnustep-image.sh), else of the folder in the
 * environment variable PROJECTCENTER_RESOURCES (for the tests), or nil. */
+ (NSString *)pathOfResource:(NSString *)file;
/* The folder cross toolchains are made in, ~/gnustep-toolchains (or
 * $PROJECTCENTER_TOOLCHAINS, for the tests). */
+ (NSString *)toolchainsFolder;
/* A command line tool on the PATH or in the usual places of Homebrew,
 * MacPorts and Docker, or nil. */
+ (NSString *)pathOfTool:(NSString *)toolName;

@end
