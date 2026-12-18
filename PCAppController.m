/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2001-2021 Free Software Foundation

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
#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCAuxiliaryWindow.h>

#import "PCAppController.h"
#import "PCMenuController.h"
#import "PCInfoController.h"
#import "PCPrefController.h"

#import "Modules/Preferences/Build/PCBuildPrefs.h"
#import "Modules/Preferences/Saving/PCSavingPrefs.h"
#import "Modules/Preferences/Misc/PCMiscPrefs.h"

#import <ProjectCenter/ProjectCenter.h>

static BOOL UsesWindowsMenuStyle(void)
{
#ifdef GNUSTEP
  return NSInterfaceStyleForKey(@"NSMenuInterfaceStyle", nil) == NSWindows95InterfaceStyle;
#else
  return NO;
#endif
}

static BOOL
PCDirectoryContainsProjectWrapper(NSFileManager *fm, NSString *path)
{
  NSArray      *contents = [fm contentsOfDirectoryAtPath:path error:NULL];
  NSEnumerator *enumerator = [contents objectEnumerator];
  NSString     *name;
  BOOL          isDir = NO;

  while ((name = [enumerator nextObject]) != nil)
  {
    if ([[name pathExtension] isEqualToString:@"pcproj"]
        && [fm fileExistsAtPath:[path stringByAppendingPathComponent:name]
                    isDirectory:&isDir]
        && isDir)
    {
      return YES;
    }
  }

  return NO;
}

static BOOL
PCIsProjectPath(NSFileManager *fm, NSString *path)
{
  NSString *extension = [path pathExtension];
  if ([extension isEqualToString:@"pcproj"] || [extension isEqualToString:@"xcodeproj"]
      || [extension isEqualToString:@"project"] || [[path lastPathComponent] isEqualToString:@"project.pbxproj"])
    return YES;

  BOOL isDirectory = NO;
  BOOL projectIsDirectory = NO;
  return [fm fileExistsAtPath:path isDirectory:&isDirectory] && isDirectory
    && (([fm fileExistsAtPath:[path stringByAppendingPathComponent:@"PC.project"] isDirectory:&projectIsDirectory]
         && !projectIsDirectory) || PCDirectoryContainsProjectWrapper(fm, path));
}

/* A standard AppKit window so each theme supplies its own controls. */
@interface PCRecentProjectsController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>
{
  PCProjectManager *manager; // owned by the application controller
  NSArray *recentURLs;
  NSTableView *table;
  NSButton *openButton;
}
- (id)initWithProjectManager:(PCProjectManager *)projectManager;
- (void)openRecent:(id)sender;
- (void)browse:(id)sender;
- (void)newProject:(id)sender;
- (void)activeProjectChanged:(NSNotification *)notification;
@end

@implementation PCRecentProjectsController

