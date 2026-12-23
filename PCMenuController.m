/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2001 Free Software Foundation

 This file is part of GNUstep.

 This application is free software; you can redistribute it and/or
 modify it under the terms of the GNU General Public
 License as published by the Free Software Foundation; either
 version 2 of the License, or (at your option) any later version.

 This application is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 Library General Public License for more details.

 You should have received a copy of the GNU General Public
 License along with this library; if not, write to the Free
 Software Foundation, Inc., 31 Milk Street #960789 Boston, MA 02196 USA.
 */
#import <ProjectCenter/PCLogController.h>
#import <ProjectCenter/ProjectCenter.h>

#import <Protocols/CodeEditor.h>

#import "PCAppController.h"
#import "PCMenuController.h"
#import "PCInfoController.h"
#import "PCPrefController.h"
#import <ProjectCenter/PCConvertController.h>
#import "Framework/PCToolchainWindowController.h"
#import "Framework/PCThemesWindowController.h"
#import "Framework/PCXcodeProject.h"

@implementation PCMenuController

- (id)init
{
  if ((self = [super init]))
  {
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(editorDidBecomeActive:)
     name:PCEditorDidBecomeActiveNotification
     object:nil];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(editorDidResignActive:)
     name:PCEditorDidResignActiveNotification
     object:nil];

    editorIsActive = NO;
  }

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog(@"PCMenuController: dealloc");
#endif
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  RELEASE(convertController);

  [super dealloc];
}

- (void)setAppController:(id)anObject
{
  appController = anObject;
}

- (void)setProjectManager:(id)anObject
{
  projectManager = anObject;
}

//============================================================================
//==== Menu stuff
//============================================================================

#ifndef GNUSTEP
- (void)moveApplicationMenuItems
{
  NSMenu *mainMenu = [NSApp mainMenu];
  NSArray *items = [[[mainMenu itemArray] copy] autorelease];
  NSMenu *applicationMenu = [[items firstObject] submenu];

  if (applicationMenu == nil)
  {
    return;
  }

  /* The shared XIB puts Hide and Quit in the GNUstep main menu. Cocoa
   * displays the first submenu as the application menu. */
  for (NSMenuItem *item in items)
  {
    SEL action = [item action];
    NSString *title;

    if (action == @selector(hide:))
    {
      title = NSLocalizedString(@"Hide ProjectCenter", @"Application menu");
    }
    else if (action == @selector(terminate:))
    {
      title = NSLocalizedString(@"Quit ProjectCenter", @"Application menu");
    }
    else
    {
      continue;
    }

    [mainMenu removeItem:item];
    [item setTitle:title];
    [item setTarget:NSApp];
    [applicationMenu addItem:[NSMenuItem separatorItem]];
    [applicationMenu addItem:item];
  }
}
#endif

// Edit

- (void)findInProject:(id)sender
{
  PCProjectWindow *window = [[projectManager rootActiveProject] projectWindow];
  [window makeKeyAndOrderFront:self];
  [window showSearchNavigator];
}

- (void)revealInProjectNavigator:(id)sender
{
  [[[projectManager rootActiveProject] projectWindow] revealInProjectNavigator];
}

- (void)addConvertMenu
{
  NSMenu     *edit = [[[NSApp mainMenu] itemWithTitle:@"Edit"] submenu];
  NSMenu     *convert;
  NSMenuItem *item;
  NSInteger  index;

  if (edit == nil || [edit itemWithTitle:@"Convert"] != nil)
  {
    return;
  }
  /* As in Xcode, where Edit → Convert → To String Catalogs... moves strings
   * files to the current format. */
  convert = [[[NSMenu alloc] initWithTitle:@"Convert"] autorelease];
  item = [convert addItemWithTitle:@"To XIB..." action:@selector(convertToXIB:) keyEquivalent:@""];
  [item setTarget:self];
  item = [[[NSMenuItem alloc] initWithTitle:@"Convert" action:NULL keyEquivalent:@""] autorelease];
  [item setSubmenu:convert];
  index = [edit indexOfItemWithTitle:@"Find"];
  if (index < 0)
  {
    [edit addItem:item];
  }
  else
  {
    [edit insertItem:item atIndex:index];
  }
}

