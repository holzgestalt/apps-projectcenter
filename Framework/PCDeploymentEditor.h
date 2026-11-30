/*
 PCDeploymentEditor.h

 The Deployment tab of the Xcode project editor: for the selected target,
 its architectures (a Mac target) or the distributions Archive packages it
 for (a Linux target), and the settings of each.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import <AppKit/AppKit.h>
#import "PCDeploymentTypes.h"

@class PCProject;
@class PCXcodeTarget;
@class PCDeployment;

/* The views are in the Deployment tab of ProjectEditor.xib. The settings
 * form of the selected deployment is made in code from the sections of
 * its PCPackageKind, as the fields depend on the kind. Every
 * change is saved at once as a build setting of the target (see
 * PCDeployment.h), and the owner (the project editor) is asked to -reload,
 * which gives the target back with -setTarget:. */
@interface PCDeploymentEditor : NSObject
{
  PCProject           *project;     // not retained
  id                  owner;       // not retained
  NSMutableArray      *formRows;    // label, followed by its rule or controls
  PCXcodeTarget       *target;      // or nil
  NSMutableArray      *deployments; // PCDeployment each
  NSMutableDictionary *controls;    // PCDeploymentSetting -> control of the form
  NSView              *form;        // the form scroll view's document
  NSButton            *makeToolchainButton; // next to Toolchain, in the form

  IBOutlet NSTableView   *platformsTable;
  IBOutlet NSPopUpButton *addButton;
  IBOutlet NSButton      *removeButton;
  IBOutlet NSScrollView  *formScroll;
  IBOutlet NSTextField   *statusField;
}

- (void)setProject:(PCProject *)aProject;
- (void)setOwner:(id)anOwner;
/* The target whose deployment is shown; nil for none (the project row). */
- (void)setTarget:(PCXcodeTarget *)aTarget;
- (PCXcodeTarget *)target;
/* Reads the target's deployment again. */
- (void)reload;
- (NSArray *)deployments;
- (NSInteger)selectedIndex;
- (void)selectIndex:(NSInteger)index;
/* The form's controls by PCDeploymentSetting, for the selected deployment. */
- (NSDictionary *)controls;

/* Edits, saved at once; nil, empty or the default removes the setting. */
- (BOOL)setValue:(NSString *)value forSetting:(PCDeploymentSetting)setting ofDeploymentAtIndex:(NSUInteger)index;
- (void)addPlatformOfFormat:(PCPackageFormat)format;
- (void)removePlatformAtIndex:(NSUInteger)index;

/* Make Toolchain..., next to the Toolchain field: makes the selected
 * platform's cross toolchain with the project's builder. */
- (IBAction)makeToolchain:(id)sender;
- (NSButton *)makeToolchainButton;

- (IBAction)addPlatform:(id)sender;
- (IBAction)removePlatform:(id)sender;

@end