- (id)initWithProjectManager:(PCProjectManager *)projectManager
{
  NSWindow *window = [[PCAuxiliaryWindow alloc] initWithContentRect:NSMakeRect(0, 0, 620, 340)
                                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
    backing:NSBackingStoreBuffered defer:NO];
  self = [super initWithWindow:window];
  RELEASE(window);
  if (!self)
    return nil;

  manager = projectManager;
  [window setTitle:NSLocalizedString(@"Open a Project", @"ProjectCenter startup window")];
  [window setReleasedWhenClosed:NO];
  [window setRestorable:NO];
  [window setContentMinSize:NSMakeSize(470, 240)];

  NSMutableArray *available = [NSMutableArray array];
  NSString *sample = [[NSHomeDirectory() stringByAppendingPathComponent:@"PCExample"] stringByStandardizingPath];
  NSFileManager *files = [NSFileManager defaultManager];
  for (NSURL *url in [[NSDocumentController sharedDocumentController] recentDocumentURLs])
  {
    NSString *path = [[url path] stringByStandardizingPath];
    if ([url isFileURL] && [path length] && ![path isEqualToString:sample] && [files fileExistsAtPath:path]
        && PCIsProjectPath(files, path))
      [available addObject:url];
  }
  recentURLs = [available copy];

  NSView *content = [window contentView];
  NSTextField *heading = [[[NSTextField alloc] initWithFrame:NSMakeRect(20, 294, 580, 26)] autorelease];
  [heading setEditable:NO];
  [heading setSelectable:NO];
  [heading setBezeled:NO];
  [heading setBordered:NO];
  [heading setDrawsBackground:NO];
  [heading setFont:[NSFont boldSystemFontOfSize:[NSFont systemFontSize] + 2]];
  [heading setStringValue:[recentURLs count]
    ? NSLocalizedString(@"Recent Projects", @"Startup window recent list")
    : NSLocalizedString(@"No recent projects. Browse to open one.", @"Startup window empty state")];
  [heading setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [content addSubview:heading];

  NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(20, 64, 580, 222)] autorelease];
  [scroll setHasVerticalScroller:YES];
  [scroll setAutohidesScrollers:YES];
  [scroll setBorderType:NSBezelBorder];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  table = [[[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
  NSArray *identifiers = @[@"name", @"location"];
  NSArray *titles = @[NSLocalizedString(@"Project", @"Recent project name column"),
                      NSLocalizedString(@"Location", @"Recent project location column")];
  for (NSUInteger i = 0; i < [identifiers count]; i++)
  {
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:[identifiers objectAtIndex:i]] autorelease];
    [[column headerCell] setStringValue:[titles objectAtIndex:i]];
    [column setWidth:i == 0 ? 180 : 370];
    [column setEditable:NO];
    [table addTableColumn:column];
  }
  [table setColumnAutoresizingStyle:NSTableViewLastColumnOnlyAutoresizingStyle];
  [table setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [table setDataSource:self];
  [table setDelegate:self];
  [table setTarget:self];
  [table setDoubleAction:@selector(openRecent:)];
  [scroll setDocumentView:table];
  [content addSubview:scroll];

  NSArray *buttonTitles = @[NSLocalizedString(@"New Project…", @"Startup window action"),
                            NSLocalizedString(@"Browse…", @"Startup window action"),
                            NSLocalizedString(@"Open", @"Open the selected recent project")];
  SEL actions[] = { @selector(newProject:), @selector(browse:), @selector(openRecent:) };
  CGFloat positions[] = { 20, 362, 490 };
  for (NSUInteger i = 0; i < [buttonTitles count]; i++)
  {
    NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(positions[i], 18, 110, 30)] autorelease];
    [button setTitle:[buttonTitles objectAtIndex:i]];
    [button setTarget:self];
    [button setAction:actions[i]];
    [button setAutoresizingMask:i == 0 ? NSViewMaxXMargin : NSViewMinXMargin];
    [content addSubview:button];
    if (i == 2)
      openButton = button;
  }
  [openButton setEnabled:[recentURLs count] != 0];
  if ([recentURLs count])
  {
    [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [window setDefaultButtonCell:[openButton cell]];
  }
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(activeProjectChanged:)
    name:PCActiveProjectDidChangeNotification object:nil];
  [window center];
  return self;
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [table setDelegate:nil];
  [table setDataSource:nil];
  RELEASE(recentURLs);
  [super dealloc];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)sender
{
  return [recentURLs count];
}

- (id)tableView:(NSTableView *)sender objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  NSString *path = [[recentURLs objectAtIndex:row] path];
  return [[column identifier] isEqualToString:@"name"] ? [path lastPathComponent] : path;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
  [openButton setEnabled:[table selectedRow] >= 0];
}

- (void)activeProjectChanged:(NSNotification *)notification
{
  if ([manager activeProject])
    [[self window] orderOut:nil];
}

- (void)openRecent:(id)sender
{
  NSInteger row = [table selectedRow];
  if (row >= 0 && (NSUInteger)row < [recentURLs count]
      && [manager openProjectAt:[[recentURLs objectAtIndex:row] path] makeActive:YES])
    [[self window] orderOut:nil];
}

- (void)browse:(id)sender
{
  [manager openProject];
}

- (void)newProject:(id)sender
{
  [manager newProject:sender];
}

@end

@interface PCAppController (RecentProjects)
- (void)showRecentProjectsIfNeeded;
@end

@implementation PCAppController

//============================================================================
//==== Intialization & deallocation
//============================================================================

+ (void)initialize
{
}

- (id)init
{
  if ((self = [super init]))
  {
    infoController = [[PCInfoController alloc] init];
    // Temporary workaround to initialize defaults values
    prefController = [PCPrefController sharedPCPreferences];
    logController  = [PCLogController sharedLogController];

    // It's our entry point to Framework
    projectManager = [[PCProjectManager alloc] init];
    [projectManager setDelegate:self];
    [projectManager setPrefController:prefController];
  }

  return self;
}

- (void)dealloc
{
  RELEASE(recentProjectsController);
  RELEASE(infoController);
  RELEASE(projectManager);
  [super dealloc];
}

- (void)awakeFromNib
{
  [menuController setAppController:self];
  [menuController setProjectManager:projectManager];
}