- (void)convertToXIB:(id)sender
{
  PCProject *project = [projectManager rootActiveProject];

  if (project == nil)
  {
    return;
  }
  if (convertController == nil)
  {
    convertController = [[PCConvertController alloc] init];
  }
  [convertController convertInterfacesOfProject:project];
}

// Info
- (void)showToolchains:(id)sender
{
  [[PCToolchainWindowController sharedController] showToolchainsAtPath:nil];
}

- (void)showThemes:(id)sender
{
  [[PCThemesWindowController sharedController] showThemesForToolchainAtPath:nil];
}

- (void)showPrefWindow:(id)sender
{
  [[appController prefController] showPanel:sender];
}

- (void)showInfoPanel:(id)sender
{
  [[appController infoController] showInfoWindow:sender];
}

- (void)showEditorPanel:(id)sender
{
  [[[projectManager rootActiveProject] projectWindow] showProjectEditor:self];
}

- (void)showLogPanel:(id)sender
{
  [[appController logController] showPanel];
}

// Project
- (void)projectOpen:(id)sender
{
  [projectManager openProject];
}

- (void)projectNew:(id)sender
{
  [projectManager newProject: sender];
}

- (void)projectSave:(id)sender
{
  [projectManager saveProject];
}

- (void)projectAddFiles:(id)sender
{
  [projectManager addProjectFiles];
}

- (void)projectSaveFiles:(id)sender
{
  [projectManager saveProjectFiles];
}

- (void)projectRemoveFiles:(id)sender
{
  [projectManager removeProjectFiles];
}

- (void)projectClose:(id)sender
{
  [projectManager closeProject];
}

// Subproject
- (void)subprojectNew:(id)sender
{
  [projectManager openNewSubprojectPanel];
}

- (void)subprojectAdd:(id)sender
{
  [projectManager addSubproject];
}

// File
- (void)fileOpen:(id)sender
{
  [projectManager openFile];
}

- (void)fileNew:(id)sender
{
  [projectManager newFile];
}

- (void)fileSave:(id)sender
{
  [projectManager saveFile];
}

- (void)fileSaveAs:(id)sender
{
  [projectManager saveFileAs];
}

- (void)fileSaveTo:(id)sender
{
  [projectManager saveFileTo];
}

- (void)fileRevertToSaved:(id)sender
{
  [projectManager revertFileToSaved];
}

- (void)fileClose:(id)sender
{
  [projectManager closeFile];
}

- (void)fileOpenQuickly:(id)sender
{
  PCRunAlert(@"PCMenuController: Sorry!",
                  @"This feature is not finished yet",
                  @"OK",nil,nil);
}

- (void)fileRename:(id)sender
{
  // Show Inspector panel with "File Attributes" section
  [projectManager renameFile];

  /*  PCRunAlert(@"PCMenuController: Sorry!",
   @"This feature is not finished yet",
   @"OK",nil,nil);*/
}

- (void)fileNewUntitled:(id)sender
{
  PCRunAlert(@"PCMenuController: Sorry!",
                  @"This feature is not finished yet",
                  @"OK",nil,nil);
}

// Tools
- (void)toggleToolbar:(id)sender
{
  [[[projectManager rootActiveProject] projectWindow] toggleToolbar];

  if ([[sender title] isEqualToString:@"Hide Tool Bar"])
  {
    [sender setTitle:@"Show Tool Bar"];
  }
  else
  {
    [sender setTitle:@"Hide Tool Bar"];
  }
}

- (void)showInspector:(id)sender
{
  [projectManager showProjectInspector:self];
}

// Build Panel
- (void)showBuildPanel:(id)sender
{
  [[[projectManager rootActiveProject] projectWindow] showProjectBuild:self];
}

- (void)executeBuild:(id)sender
{
  [self showBuildPanel:self];
  [[[projectManager rootActiveProject] projectBuilder] performStartBuild];
}

- (void)stopBuild:(id)sender
{
  [[[projectManager rootActiveProject] projectBuilder] performStopBuild];
}

