/*
 PCDeploymentTypes.h

 The words of Xcode targets and their Deployment, as typed constants: how a
 target is built (its SDK), the systems its packages run on, the kinds of
 package Archive makes, how a GNUstep package is built, and the settings of
 a deployment.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#ifndef _PCDeploymentTypes_h_
#define _PCDeploymentTypes_h_

#import <Foundation/Foundation.h>

/* GNUstep's Foundation doesn't have it. */
#ifndef NS_TYPED_EXTENSIBLE_ENUM
#define NS_TYPED_EXTENSIBLE_ENUM
#endif

/* How a target is built: the SDK of its SDKROOT (or SUPPORTED_PLATFORMS).
 * Xcode builds macosx targets; GNUstep builds gnustep targets. It says
 * nothing about the systems a target's packages run on: those are the
 * operating systems of its Deployment's package kinds. The values are the
 * words of the build settings. */
typedef NSString *PCTargetSDK NS_TYPED_EXTENSIBLE_ENUM;
extern PCTargetSDK const PCTargetSDKMacOS;   // macosx
extern PCTargetSDK const PCTargetSDKGNUstep; // gnustep

/* An operating system: the one a package runs on, and this computer's. */
typedef NSString *PCOperatingSystem NS_TYPED_EXTENSIBLE_ENUM;
extern PCOperatingSystem const PCOperatingSystemMacOS;   // macOS
extern PCOperatingSystem const PCOperatingSystemLinux;   // Linux
extern PCOperatingSystem const PCOperatingSystemWindows; // Windows

/* What Archive makes for a deployment (see PCPackageKind). The values are
 * the words of GNUSTEP_DISTRIBUTIONS. */
typedef NSString *PCPackageFormat NS_TYPED_EXTENSIBLE_ENUM;
extern PCPackageFormat const PCPackageFormatMacApp;  // macOS: a zip or disk image of the .app
extern PCPackageFormat const PCPackageFormatDebian;  // Debian: a .deb
extern PCPackageFormat const PCPackageFormatRPM;     // RPM: an .rpm
extern PCPackageFormat const PCPackageFormatTarball; // Linux: a .tar.gz of the .app
extern PCPackageFormat const PCPackageFormatWindows; // Windows: a .zip

/* How a GNUstep package is built (the Build setting):
 * - Native: with this computer's GNUstep, for this computer's system and
 *   architecture.
 * - Toolchain: cross compiled with another GNUstep installation made for
 *   the target system (Toolchain is the folder of its GNUstep.sh); the
 *   package is made here.
 * - Container: in a Docker or Podman container of the target system
 *   (Image), which builds and packages. */
typedef NSString *PCBuildMethod NS_TYPED_EXTENSIBLE_ENUM;
extern PCBuildMethod const PCBuildMethodNative;    // Native
extern PCBuildMethod const PCBuildMethodToolchain; // Toolchain
extern PCBuildMethod const PCBuildMethodContainer; // Container

/* A setting of a deployment. A GNUstep package kind keeps its settings as
 * build settings of the target, GNUSTEP_<KIND>_<SETTING> (+[PCPackageKind
 * buildSettingForSetting:]); macOS only Architectures (ARCHS). */
typedef NSString *PCDeploymentSetting NS_TYPED_EXTENSIBLE_ENUM;
/* The package-format part of the Archive Target choice; not kept separately. */
extern PCDeploymentSetting const PCDeploymentSettingPackageFormat;
/* ARCHS of the target, for all its kinds; empty for Xcode's standard ones
 * or this computer's. */
extern PCDeploymentSetting const PCDeploymentSettingArchitectures;
extern PCDeploymentSetting const PCDeploymentSettingBuild;          // a PCBuildMethod
extern PCDeploymentSetting const PCDeploymentSettingTheme;
extern PCDeploymentSetting const PCDeploymentSettingConfiguration;
extern PCDeploymentSetting const PCDeploymentSettingToolchain;
extern PCDeploymentSetting const PCDeploymentSettingImage;
extern PCDeploymentSetting const PCDeploymentSettingSetup;
extern PCDeploymentSetting const PCDeploymentSettingMakeArguments;
extern PCDeploymentSetting const PCDeploymentSettingPackageName;
extern PCDeploymentSetting const PCDeploymentSettingVersion;
extern PCDeploymentSetting const PCDeploymentSettingRelease;
extern PCDeploymentSetting const PCDeploymentSettingLicense;
extern PCDeploymentSetting const PCDeploymentSettingMaintainer;
extern PCDeploymentSetting const PCDeploymentSettingSection;
extern PCDeploymentSetting const PCDeploymentSettingSummary;
extern PCDeploymentSetting const PCDeploymentSettingHomepage;
extern PCDeploymentSetting const PCDeploymentSettingDepends;
extern PCDeploymentSetting const PCDeploymentSettingAutomaticDependencies; // YES or NO
extern PCDeploymentSetting const PCDeploymentSettingInstallFolder;
extern PCDeploymentSetting const PCDeploymentSettingLauncher;              // YES or NO
extern PCDeploymentSetting const PCDeploymentSettingIncludeGNUstep;        // YES or NO
extern PCDeploymentSetting const PCDeploymentSettingCategories;
extern PCDeploymentSetting const PCDeploymentSettingIcon;
extern PCDeploymentSetting const PCDeploymentSettingIncludeLibraries;      // YES or NO
extern PCDeploymentSetting const PCDeploymentSettingLibraryFolders;
extern PCDeploymentSetting const PCDeploymentSettingFileName;
/* macOS only, not in the form: the scheme and configuration Archive uses,
 * zip or dmg, and signing and notarizing. */
extern PCDeploymentSetting const PCDeploymentSettingScheme;
extern PCDeploymentSetting const PCDeploymentSettingMacArchiveFormat;
extern PCDeploymentSetting const PCDeploymentSettingSigningIdentity;
extern PCDeploymentSetting const PCDeploymentSettingNotaryProfile;

#endif