//============================================================================
//==== Accessory methods
//============================================================================

- (PCProjectManager *)projectManager
{
  return projectManager;
}

- (PCMenuController *)menuController
{
  return menuController;
}

- (PCInfoController *)infoController
{
  return infoController;
}

- (PCPrefController *)prefController
{
  return prefController;
}

- (PCLogController *)logController
{
  return logController;
}

//============================================================================
//==== Misc...
//============================================================================

- (BOOL)application:(NSApplication *)application openFile:(NSString *)fileName
{
  NSFileManager *fm = [NSFileManager defaultManager];

  [NSApp activateIgnoringOtherApps:YES];

  fileName = [fileName stringByExpandingTildeInPath];
  if (![fileName isAbsolutePath])
  {
    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    fileName = [cwd stringByAppendingPathComponent: fileName];
  }
  fileName = [fileName stringByStandardizingPath];

  if (PCIsProjectPath(fm, fileName))
  {
    return ([projectManager openProjectAt: fileName makeActive: YES] != nil);
  }
  else
  {
    [projectManager openFileAtPath:fileName];
  }

  return YES;
}

- (void)applicationWillFinishLaunching:(NSNotification *)notification
{
#ifndef GNUSTEP
  [menuController moveApplicationMenuItems];
#endif
  [menuController addConvertMenu];
	[menuController addProductMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
  if ([prefController boolForKey:DisplayLog])
  {
    [logController showPanel];
  }

  [logController
   logMessage:NSLocalizedString(@"Loading additional subsystems...", @"When loaded additional bundles") withTag:INFO sender:self];

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCAppDidInitNotification
   object:nil];

  // Restoration and startup open requests get the first chance to load a project.
  [self performSelector:@selector(showRecentProjectsIfNeeded) withObject:nil afterDelay:0];
}

- (BOOL)applicationShouldOpenUntitledFile:(NSApplication *)application
{
  return NO;
}

- (void)showRecentProjectsIfNeeded
{
  if ([[projectManager loadedProjects] count] != 0 || recentProjectsController)
    return;

  recentProjectsController = [[PCRecentProjectsController alloc] initWithProjectManager:projectManager];
  [recentProjectsController showWindow:self];
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(id)sender
{
  NSApplicationTerminateReply quit = NSTerminateNow;

  if ([prefController boolForKey:PromptOnQuit] &&
      !UsesWindowsMenuStyle())
  {
    if (PCRunAlert(@"Quit",
                        @"Do you really want to quit ProjectCenter?",
                        @"Cancel", @"Quit", nil) != NSAlertSecondButtonReturn)
    {
      return NSTerminateCancel;
    }

  }

  // Save projects unconditionally if preferences tells that
  if ([prefController boolForKey:SaveOnQuit])
  {
    if(![projectManager saveAllProjects])
      quit = NSTerminateCancel;
  }

  // Close ProjectManager (projects, editors, etc.)
  if ((quit == NSTerminateCancel) || ([projectManager close] == NO))
  {
    return NSTerminateCancel;
  }

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCAppWillTerminateNotification
   object:nil];

  return NSTerminateNow;
}

// The windows' restorable state only holds property list objects.
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app
{
  return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
  NSFileManager *fm;
  PCFileManager *pcfm;
  NSString      *rootBuildDir;
  NSArray       *rootBuildDirList;
  NSEnumerator  *enumerator;
  NSString      *buildItem;

#ifdef DEBUG
  NSLog(@"--- Application WILL terminate");
#endif

  if ([prefController boolForKey:DeleteCacheWhenQuitting])
  {
    fm = [NSFileManager defaultManager];
    pcfm = [PCFileManager defaultManager];

    rootBuildDir = [prefController stringForKey:RootBuildDirectory];
    rootBuildDirList = [fm contentsOfDirectoryAtPath:rootBuildDir error:NULL];

    enumerator = [rootBuildDirList objectEnumerator];
    while ((buildItem = [enumerator nextObject]))
    {
      if([[buildItem pathExtension] isEqualToString:@"build"])
      {
        NSLog(@"Remove build directory %@/%@",
              rootBuildDir, buildItem);
        [pcfm removeFile:buildItem
           fromDirectory:rootBuildDir removeDirsIfEmpty:YES];
      }
    }

  }

  DESTROY(recentProjectsController);
  RELEASE(infoController);
  RELEASE(prefController);
  RELEASE(logController);
  RELEASE(menuController);
  RELEASE(projectManager);

#ifdef DEBUG
  NSLog (@"--- Application WILL terminate.END");
#endif
}

@end