- (void)startClean:(id)sender
{
  [self showBuildPanel:self];
  [[[projectManager rootActiveProject] projectBuilder] performStartClean];
}

/* Both the Cocoa and GNUstep main menus get the Product menu. */
- (void)addProductMenu {
	NSMenu *mainMenu = [NSApp mainMenu];
	if (mainMenu == nil || [mainMenu itemWithTitle:@"Product"]) return;

	NSMenu *product = [[[NSMenu alloc] initWithTitle:@"Product"] autorelease];
	NSMenu *tools = [[mainMenu itemWithTitle:@"Tools"] submenu];
	NSMenu *projectBuild = [[tools itemWithTitle:@"Project Build"] submenu];
	for (NSString *title in @[@"Build", @"Clean"]) {
		NSMenuItem *command = [projectBuild itemWithTitle:title];
		if (command == nil) continue;

		[command retain];
		[projectBuild removeItem:command];
		[product addItem:command];
		[command release];
	}
	NSMenuItem *archive = [product addItemWithTitle:@"Archive" action:@selector(startArchive:) keyEquivalent:@""];
	[archive setTarget:self];
	NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:@"Product" action:NULL keyEquivalent:@""] autorelease];
	[item setSubmenu:product];
	NSInteger index = [mainMenu indexOfItemWithTitle:@"Tools"];
	[mainMenu insertItem:item atIndex:index < 0 ? [mainMenu numberOfItems] : index];
}

- (void)startArchive:(id)sender
{
  [self showBuildPanel:self];
  [[[projectManager rootActiveProject] projectBuilder] performStartArchive];
}

// Loaded Files
- (void)showLoadedFilesPanel:(id)sender
{
  [projectManager showProjectLoadedFiles:self];
}

- (void)loadedFilesSortByTime:(id)sender
{
  [[[projectManager rootActiveProject] projectLoadedFiles] setSortByTime];
}

- (void)loadedFilesSortByName:(id)sender
{
  [[[projectManager rootActiveProject] projectLoadedFiles] setSortByName];
}

- (void)loadedFilesNextFile:(id)sender
{
  [[[projectManager rootActiveProject] projectLoadedFiles] selectNextFile];
}

- (void)loadedFilesPreviousFile:(id)sender
{
  [[[projectManager rootActiveProject] projectLoadedFiles] selectPreviousFile];
}

// Launch Panel
- (void)showLaunchPanel:(id)sender
{
  [[[projectManager rootActiveProject] projectWindow] showProjectLaunch:self];
}

- (void)runTarget:(id)sender
{
  [self showLaunchPanel:self];
  [[[projectManager rootActiveProject] projectLauncher] performRun];
}

- (void)debugTarget:(id)sender
{
  [self showLaunchPanel:self];
  [[[projectManager rootActiveProject] projectLauncher] performDebug];
}

//============================================================================
//==== Delegate stuff
//============================================================================

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem
{
  NSString         *menuTitle = [[menuItem menu] title];
  PCProject        *aProject = [projectManager activeProject];
  PCProjectEditor  *projectEditor = [aProject projectEditor];
  PCProjectBrowser *projectBrowser = [aProject projectBrowser];

	SEL action = [menuItem action];
  if (action == @selector(runTarget:) || action == @selector(debugTarget:))
  {
    PCProject *root = [projectManager rootActiveProject];
    return [root isExecutable] && [PCXcodeProject canRunProject:[root projectDict]]
      && (action == @selector(runTarget:) || [[root projectLauncher] canDebug]);
  }
	if (action == @selector(executeBuild:) || action == @selector(startClean:) || action == @selector(startArchive:)) {
		PCProject *rootProject = [projectManager rootActiveProject];
		PCProjectBuilder *builder = [rootProject projectBuilder];
		return builder != nil && ![builder isBuilding] && ![builder isCleaning]
			&& (action != @selector(startArchive:) || [[rootProject projectDict] objectForKey:@"XCODE_PROJECT_PATH"] != nil);
	}

  if (action == @selector(convertToXIB:) || action == @selector(findInProject:))
  {
    return [projectManager rootActiveProject] != nil;
  }

  if (action == @selector(revealInProjectNavigator:))
    return [[[projectManager rootActiveProject] projectWindow] canRevealInProjectNavigator];

  if ([[aProject projectDict] objectForKey:@"XCODE_PROJECT_PATH"])
  {
    NSString *title = [menuItem title];
    if ([menuTitle isEqual:@"Project"] &&
        [@[@"Save", @"Add Files...", @"Remove Files...", @"New Subproject...", @"Add Subproject..."] containsObject:title])
      return NO;
    if ([menuTitle isEqual:@"File"] && [@[@"New in Project", @"Rename"] containsObject:title])
      return NO;
  }

  if ([[projectManager loadedProjects] count] == 0)
  {
    // Project related menu items
    if ([menuTitle isEqualToString: @"Project"])
    {
      if ([[menuItem title] isEqualToString:@"Save"]) return NO;
      if ([[menuItem title] isEqualToString:@"Add Files..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Save Files..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Remove Files..."]) return NO;
      if ([[menuItem title] isEqualToString:@"New Subproject..."])
        return NO;
      if ([[menuItem title] isEqualToString:@"Add Subproject..."])
        return NO;
      if ([[menuItem title] isEqualToString:@"Close"]) return NO;
    }

    // File related menu items
    if ([menuTitle isEqualToString: @"File"] && !editorIsActive)
    {
      if ([[menuItem title] isEqualToString:@"New in Project"]) return NO;
      if ([[menuItem title] isEqualToString:@"Save"]) return NO;
      if ([[menuItem title] isEqualToString:@"Save As..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Save To..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Revert to Saved"]) return NO;
      if ([[menuItem title] isEqualToString:@"Close"]) return NO;
      if ([[menuItem title] isEqualToString:@"Open Quickly..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Rename"]) return NO;
      if ([[menuItem title] isEqualToString:@"New Untitled"]) return NO;
    }

    // Tools menu items
    if ([menuTitle isEqualToString: @"Tools"])
    {
      if ([[menuItem title] isEqualToString:@"Inspector..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Hide Tool Bar"]) return NO;
      if ([[menuItem title] isEqualToString:@"Show Tool Bar"]) return NO;
    }
    if ([menuTitle isEqualToString: @"Project Build"])
    {
      if ([[menuItem title] isEqualToString:@"Show Panel..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Stop Build"]) return NO;
      if ([[menuItem title] isEqualToString:@"Next Error"]) return NO;
      if ([[menuItem title] isEqualToString:@"Previous Error"]) return NO;
    }
    if ([menuTitle isEqualToString: @"Project Find"])
    {
      if ([[menuItem title] isEqualToString:@"Show Panel..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Find Preferences"]) return NO;
      if ([[menuItem title] isEqualToString:@"Find Definitions"]) return NO;
      if ([[menuItem title] isEqualToString:@"Find Text"]) return NO;
      if ([[menuItem title] isEqualToString:@"Find Regular Expr"]) return NO;
      if ([[menuItem title] isEqualToString:@"Next match"]) return NO;
      if ([[menuItem title] isEqualToString:@"Previous match"]) return NO;
    }
    if ([menuTitle isEqualToString: @"Loaded Files"])
    {
      if ([[menuItem title] isEqualToString:@"Show Panel..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Sort by Time Viewed"]) return NO;
      if ([[menuItem title] isEqualToString:@"Sort by Name"]) return NO;
      if ([[menuItem title] isEqualToString:@"Next File"]) return NO;
      if ([[menuItem title] isEqualToString:@"Previous File"]) return NO;
    }
    if ([menuTitle isEqualToString: @"Launcher"])
    {
      if ([[menuItem title] isEqualToString:@"Show Panel..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Run"]) return NO;
      if ([[menuItem title] isEqualToString:@"Debug"]) return NO;
    }
    if ([menuTitle isEqualToString: @"Indexer"])
    {
      if ([[menuItem title] isEqualToString:@"Show Panel..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Purge Indices"]) return NO;
      if ([[menuItem title] isEqualToString:@"Index Subproject"]) return NO;
      if ([[menuItem title] isEqualToString:@"Index File"]) return NO;
    }
    return YES;
  }

  // Project related menu items
  if ([menuTitle isEqualToString: @"Project"]
      && [projectBrowser nameOfSelectedFile] == nil
      && [projectBrowser selectedFiles] == nil)
  {
    if ([[menuItem title] isEqualToString:@"Remove Files..."]) return NO;
  }
  if ([menuTitle isEqualToString: @"Project"]
      && [[projectEditor allEditors] count] == 0)
  {
    if ([[menuItem title] isEqualToString:@"Save Files..."]) return NO;
  }
  if ([menuTitle isEqualToString: @"Project"]
      && [projectBrowser nameOfSelectedCategory] == nil)
  {
    if ([[menuItem title] isEqualToString:@"Add Subproject..."]) return NO;
    if ([[menuItem title] isEqualToString:@"Add Files..."]) return NO;
  }
  if ([menuTitle isEqualToString: @"Project"]
      && [[projectBrowser nameOfSelectedCategory]
          isEqualToString:@"Subprojects"])
  {
    if ([[menuItem title] isEqualToString:@"Add Files..."]) return NO;
  }
  if ([menuTitle isEqualToString: @"Project"]
      && ![[projectBrowser nameOfSelectedRootCategory] isEqualToString:@"Subprojects"])
  {
    if ([[menuItem title] isEqualToString:@"Add Subproject..."]) return NO;
  }

  // File related menu items
  if (([menuTitle isEqualToString: @"File"]))
  {
    if (!editorIsActive)
    {
      if ([[menuItem title] isEqualToString:@"Save"]) return NO;
      if ([[menuItem title] isEqualToString:@"Save As..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Save To..."]) return NO;
      if ([[menuItem title] isEqualToString:@"Revert to Saved"]) return NO;
      if ([[menuItem title] isEqualToString:@"Close"]) return NO;
    }
  }
  if ([projectBrowser nameOfSelectedFile] == nil)
  {
    if ([[menuItem title] isEqualToString:@"Rename"]) return NO;
  }

  // Toolbar
  if ([[menuItem title] isEqualToString:@"Hide Tool Bar"]
      && ![[[projectManager activeProject] projectWindow] isToolbarVisible])
  {
    [menuItem setTitle:@"Show Tool Bar"];
  }
  if ([[menuItem title] isEqualToString:@"Show Tool Bar"]
      && [[[projectManager activeProject] projectWindow] isToolbarVisible])
  {
    [menuItem setTitle:@"Hide Tool Bar"];
  }

  // Project Build related
  if (([menuTitle isEqualToString: @"Project Build"]))
  {
    if ([[[projectManager activeProject] projectBuilder] isBuilding]
        || [[[projectManager activeProject] projectBuilder] isCleaning])
    {
      if ([[menuItem title] isEqualToString:@"Next error"]) return NO;
      if ([[menuItem title] isEqualToString:@"Previous error"]) return NO;
    }
    else
    {
      if ([[menuItem title] isEqualToString:@"Stop Build"]) return NO;
    }
  }

  // Project Launcher related
  if (([menuTitle isEqualToString: @"Launcher"]))
  {
    if ([[[projectManager activeProject] projectLauncher] isRunning]
        || [[[projectManager activeProject] projectLauncher] isDebugging])
    {
      if ([[menuItem title] isEqualToString:@"Run"]) return NO;
      if ([[menuItem title] isEqualToString:@"Debug"]) return NO;
    }
  }

  // Loaded Files related
  if (([menuTitle isEqualToString: @"Loaded Files"]))
  {
    if ([[[aProject projectLoadedFiles] editedFilesRep] count] <= 0)
    {
      if ([[menuItem title] isEqualToString:@"Sort by Time Viewed"])
        return NO;
      if ([[menuItem title] isEqualToString:@"Sort by Name"]) return NO;
      if ([[menuItem title] isEqualToString:@"Next File"]) return NO;
      if ([[menuItem title] isEqualToString:@"Previous File"]) return NO;
    }
  }

  return YES;
}

- (void)editorDidResignActive:(NSNotification *)aNotif
{
  editorIsActive = NO;
}

- (void)editorDidBecomeActive:(NSNotification *)aNotif
{
  editorIsActive = YES;
}

@end

