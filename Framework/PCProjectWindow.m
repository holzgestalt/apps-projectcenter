/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2023 Free Software Foundation

 Authors: Philippe C.D. Robert
 Serg Stoyan
 Riccardo Mottola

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

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCButton.h>

#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>

#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCProjectBuilder.h>
#import <ProjectCenter/PCProjectLauncher.h>
#import <ProjectCenter/PCProjectLoadedFiles.h>
#import <ProjectCenter/PCProjectInspector.h>
#import "PCNavigators.h"
#import "PCFileInspector.h"
#import "PCContainerView.h"
#import "PCInterfaceEditor.h"
#import "PCXcodeProject.h"
#import "PCXcodeProjectEditor.h"

#import <Protocols/Preferences.h>
#import <Protocols/CodeEditorView.h>
#import <ProjectCenter/PCLogController.h>

#import "Modules/Preferences/Misc/PCMiscPrefs.h"


#import <math.h>
#import "PCToolchain.h"
#import "PCToolchainWindowController.h"
#import "PCSchemeWindowController.h"

/* Window restoration: a project window that is open when ProjectCenter quits
 * reopens its project at the next launch, with the file that was shown in the
 * editor and the files open in editor windows. The project itself keeps the
 * window's frame, split views and panels (PCWindows). */
#ifdef GNUSTEP
#import <AppKit/NSWindowRestoration.h>

/* These Cocoa APIs are optional in the installed GNUstep AppKit. */
@interface NSWindow (PCOptionalRestoration)
- (void)setIdentifier:(NSString *)identifier;
- (void)setRestorationClass:(Class)restorationClass;
- (void)invalidateRestorableState;
@end

typedef GSWindowRestorationHandler PCWindowRestorationHandler;
#define PCCallRestorationHandler(handler, window, error) \
  CALL_BLOCK(handler, window, error)
#else
typedef void (^PCWindowRestorationHandler)(NSWindow *, NSError *);
#define PCCallRestorationHandler(handler, window, error) \
  handler(window, error)
#endif

static NSString * const PCRestorableProjectPathKey = @"PCProjectPath";
static NSString * const PCRestorableActiveFileKey = @"PCActiveFile";
static NSString * const PCRestorableWindowedFilesKey = @"PCWindowedFiles";

/* Cocoa only accepts a restoration class that conforms to the protocol at
 * run time, so the methods are in this category's implementation. */
@interface PCProjectWindow (Restoration) <NSWindowRestoration>
- (NSString *)_restorablePath;
@end

@interface PCProjectWindow (Layout)
- (void)_createToolbar;
- (void)_createNavigatorArea;
- (id<CodeEditor>)_editorInProjectPane;
- (void)_updateFileInspector;
- (void)_setBottomAreaVisible:(BOOL)visible;
- (void)_showInBottomArea:(NSView *)view;
- (void)resizeContentSubviews;
- (void)resizeHorizontalSubiewsWithOldSize:(NSSize)oldSize;
@end

// ============================================================================
// ==== Editor area
// ============================================================================

/* Keep the tab bar and editor in separate rows. Store the preferred tab height
 * so a hidden tab bar can expand again from its zero-height layout. */
@interface PCEditorAreaView : NSView
{
  NSLayoutConstraint *tabHeightConstraint; // owned by the view's constraints
  CGFloat tabBarHeight;
}
- (void)installEditor:(NSView *)editor tabBar:(NSView *)tabs;
- (void)updateEditorTabVisibility;
@end

@implementation PCEditorAreaView

- (void)installEditor:(NSView *)editor tabBar:(NSView *)tabs
{
  NSDictionary *views;

  [editor setTranslatesAutoresizingMaskIntoConstraints:NO];
  [self addSubview:editor];
  if (tabs)
  {
    tabBarHeight = NSHeight([tabs frame]);
    [tabs setTranslatesAutoresizingMaskIntoConstraints:NO];
    [self addSubview:tabs];
    views = [NSDictionary dictionaryWithObjectsAndKeys:editor, @"editor", tabs, @"tabs", nil];
    [self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|[tabs]|"
                                                                  options:0 metrics:nil views:views]];
    [self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|[tabs][editor]|"
                                                                  options:0 metrics:nil views:views]];
    tabHeightConstraint = [NSLayoutConstraint constraintWithItem:tabs attribute:NSLayoutAttributeHeight
          relatedBy:NSLayoutRelationEqual toItem:nil attribute:NSLayoutAttributeNotAnAttribute
          multiplier:1 constant:0];
    [self addConstraint:tabHeightConstraint];
    [self updateEditorTabVisibility];
  }
  else
  {
    views = [NSDictionary dictionaryWithObject:editor forKey:@"editor"];
    [self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"V:|[editor]|"
                                                                  options:0 metrics:nil views:views]];
  }
  [self addConstraints:[NSLayoutConstraint constraintsWithVisualFormat:@"H:|[editor]|"
                                                                options:0 metrics:nil views:views]];
}

- (void)updateEditorTabVisibility
{
  NSView *tabs = [tabHeightConstraint firstItem];
  [tabHeightConstraint setConstant:[tabs isHidden] ? 0 : tabBarHeight];
  [self setNeedsLayout:YES];
  [self setNeedsDisplay:YES];
}

@end

@implementation PCProjectWindow

// ============================================================================
// ==== Intialization & deallocation
// ============================================================================

- (void)_createCustomView
{
  customView = [[PCContainerView alloc] initWithFrame:NSMakeRect(0,0,562,252)];
  [customView setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];

  // The editor, or the project editor in its place
  [customView setContentView:[[project projectEditor] componentView]];

  /* Editor above, build/run output below. The bottom area joins the split
   * only while it is shown. */
  contentSplit = [[NSSplitView alloc] initWithFrame:NSMakeRect(0,0,562,252)];
  [contentSplit setVertical:NO];
  [contentSplit setDividerStyle:NSSplitViewDividerStyleThin];
  [contentSplit setDelegate:self];
  [contentSplit setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
  editorArea = [[PCEditorAreaView alloc] initWithFrame:[customView frame]];
  [editorArea setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [(PCEditorAreaView *)editorArea installEditor:customView
                                       tabBar:[[project projectLoadedFiles] tabBarView]];
  RELEASE(customView);
  [contentSplit addSubview:editorArea];
  RELEASE(editorArea);

  bottomView = [[PCContainerView alloc] initWithFrame:NSMakeRect(0,0,562,220)];
  bottomHeight = 220;

  [h_split addSubview:contentSplit];
  RELEASE(contentSplit);
  [self resizeHorizontalSubiewsWithOldSize:NSZeroSize];
}

// ============================================================================
// ==== Navigators
// ============================================================================

- (void)_createNavigatorArea
{
  NSRect frame = NSMakeRect(0, 0, 240, 400);
  NSArray *images = [NSArray arrayWithObjects:@"GSNavigatorProjectTemplate",
                     @"NSTouchBarSearchTemplate",
                     @"GSNavigatorBreakpointsTemplate", @"GSNavigatorDebugTemplate",
                     @"GSNavigatorIssuesTemplate", nil];
  NSArray *labels = [NSArray arrayWithObjects:@"Project", @"Search", @"Breakpoints", @"Debug",
                     @"Issues", nil];
  NSArray *views;
  NSInteger i;

  /* The sidebar: a visual effect view with the sidebar material, which a
   * theme can draw as its platform's sidebar; its outlines are source lists
   * (PCMakeSourceList). */
  navigatorArea = [[NSVisualEffectView alloc] initWithFrame:frame];
  [navigatorArea setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [navigatorArea setMaterial:NSVisualEffectMaterialSidebar];
  [navigatorArea setBlendingMode:NSVisualEffectBlendingModeBehindWindow];

  navigatorSelector = [[[NSSegmentedControl alloc] initWithFrame:
                        NSMakeRect(5, NSHeight(frame) - 30, 150, 24)] autorelease];
  [navigatorSelector setSegmentCount:[images count]];
  for (i = 0; i < [images count]; i++)
  {
    // The artwork is 32 px at 72 dpi, so it would draw at 32 points and
    // overflow the 24 point control. Draw a copy at 16 points instead,
    // leaving the shared named image alone for the navigator rows.
    NSImage *image = [[[NSImage imageNamed:[images objectAtIndex:i]] copy] autorelease];

    [image setSize:NSMakeSize(16, 16)];
#ifndef GNUSTEP
    [image setTemplate:YES];
#endif
    [navigatorSelector setImage:image forSegment:i];
    [navigatorSelector setWidth:28 forSegment:i];
    [[navigatorSelector cell] setToolTip:[labels objectAtIndex:i] forSegment:i];
  }
  [[navigatorSelector cell] setTrackingMode:NSSegmentSwitchTrackingSelectOne];
  [navigatorSelector setSelectedSegment:0];
  [navigatorSelector setTarget:self];
  [navigatorSelector setAction:@selector(navigatorSelectorChanged:)];
  [navigatorSelector setAutoresizingMask:NSViewMaxXMargin | NSViewMinYMargin];
  [navigatorArea addSubview:navigatorSelector];

  navigatorTabs = [[[NSTabView alloc] initWithFrame:
                    NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame) - 36)] autorelease];
  [navigatorTabs setTabViewType:NSNoTabsNoBorder];
  [navigatorTabs setDrawsBackground:NO];
  [navigatorTabs setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  searchNavigator = [[PCSearchNavigator alloc] initWithProject:project];
  breakpointNavigator = [[PCBreakpointNavigator alloc] initWithProject:project];
  debugNavigator = [[PCDebugNavigator alloc] initWithProject:project];
  issueNavigator = [[PCIssueNavigator alloc] initWithProject:project];
  views = [NSArray arrayWithObjects:[[project projectBrowser] view],
           [searchNavigator view], [breakpointNavigator view], [debugNavigator view],
           [issueNavigator view], nil];
  for (i = 0; i < [views count]; i++)
  {
    NSTabViewItem *item = [[[NSTabViewItem alloc] initWithIdentifier:[labels objectAtIndex:i]] autorelease];
    [item setLabel:[labels objectAtIndex:i]];
    [item setView:[views objectAtIndex:i]];
    [navigatorTabs addTabViewItem:item];
  }
  [navigatorArea addSubview:navigatorTabs];

  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(debuggerStateDidChange:)
                                               name:PCDebuggerStateDidChangeNotification object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(builderDidChange:)
                                               name:PCProjectBuilderDidChangeNotification object:nil];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(toolchainsDidChange:)
                                               name:PCToolchainsDidChangeNotification object:nil];
}

- (void)navigatorSelectorChanged:(id)sender
{
  NSInteger index = [navigatorSelector selectedSegment];
  if (index == [navigatorTabs indexOfTabViewItemWithIdentifier:@"Search"])
    [self showSearchNavigator];
  else
    [self selectNavigatorAtIndex:index];
}

- (void)selectNavigatorAtIndex:(NSInteger)index
{
  if (index < 0 || index >= [navigatorTabs numberOfTabViewItems]) return;
  if ([navigatorSelector selectedSegment] != index)
    [navigatorSelector setSelectedSegment:index];
  [navigatorTabs selectTabViewItemAtIndex:index];
}

- (NSInteger)selectedNavigatorIndex
{
  return [navigatorTabs indexOfTabViewItem:[navigatorTabs selectedTabViewItem]];
}

- (id)searchNavigator { return searchNavigator; }
- (id)breakpointNavigator { return breakpointNavigator; }
- (id)debugNavigator { return debugNavigator; }
- (id)issueNavigator { return issueNavigator; }

- (void)showSearchNavigator
{
  if (![self isNavigatorVisible])
  {
    [self toggleNavigator:self];
  }
  [self selectNavigatorAtIndex:[navigatorTabs indexOfTabViewItemWithIdentifier:@"Search"]];
  [searchNavigator focusSearchField];
}

- (NSString *)_navigatorPathForCurrentEditor
{
  PCProjectBrowser *browser = [project projectBrowser];
  id<CodeEditor> active = [[project projectEditor] activeEditor];
  id<CodeEditor> editor = ([active isWindowed] && [[active editorWindow] isKeyWindow])
    ? active : [self _editorInProjectPane];
  if (editor)
  {
    NSString *path = [browser categoryPathForFilePath:[editor path]];
    if (!path && [editor categoryPath])
    {
      /* Resolving the editor's saved category may load a previously
       * collapsed subproject after the navigator has been rebuilt. */
      [browser projectFileForCategoryPath:[editor categoryPath]];
      path = [browser categoryPathForFilePath:[editor path]];
    }
    return path;
  }
  PCXcodeProjectEditor *settings = [self xcodeProjectEditor];
  return settings ? [browser categoryPathForXcodeProjectAtPath:[settings projectPath]] : nil;
}

- (BOOL)canRevealInProjectNavigator
{
  return [self _navigatorPathForCurrentEditor] != nil;
}

- (void)revealInProjectNavigator
{
  NSString *path = [[[self _navigatorPathForCurrentEditor] copy] autorelease];
  if (!path) return;
  [self makeKeyAndOrderFront:self];
  if (![self isNavigatorVisible]) [self toggleNavigator:self];
  [self selectNavigatorAtIndex:[navigatorTabs indexOfTabViewItemWithIdentifier:@"Project"]];
  [[project projectBrowser] revealPath:path];
}

- (void)showIssueNavigator
{
  if (![self isNavigatorVisible])
  {
    [self toggleNavigator:self];
  }
  [self selectNavigatorAtIndex:[navigatorTabs indexOfTabViewItemWithIdentifier:@"Issues"]];
}

- (void)builderDidChange:(NSNotification *)aNotif
{
  PCProjectBuilder *builder = [aNotif object];

  if ([builder project] == project)
  {
    /* Run, Stop, Build and the build selection depend on the build state. */
    [self updateBuildSelection];
    [[projectWindow toolbar] validateVisibleItems];
  }
  /* Like Xcode: show the issues when a build ends with errors. */
  if ([builder project] == project && ![builder isBuilding] && ![builder isCleaning]
      && [builder buildResult] != nil && [builder errorsCount] > 0)
  {
    [self showIssueNavigator];
  }
}

- (void)debuggerStateDidChange:(NSNotification *)aNotif
{
  if ([aNotif object] != [[project projectLauncher] debugger])
  {
    return;
  }
  /* Like Xcode: show the call stack whenever the program pauses. */
  if ([[[aNotif userInfo] objectForKey:@"State"] isEqual:PCDebuggerStateStopped])
  {
    [self selectNavigatorAtIndex:[navigatorTabs indexOfTabViewItemWithIdentifier:@"Debug"]];
  }
}

- (void)showProjectOverview
{
  [self showProjectOverviewOfProjectAtPath:nil];
}

- (void)showProjectOverviewOfProjectAtPath:(NSString *)path
{
  NSString *rootPath = [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"];
  if ([rootPath length])
  {
    [[project projectLoadedFiles] openProjectSettingsAtPath:path ?: rootPath];
  }
}

- (id)xcodeProjectEditor
{
  return [[project projectLoadedFiles] projectSettingsEditorForView:[self customContentView]];
}

- (void)showDebugArea:(NSView *)view
{
  [self _showInBottomArea:view];
}

// ============================================================================
// ==== Toolbar
// ============================================================================

static NSString * const PCToolbarRun = @"PCToolbarRun";
static NSString * const PCToolbarStop = @"PCToolbarStop";
static NSString * const PCToolbarBuild = @"PCToolbarBuild";
static NSString * const PCToolbarClean = @"PCToolbarClean";
static NSString * const PCToolbarFind = @"PCToolbarFind";
static NSString * const PCToolbarNavigator = @"PCToolbarNavigator";
static NSString * const PCToolbarBottomArea = @"PCToolbarBottomArea";
static NSString * const PCToolbarInspector = @"PCToolbarInspector";
static NSString * const PCToolbarScheme = @"PCToolbarScheme";
static NSString * const PCToolbarDestination = @"PCToolbarDestination";
static NSString * const PCToolbarConfiguration = @"PCToolbarConfiguration";

static NSArray *BuildSelectionToolbarItems(void)
{
  return @[PCToolbarScheme, PCToolbarDestination, PCToolbarConfiguration];
}

/* An Xcode project chooses a scheme, a build configuration and, where
 * xcodebuild builds it, a run destination, as in Xcode's toolbar. */
- (BOOL)_hasBuildSelection
{
  return [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"] != nil;
}

- (NSPopUpButton *)_toolbarPopUp:(NSString *)identifier
{
  for (NSToolbarItem *item in [[projectWindow toolbar] items])
  {
    if ([[item itemIdentifier] isEqual:identifier])
    {
      return (NSPopUpButton *)[item view];
    }
  }
  return nil;
}

static void FillPopUp(NSPopUpButton *popUp, NSArray *titles, NSString *selected)
{
  if (popUp == nil)
  {
    return;
  }
  [popUp removeAllItems];
  [popUp addItemsWithTitles:titles];
  if (selected && [popUp indexOfItemWithTitle:selected] < 0)
  {
    [popUp addItemWithTitle:selected];
  }
  [popUp selectItemWithTitle:selected];
}

static void FillDestinations(NSPopUpButton *popUp, NSArray *destinations, NSDictionary *selected)
{
  [popUp removeAllItems];
  if (![destinations containsObject:selected] && selected != nil)
    destinations = [destinations arrayByAddingObject:selected];
  BOOL crossGroup = NO;
  for (NSDictionary *destination in destinations)
  {
    if ([destination objectForKey:@"Toolchain"] && !crossGroup)
    {
      if ([popUp numberOfItems]) [[popUp menu] addItem:[NSMenuItem separatorItem]];
      crossGroup = YES;
    }
    [popUp addItemWithTitle:[destination objectForKey:@"Name"]];
    NSMenuItem *item = [popUp lastItem];
    [item setRepresentedObject:[destination objectForKey:@"Identifier"] ?: [destination objectForKey:@"Name"]];
    if ([destination isEqual:selected]) [popUp selectItem:item];
  }
  [[popUp menu] addItem:[NSMenuItem separatorItem]];
  [popUp addItemWithTitle:@"Manage Toolchains…"];
  [[popUp lastItem] setRepresentedObject:[NSNull null]];
}

- (void)updateBuildSelection
{
  NSDictionary     *projectDict = [project projectDict];
  NSString         *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSDictionary     *selection;
  NSDictionary     *scheme;
  PCProjectBuilder *builder = [project projectBuilder];
  BOOL             enabled = !([builder isBuilding] || [builder isCleaning]);
  NSPopUpButton    *popUp;

  if (path == nil)
  {
    return;
  }
  NSToolbar *toolbar = [projectWindow toolbar];
  NSArray *identifiers = [[toolbar items] valueForKey:@"itemIdentifier"];
  NSUInteger buildIndex = [identifiers indexOfObject:PCToolbarBuild];
  NSUInteger index = buildIndex == NSNotFound ? 0 : buildIndex + 1;
  for (NSString *identifier in BuildSelectionToolbarItems())
  {
    NSUInteger existing = [identifiers indexOfObject:identifier];
    if (existing == NSNotFound)
    {
      [toolbar insertItemWithItemIdentifier:identifier atIndex:index++];
      identifiers = [[toolbar items] valueForKey:@"itemIdentifier"];
    }
    else index = existing + 1;
  }
  selection = [PCXcodeProject buildSelectionForProject:projectDict];
  scheme = [selection objectForKey:@"Scheme"];
  popUp = [self _toolbarPopUp:PCToolbarScheme];
  [popUp removeAllItems];
  for (NSDictionary *entry in [PCXcodeProject toolbarSchemesAtPath:path])
  {
    [popUp addItemWithTitle:[entry objectForKey:@"Name"]];
    [[popUp lastItem] setRepresentedObject:[entry objectForKey:@"Identifier"] ?: [entry objectForKey:@"Name"]];
  }
  NSString *schemeName = [scheme objectForKey:@"Name"];
  if ([popUp indexOfItemWithTitle:schemeName] == -1) [popUp addItemWithTitle:schemeName];
  [popUp selectItemWithTitle:schemeName];
  [[popUp menu] addItem:[NSMenuItem separatorItem]];
  [popUp addItemWithTitle:@"Manage Schemes…"];
  [[popUp lastItem] setRepresentedObject:[NSNull null]];
  FillPopUp([self _toolbarPopUp:PCToolbarConfiguration],
            [PCXcodeProject buildConfigurationsForScheme:scheme atPath:path],
            [selection objectForKey:@"Configuration"]);
  FillDestinations([self _toolbarPopUp:PCToolbarDestination],
                   [PCXcodeProject buildDestinationsForProject:projectDict scheme:scheme],
                   [selection objectForKey:@"Destination"]);
  popUp = [self _toolbarPopUp:PCToolbarScheme];
  [popUp setToolTip:[NSString stringWithFormat:@"Scheme %@: builds %@%@",
                     [scheme objectForKey:@"Name"],
                     [[scheme objectForKey:@"Targets"] componentsJoinedByString:@", "],
                     ([scheme objectForKey:@"RunTarget"]
                      ? [NSString stringWithFormat:@"; runs %@", [scheme objectForKey:@"RunTarget"]]
                      : @"")]];
  [[self _toolbarPopUp:PCToolbarConfiguration] setToolTip:
   [NSString stringWithFormat:@"Build configuration for Build and Run (the scheme uses %@)",
    [[scheme objectForKey:@"Configurations"] objectForKey:@"Run"]]];
  [[self _toolbarPopUp:PCToolbarDestination] setToolTip:
   @"Choose a CPU architecture and toolchain. Cross toolchains build only."];
  for (NSString *identifier in BuildSelectionToolbarItems())
  {
    [[self _toolbarPopUp:identifier] setEnabled:enabled];
  }
	[builder updateTargetField];
  [[projectWindow toolbar] validateVisibleItems];
}

- (void)selectBuildScheme:(id)sender
{
  id choice = [[sender selectedItem] representedObject];
  if (choice == [NSNull null])
  {
    if (schemeEditor == nil) schemeEditor = [PCSchemeWindowController new];
    [(PCSchemeWindowController *)schemeEditor showForProject:[project projectDict] owner:self];
  }
  else
  {
    [PCXcodeProject selectScheme:choice configuration:nil destination:nil forProject:[project projectDict]];
  }
  [self updateBuildSelection];
}

- (void)selectBuildConfiguration:(id)sender
{
  [PCXcodeProject selectScheme:nil configuration:[sender titleOfSelectedItem]
                   destination:nil forProject:[project projectDict]];
  [self updateBuildSelection];
}

- (void)selectBuildDestination:(id)sender
{
  id choice = [[sender selectedItem] representedObject];
  if (choice == [NSNull null])
    [[PCToolchainWindowController sharedController] showToolchainsAtPath:
      [PCXcodeProject crossToolchainForProject:[project projectDict]]];
  else
    [PCXcodeProject selectScheme:nil configuration:nil destination:choice forProject:[project projectDict]];
  [self updateBuildSelection];
}

/* Schemes added or changed in Xcode show up the next time the menu opens. */
- (void)buildSelectionWillPopUp:(NSNotification *)aNotif
{
  [self updateBuildSelection];
}

- (void)toolchainsDidChange:(NSNotification *)notification
{
  if ([self _hasBuildSelection]) [self updateBuildSelection];
}

- (void)toolbarDidRemoveItem:(NSNotification *)notification
{
  NSToolbarItem *item = [[notification userInfo] objectForKey:@"item"];
  if ([self _hasBuildSelection] && [BuildSelectionToolbarItems() containsObject:[item itemIdentifier]])
    [self performSelector:@selector(updateBuildSelection) withObject:nil afterDelay:0];
}

- (void)_createToolbar
{
  NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:
                        ([self _hasBuildSelection] ? @"PCXcodeProjectWindowToolbar"
                         : @"PCProjectWindowToolbar")];
  [toolbar setDelegate:(id)self];
  [toolbar setAllowsUserCustomization:YES];
  [toolbar setDisplayMode:NSToolbarDisplayModeIconOnly];
  [projectWindow setToolbar:toolbar];
  RELEASE(toolbar);
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
  NSMutableArray *identifiers = [NSMutableArray arrayWithObjects:PCToolbarRun,
                                 PCToolbarStop, PCToolbarBuild, PCToolbarClean,
                                 PCToolbarFind, PCToolbarNavigator, PCToolbarBottomArea,
                                 PCToolbarInspector, NSToolbarFlexibleSpaceItemIdentifier,
                                 NSToolbarSpaceItemIdentifier, nil];
#ifdef GNUSTEP
  [identifiers addObject:NSToolbarSeparatorItemIdentifier];
#endif

  if ([self _hasBuildSelection])
  {
    [identifiers addObjectsFromArray:BuildSelectionToolbarItems()];
  }
  return identifiers;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
  NSMutableArray *identifiers = [NSMutableArray arrayWithObjects:PCToolbarRun,
                                 PCToolbarStop, PCToolbarBuild, nil];

  /* Xcode's scheme and destination picker follows Run and Stop. */
  if ([self _hasBuildSelection])
  {
    [identifiers addObjectsFromArray:BuildSelectionToolbarItems()];
  }
  [identifiers addObjectsFromArray:@[NSToolbarFlexibleSpaceItemIdentifier, PCToolbarNavigator,
                                     PCToolbarBottomArea, PCToolbarInspector]];
  return identifiers;
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
     itemForItemIdentifier:(NSString *)identifier
 willBeInsertedIntoToolbar:(BOOL)flag
{
  NSDictionary *items = [NSDictionary dictionaryWithObjectsAndKeys:
                         @[@"Run", @"Run the application", @"toolbarRun:", @"NSTouchBarPlayTemplate", @"play.fill"], PCToolbarRun,
                         @[@"Stop", @"Stop the running build or application", @"toolbarStop:", @"NSTouchBarRecordStopTemplate", @"stop.fill"], PCToolbarStop,
                         @[@"Build", @"Build the project", @"toolbarBuild:", @"GSBuildTemplate", @"hammer"], PCToolbarBuild,
                         @[@"Clean", @"Clean the project", @"toolbarClean:", @"NSTouchBarDeleteTemplate", @"eraser"], PCToolbarClean,
                         @[@"Find", @"Find in the open file", @"toolbarFind:", @"NSTouchBarSearchTemplate", @"magnifyingglass"], PCToolbarFind,
                         @[@"Navigator", @"Hide or show the navigator", @"toggleNavigator:", @"NSTouchBarSidebarTemplate", @"sidebar.left"], PCToolbarNavigator,
                         @[@"Debug Area", @"Hide or show build and run output", @"toggleBottomArea:", @"GSBottomPaneTemplate", @"rectangle.bottomthird.inset.filled"], PCToolbarBottomArea,
                         @[@"Inspector", @"Show or hide the file inspector", @"toggleFileInspector:", @"GSInspectorPaneTemplate", @"sidebar.right"], PCToolbarInspector,
                         nil];
  NSDictionary *popUps = [NSDictionary dictionaryWithObjectsAndKeys:
                          @[@"Scheme", @"selectBuildScheme:", @170], PCToolbarScheme,
                          @[@"Destination", @"selectBuildDestination:", @180], PCToolbarDestination,
                          @[@"Configuration", @"selectBuildConfiguration:", @100], PCToolbarConfiguration,
                          nil];
  NSArray *popUpDescription = [popUps objectForKey:identifier];
  if (popUpDescription)
  {
    NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
    CGFloat       width = [[popUpDescription objectAtIndex:2] floatValue];
    NSPopUpButton *popUp = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, width, 24)
                                                       pullsDown:NO] autorelease];

    [popUp setTarget:self];
    [popUp setAction:NSSelectorFromString([popUpDescription objectAtIndex:1])];
    [item setLabel:[popUpDescription objectAtIndex:0]];
    [item setPaletteLabel:[popUpDescription objectAtIndex:0]];
    [item setVisibilityPriority:NSToolbarItemVisibilityPriorityHigh];
    [item setView:popUp];
#ifdef GNUSTEP
    [item setMinSize:NSMakeSize(width, 24)];
    [item setMaxSize:NSMakeSize(width, 24)];
#endif
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(buildSelectionWillPopUp:)
                                                 name:NSPopUpButtonWillPopUpNotification
                                               object:popUp];
    if (!flag)
    {
      [popUp addItemWithTitle:[popUpDescription objectAtIndex:0]];
    }
    return item;
  }
  NSArray *description = [items objectForKey:identifier];
  if (!description) return nil;
  NSToolbarItem *item = [[[NSToolbarItem alloc] initWithItemIdentifier:identifier] autorelease];
  NSString *artwork = [description objectAtIndex:3];
  [item setLabel:[description objectAtIndex:0]];
  [item setPaletteLabel:[description objectAtIndex:0]];
  [item setToolTip:[description objectAtIndex:1]];
  [item setTarget:self];
  [item setAction:NSSelectorFromString([description objectAtIndex:2])];
  NSString *symbol = [description count] > 4 ? [description objectAtIndex:4] : nil;
  [item setImage:PCSymbolImage(symbol, [item label], artwork)];
  return item;
}

- (BOOL)validateToolbarItem:(NSToolbarItem *)item
{
  NSString *identifier = [item itemIdentifier];
  PCProjectBuilder *builder = [project projectBuilder];
  PCProjectLauncher *launcher = [project projectLauncher];
  BOOL building = [builder isBuilding] || [builder isCleaning];
  BOOL running = [launcher isRunning] || [launcher isDebugging];

  if ([identifier isEqual:PCToolbarRun])
    return [project isExecutable] && !running && !building
      && [PCXcodeProject canRunProject:[project projectDict]];
  if ([identifier isEqual:PCToolbarStop]) return building || running;
  if ([identifier isEqual:PCToolbarBuild] || [identifier isEqual:PCToolbarClean])
  {
    NSDictionary *selection = [PCXcodeProject buildSelectionForProject:[project projectDict]];
    return !building && ![[[selection objectForKey:@"Destination"] objectForKey:@"Unavailable"] boolValue]
      && ![[[selection objectForKey:@"Scheme"] objectForKey:@"Unavailable"] boolValue];
  }
  if ([identifier isEqual:PCToolbarFind]) return [self _shownTextView] != nil;
  return YES;
}

/* Like Xcode, the build reports in the issue navigator; its Build Log
 * button shows the output. */
- (void)toolbarBuild:(id)sender
{
  [self showIssueNavigator];
  [[project projectBuilder] performStartBuild];
}

- (void)toolbarClean:(id)sender
{
  [self showIssueNavigator];
  [[project projectBuilder] performStartClean];
}

- (void)toolbarRun:(id)sender
{
  PCProjectLauncher *launcher = [project projectLauncher];

  /* Like Xcode, Run starts the program under the debugger. Without one
   * (no gdb on macOS) it runs the program, with its output below. */
  if ([launcher canDebug])
  {
    [launcher performDebug];
  }
  else
  {
    [self showProjectLaunch:self];
    [launcher performRun];
  }
}

- (void)toolbarStop:(id)sender
{
  PCProjectBuilder *builder = [project projectBuilder];
  if ([builder isBuilding] || [builder isCleaning]) [builder performStopBuild];
  else [[project projectLauncher] performStop];
}

/* The text of the file shown in this window, or nil. */
- (NSTextView *)_shownTextView
{
  id<CodeEditor> editor = [[project projectEditor] activeEditor];
  NSView         *view;

  if (editor == nil || [editor isWindowed]) return nil;
  view = [editor editorView];
  if (![view isKindOfClass:[NSTextView class]] || [view window] != projectWindow) return nil;
  return (NSTextView *)view;
}

/* Like Find > Find Panel..., also when the editor isn't the first responder. */
- (void)toolbarFind:(id)sender
{
  NSTextView *textView = [self _shownTextView];
  NSMenuItem *action;

  if (textView == nil) return;
  /* The text view reads what to do from the sender's tag. */
  action = [[[NSMenuItem alloc] init] autorelease];
  [action setTag:NSFindPanelActionShowFindPanel];
  [projectWindow makeFirstResponder:textView];
  [textView performFindPanelAction:action];
}

- (void)awakeFromNib
{
  id <PCPreferences> prefs = [[project projectManager] prefController];
  NSRect rect;

  [buildButton setToolTip:@"Project Builder"];
  [buildButton setImage:PCSymbolImage(@"hammer", @"Build", @"Build")];

  [launchButton setToolTip:@"Project Launcher"];
  [launchButton setImage:PCSymbolImage(@"play.fill", @"Run", @"Run")];
  if (![project isExecutable])
  {
    [launchButton setEnabled:NO];
  }

  [loadedFilesButton setToolTip:@"Loaded Files"];
  [loadedFilesButton setImage:IMAGE(@"Files")];
  if (![prefs boolForKey:UseTearOffWindows])
  {
    [loadedFilesButton setEnabled:NO];
  }

  [findButton setToolTip:@"Project Finder"];
  [findButton setImage:PCSymbolImage(@"magnifyingglass", @"Find", @"Find")];

  [inspectorButton setToolTip:@"Project Inspector"];
  [inspectorButton setImage:IMAGE(@"Inspector")];

  [fileIcon setFileNameField:fileIconTitle];
  [fileIcon setDelegate:[project projectBrowser]];
  [fileIcon updateIcon];

  [statusLine setStringValue:@""];

  /*
   * Horizontal split view
   */
  /* The window toolbar replaces the nib's button row; the navigator and
   * editor fill the window. The nib's views stay alive for their outlets. */
  RETAIN(toolbarView);
  RETAIN(statusLine);
  for (NSView *view in [NSArray arrayWithArray:[[projectWindow contentView] subviews]])
    if (view != h_split) [view removeFromSuperview];
  [h_split setFrame:[[projectWindow contentView] bounds]];
  [h_split setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [self _createToolbar];
  [self updateBuildSelection];
  [h_split setDelegate:self];
  [h_split setVertical:YES];
  [h_split setDividerStyle:NSSplitViewDividerStyleThin];

  /*
   * Vertical split view
   */
  rect = [h_split bounds];
  CGFloat savedWidth = [[[[project projectDict] objectForKey:PCWindows] objectForKey:@"SourceOutlineWidth"] doubleValue];
  rect.size.width = savedWidth > 0 ? savedWidth : 240;
  v_split = [[NSSplitView alloc] initWithFrame:rect];
  [v_split setAutoresizingMask:NSViewHeightSizable];
  [v_split setVertical:NO];
  [v_split setDividerStyle:NSSplitViewDividerStyleThin];
  [v_split setDelegate:self];

  /*
   * Navigators: project files, search, breakpoints, call stack and issues.
   */
  [self _createNavigatorArea];
  browserView = navigatorArea;
  [v_split addSubview:browserView];


  [h_split addSubview:v_split];
  RELEASE(v_split);

  /*
   * Custom view
   * View where non-separated Builder, Launcher, Editor goes.
   */
  [self _createCustomView];
}

- (id)initWithProject:(PCProject *)owner
{
  if ((self = [super init]))
  {
    NSDictionary *pcWindows;
    NSString     *windowFrame;

    project = owner;
    showsFileInspector = YES;
    _isToolbarVisible = YES;
    _splitViewsRestored = NO;

    if (projectWindow == nil)
    {
      if (PCLoadNib(@"ProjectWindow", self) == NO)
      {
        PCLogError(self, @"error loading ProjectWindow NIB file!");
        return nil;
      }
    }
    [self setTitle];

    // Window
    [projectWindow setFrameAutosaveName:@"ProjectWindow"];
    if ([projectWindow respondsToSelector:@selector(setIdentifier:)])
      [projectWindow setIdentifier:
       [@"ProjectWindow " stringByAppendingString:[self _restorablePath] ?: @""]];
    if ([projectWindow respondsToSelector:@selector(setRestorationClass:)])
      [projectWindow setRestorationClass:[PCProjectWindow class]];

    pcWindows = [[project projectDict] objectForKey:PCWindows];
    windowFrame = [pcWindows objectForKey:@"ProjectWindow"];
    //      PCLogInfo(self, @"window frame %@", windowFrame);
    if (windowFrame != nil)
    {
      PCLogStatus(self, @"PCProjectWindow: set frame from project");
      [projectWindow setFrameFromString:windowFrame];
    }
    else if (![projectWindow setFrameUsingName: @"ProjectWindow"])
    {
      [projectWindow center];
    }

    // Toolbar
    if ([[pcWindows objectForKey:@"ShowToolbar"] isEqualToString:@"NO"])
    {
      [self toggleToolbar];
    }

    // Project dictionary
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(projectDictDidChange:)
     name:PCProjectDictDidChangeNotification
     object:nil];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(projectDictDidSave:)
     name:PCProjectDictDidSaveNotification
     object:nil];

    // Active project changing
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(activeProjectDidChange:)
     name:PCActiveProjectDidChangeNotification
     object:nil];

    // ProjectCenter preferences
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(preferencesDidChange:)
     name:PCPreferencesDidChangeNotification
     object:nil];

    // Track Browser selection changes for file icon updates
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (browserDidSetPath:)
     name:PCBrowserDidSetPathNotification
     object:[project projectBrowser]];

    // Editor changes
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (editorDidChange:)
     name:PCEditorDidChangeNotification
     object:nil];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (editorDidSave:)
     name:PCEditorDidSaveNotification
     object:nil];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (editorDidRevert:)
     name:PCEditorDidRevertNotification
     object:nil];

    // The open files are part of the window's restorable state
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (editorsDidChange:)
     name:PCEditorDidBecomeActiveNotification
     object:nil];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector (editorsDidChange:)
     name:PCEditorDidCloseNotification
     object:nil];
  }

  return self;
}

- (void)setTitle
{
  NSString *name = [project projectName];
  NSString *language = [[project projectDict] objectForKey:PCLanguage];
  NSString *path = [self _restorablePath];

  // The full path is available from the title's proxy icon instead.
  if (path != nil)
    {
      [projectWindow setRepresentedFilename:path];
    }
  if ([language length] > 0)
    {
      [projectWindow
       setTitle:[NSString stringWithFormat:@"%@ [%@]", name, language]];
    }
  else
    {
      [projectWindow setTitle:name];
    }
}

- (void)dealloc
{
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(updateBuildSelection) object:nil];
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [h_split setDelegate:nil];
  [v_split setDelegate:nil];
  [contentSplit setDelegate:nil];
  [[projectWindow toolbar] setDelegate:nil];
  [projectWindow close];
  RELEASE(bottomView);
  RELEASE(navigatorArea);
  [searchNavigator cancelSearch];
  RELEASE(searchNavigator);
  RELEASE(breakpointNavigator);
  RELEASE(debugNavigator);
  RELEASE(issueNavigator);
  [[schemeEditor window] close];
  RELEASE(schemeEditor);
  RELEASE(fileInspector);
  RELEASE(fileInspectorArea);
  RELEASE(toolbarView);
  RELEASE(statusLine);

  [super dealloc];
}

// ============================================================================
// ==== Accessory methods
// ============================================================================

// TODO: Should be removed when two modes will be implemented:
// Build, Launch and Loaded Files are tear-off and tear-on.
// Custom view is always shown because editor always opened on
// one click in Browser. External editor will be opened only on
// double click.
- (NSView *)customContentView
{
  return [customView contentView];
}

- (void)setCustomContentView:(NSView *)subview
{
  if (!customView)
  {
    return;
  }

  if (subview != [self customContentView] && [self xcodeProjectEditor])
  {
    [self makeFirstResponder:nil];
  }
  [customView setContentView:subview];
  [self _updateFileInspector];
  [customView display];
}

- (void)_createFileInspector
{
  NSRect frame = NSMakeRect(0, 0, 300, NSHeight([h_split bounds]));
  fileInspector = [[PCFileInspector alloc] init];
  fileInspectorArea = [[NSView alloc] initWithFrame:frame];
  NSView *body = [fileInspector view];
  [body setFrame:NSMakeRect(0, 0, NSWidth(frame), MAX(0, NSHeight(frame) - 32))];
  [fileInspectorArea addSubview:body];

  NSSegmentedControl *tabs = [[[NSSegmentedControl alloc] initWithFrame:
                               NSMakeRect(6, NSHeight(frame) - 28, 62, 24)] autorelease];
  [[tabs cell] setControlSize:NSControlSizeSmall];
  [tabs setSegmentCount:1];
  [tabs setLabel:@"File" forSegment:0];
  [tabs setSelectedSegment:0];
  [tabs setAutoresizingMask:NSViewMaxXMargin | NSViewMinYMargin];
  [fileInspectorArea addSubview:tabs];
}

- (id<CodeEditor>)_editorInProjectPane
{
  PCProjectEditor *editorManager = [project projectEditor];
  if ([self customContentView] != [editorManager componentView]) return nil;
  return [editorManager embeddedEditor];
}

- (void)_updateFileInspector
{
  PCProjectBrowser *browser = [project projectBrowser];
  id<CodeEditor> editor = [self _editorInProjectPane];
  NSArray *paths = [browser selectedAbsoluteFilePaths];
  NSString *path = [paths count] > 1 ? [paths firstObject] : ([browser selectedAbsoluteFilePath] ?: [editor path]);
  PCInterfaceEditor *interface = [(id)editor isKindOfClass:[PCInterfaceEditor class]] ? (id)editor : nil;
  BOOL useInterfaceInspector = [paths count] <= 1 && interface
    && [[path stringByStandardizingPath] isEqual:[[interface path] stringByStandardizingPath]];
  BOOL present = showsFileInspector && [path length] && !useInterfaceInspector;
  BOOL wasPresent = fileInspectorArea && [fileInspectorArea superview] == h_split;

  [interface setInspectorVisible:showsFileInspector && useInterfaceInspector];
  if (present)
  {
    if (!fileInspector) [self _createFileInspector];
    /* Files of another project than the first one's show no membership. */
    [fileInspector setFilePaths:[paths count] > 1 ? paths : @[path]
                    projectPath:[browser xcodeProjectPathForFilePath:path]];
  }
  if (present != wasPresent)
  {
    if (present) [h_split addSubview:fileInspectorArea];
    else [fileInspectorArea removeFromSuperview];
    [self resizeHorizontalSubiewsWithOldSize:NSZeroSize];
    [h_split setNeedsDisplay:YES];
  }
}

- (void)toggleFileInspector:(id)sender
{
  showsFileInspector = !showsFileInspector;
  [self _updateFileInspector];
}

- (void)updateStatusLineWithText:(NSString *)text
{
  [statusLine setStringValue:text];
}

// ============================================================================
// ==== Actions
// ============================================================================

- (void)showProjectBuild:(id)sender
{
  id <PCPreferences> prefs = [[project projectManager] prefController];
  NSView             *view = [[project projectBuilder] componentView];
  NSPanel            *buildPanel = [[project projectManager] buildPanel];
  PCProject          *rootActiveProject;

  rootActiveProject = [[project projectManager] rootActiveProject];

  //  NSLog(@"ProjectWindow showProjectBuild: componentView RC:%i",
  //	[view retainCount]);

  if ([prefs boolForKey:UseTearOffWindows])
  {
    if ([bottomView contentView] == view)
    {
      [self _setBottomAreaVisible:NO];
    }
    if (rootActiveProject == project)
    {
      [buildPanel orderFront:nil];
    }
  }
  else
  {
    if ((rootActiveProject == project) && [buildPanel isVisible])
    {
      [buildPanel close];
    }
    [self _showInBottomArea:view];
  }
}

- (void)showProjectLaunch:(id)sender
{
  id <PCPreferences> prefs = [[project projectManager] prefController];
  NSView             *view = nil;
  NSPanel            *launchPanel = nil;

  view = [[project projectLauncher] componentView];
  launchPanel = [[project projectManager] launchPanel];

  if ([prefs boolForKey:UseTearOffWindows])
  {
    if ([bottomView contentView] == view)
    {
      [self _setBottomAreaVisible:NO];
    }
    [launchPanel orderFront:nil];
  }
  else
  {
    if ([launchPanel isVisible])
    {
      [launchPanel close];
    }
    [self _showInBottomArea:view];
  }
}

/* The open files are the editor's tabs (PCProjectLoadedFiles' tab bar,
 * above the editor). With tear-off windows they are also listed in the
 * Loaded Files panel. */
- (void)showProjectLoadedFiles:(id)sender
{
  id <PCPreferences> prefs = [[project projectManager] prefController];
  NSPanel            *panel = [[project projectManager] loadedFilesPanel];

  if ([prefs boolForKey:UseTearOffWindows]
      && [[project projectManager] rootActiveProject] == project)
  {
    [panel orderFront:nil];
  }
}

- (void)showProjectInspector:(id)sender
{
  [[project projectManager] showProjectInspector:sender];
}

- (void)showProjectEditor:(id)sender
{
  [self setCustomContentView:[[project projectEditor] componentView]];
  [self makeFirstResponder:firstResponder];
}

- (void)_setBottomAreaVisible:(BOOL)visible
{
  if (visible == [self isBottomAreaVisible]) return;
  if (visible)
  {
    [contentSplit addSubview:bottomView];
  }
  else
  {
    bottomHeight = [bottomView frame].size.height;
    [bottomView removeFromSuperview];
  }
  [self resizeContentSubviews];
  [contentSplit setNeedsDisplay:YES];
}

- (void)_showInBottomArea:(NSView *)view
{
  if ([bottomView contentView] != view) [bottomView setContentView:view];
  [self _setBottomAreaVisible:YES];
}

- (BOOL)isBottomAreaVisible
{
  return [bottomView superview] == contentSplit;
}

- (void)toggleBottomArea:(id)sender
{
  if ([self isBottomAreaVisible])
  {
    [self _setBottomAreaVisible:NO];
  }
  else if ([[[bottomView contentView] subviews] count])
  {
    [self _setBottomAreaVisible:YES];
  }
  else
  {
    [self showProjectBuild:self];
  }
}

- (BOOL)isNavigatorVisible
{
  return [v_split superview] == h_split;
}

- (void)toggleNavigator:(id)sender
{
  if ([self isNavigatorVisible])
  {
    RETAIN(v_split);
    [v_split removeFromSuperview];
  }
  else
  {
    [h_split addSubview:v_split positioned:NSWindowBelow relativeTo:contentSplit];
    RELEASE(v_split);
  }
  [self resizeHorizontalSubiewsWithOldSize:NSZeroSize];
  [h_split setNeedsDisplay:YES];
}

- (BOOL)isToolbarVisible
{
  return [[projectWindow toolbar] isVisible];
}

- (void)toggleToolbar
{
  NSToolbar *toolbar = [projectWindow toolbar];
  [toolbar setVisible:![toolbar isVisible]];
  _isToolbarVisible = [toolbar isVisible];
}

// ============================================================================
// ==== Notifications
// ============================================================================

- (void)projectDictDidChange:(NSNotification *)aNotif
{
  NSDictionary *notifObject = [aNotif object];
  PCProject    *changedProject = [notifObject objectForKey:@"Project"];

  if (changedProject != project
      && changedProject != [project activeSubproject])
  {
    return;
  }

  [self setTitle];

  // TODO: if window isn't visible and "edited" attribute set, after ordering
  // front window doesn't show broken close button. Fix it in GNUstep.
  // Workaround is in windowDidBecomeKey.
  [projectWindow setDocumentEdited:YES];
}

- (void)projectDictDidSave:(NSNotification *)aNotif
{
  PCProject *savedProject = [aNotif object];

  if (savedProject != project
      && savedProject != [project activeSubproject]
      && [savedProject superProject] != [project activeSubproject])
  {
    return;
  }

  [projectWindow setDocumentEdited:NO];
}

- (void)activeProjectDidChange:(NSNotification *)aNotif
{
  /*  PCProject *activeProject = [aNotif object];

   if (activeProject != project
   && activeProject != [project activeSubproject]
   && [activeProject superProject] != [project activeSubproject])
   {
   return;
   }

   [self makeKeyWindow];*/
}

// TODO: Review determining of tear-off panels. Current implementation
// loads Build, Launch and Loaded Files to check visibility status.
// It is incorrect behaviour; Build. Launch and LoadedFiles initialized
// even if not in use.
- (void)preferencesDidChange:(NSNotification *)aNotif
{
  id <PCPreferences> prefs = [aNotif object];

  NSLog(@"ProjectWindow: Preferences did change");

  /* The destinations depend on the GNUstep chosen. */
  [self updateBuildSelection];

  /*  if ([[project projectManager] rootActiveProject] != project)
   {
   return;
   }*/

  if ([prefs boolForKey:UseTearOffWindows])
  {
    // Project Build
    if ([[[project projectBuilder] componentView] window] == projectWindow)
    {
      [self showProjectBuild:self];
    }
    // Project Launch
    if ([[[project projectLauncher] componentView] window] == projectWindow)
    {
      [self showProjectLaunch:self];
    }
    [loadedFilesButton setEnabled:YES];
  }
  else
  {
    NSPanel *buildPanel = [[project projectManager] buildPanel];
    NSPanel *launchPanel = [[project projectManager] launchPanel];

    // Project Build
    if ([buildPanel isVisible] == YES)
    {
      [self showProjectBuild:self];
    }
    // Project Launch
    if ([launchPanel isVisible] == YES)
    {
      [self showProjectLaunch:self];
    }
    [loadedFilesButton setEnabled:NO];
  }
}

- (void)browserDidSetPath:(NSNotification *)aNotif
{
  PCProjectBrowser *browser = [aNotif object];

  if (browser != [project projectBrowser])
  {
    return;
  }

  [fileIcon updateIcon];
  [self _updateFileInspector];
}

- (void)editorDidChange:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];

  if ([editor editorManager] != [project projectEditor])
  {
    return;
  }

  [fileIcon updateIcon];
  [self _updateFileInspector];
}

- (void)editorsDidChange:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];

  if ([editor editorManager] == [project projectEditor])
  {
    if ([projectWindow respondsToSelector:@selector(invalidateRestorableState)])
      [projectWindow invalidateRestorableState];
  }
}

- (void)editorDidSave:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];

  if ([editor editorManager] != [project projectEditor])
  {
    return;
  }

  [fileIcon updateIcon];
}

- (void)editorDidRevert:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];

  if ([editor editorManager] != [project projectEditor])
  {
    return;
  }

  [fileIcon updateIcon];
}

// ============================================================================
// ==== Window delegate
// ============================================================================

- (NSString *)stringWithSavedFrame
{
  return [projectWindow stringWithSavedFrame];
}

- (NSWindow *)window
{
  return projectWindow;
}


- (void)makeKeyAndOrderFront:(id)sender
{
  //  PCLogInfo(self, @"makeKeyAndOrderFront % @ sender: %@", [projectWindow title], [sender className]);
  //  NSLog(@"makeKeyAndOrderFront %@ sender: %@", [projectWindow title], [sender className]);
  [projectWindow makeKeyAndOrderFront:self];
}

- (void)makeKeyWindow
{
  [projectWindow makeKeyWindow];
}

- (void)orderFront:(id)sender
{
  if (projectWindow)
  {
    [projectWindow orderFront:sender];
  }
}

- (void)center
{
  [projectWindow center];
}

// [NSWindow close] doesn't send windowShouldClose
- (void)close
{
  [projectWindow close];
}

- (void)performClose:(id)sender
{
  [projectWindow performClose:sender];
}

- (BOOL)isDocumentEdited
{
  return [projectWindow isDocumentEdited];
}

- (BOOL)isKeyWindow
{
  return [projectWindow isKeyWindow];
}

- (BOOL)makeFirstResponder:(NSResponder *)aResponder
{
  firstResponder = aResponder;
  [projectWindow makeFirstResponder:firstResponder];

  return YES;
}

- (void)windowDidBecomeKey:(NSNotification *)aNotification
{
  [projectWindow makeMainWindow];
  //  [projectWindow makeFirstResponder:(NSResponder *)firstResponder];

  /*  PCLogInfo(self, @"windowDidBecomeKey: activeSubproject %@",
   [[project activeSubproject] projectName]);*/

  if ([[project projectManager] rootActiveProject] != project)
  {
    if ([project activeSubproject] != nil)
    {
      [[project projectManager]
       setActiveProject:[project activeSubproject]];
    }
    else
    {
      [[project projectManager] setActiveProject:project];
    }
  }

  // Workaround
  if ([projectWindow isDocumentEdited])
  {
    [projectWindow setDocumentEdited:NO];
    [projectWindow setDocumentEdited:YES];
  }
}

- (void)windowDidResignKey:(NSNotification *)aNotification
{
  //  [projectWindow makeFirstResponder:nil];
}

- (void)windowDidBecomeMain:(NSNotification *)aNotification
{
}

- (BOOL)windowShouldClose:(id)sender
{
  return [project close:self];
}

- (void)windowWillClose:(NSNotification *)aNotification
{
}

- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window
{
  id responder;

  responder = [window firstResponder];
  if ([responder conformsToProtocol: @protocol(CodeEditorView)])
  {
    return [(id<NSWindowDelegate>)[responder editor] windowWillReturnUndoManager:window];
  }
  return nil;
}

// ============================================================================
// ==== SplitView delegate
// ============================================================================

// Sidebar: source outline above the optional loaded-files list.
- (void)resizeVerticalSubiewsWithOldSize:(NSSize)oldSize
{
  NSSize size = [v_split bounds].size;
  NSArray *views = [v_split subviews];
  if ([views count] < 2)
  {
    [browserView setFrame:NSMakeRect(0,0,size.width,size.height)];
    return;
  }
  NSView *loaded = [views objectAtIndex:1];
  CGFloat divider = [v_split dividerThickness];
  CGFloat loadedHeight = [loaded frame].size.height;
  if (loadedHeight <= 0) loadedHeight = 140;
  loadedHeight = MIN(MAX(80,loadedHeight),size.height * 0.4);
  CGFloat outlineHeight = MAX(0,size.height - divider - loadedHeight);
  BOOL flipped = [v_split isFlipped];
  [browserView setFrame:NSMakeRect(0,flipped ? 0 : loadedHeight + divider,size.width,outlineHeight)];
  [loaded setFrame:NSMakeRect(0,flipped ? outlineHeight + divider : 0,size.width,loadedHeight)];
}

// Main split: keep the sidebars at their last widths and resize the editor.
- (void)resizeHorizontalSubiewsWithOldSize:(NSSize)oldSize
{
  if (!v_split || !contentSplit) return;
  NSSize size = [h_split bounds].size;
  CGFloat divider = [h_split dividerThickness];
  BOOL navigator = [self isNavigatorVisible];
  BOOL inspector = fileInspectorArea && [fileInspectorArea superview] == h_split;
  CGFloat available = size.width - (navigator + inspector) * divider;
  CGFloat left = 0, right = 0;
  if (navigator)
  {
    CGFloat width = NSWidth([v_split frame]);
    left = MIN(MAX(160, width > 0 ? width : 240), MAX(100, available - 220 - (inspector ? 180 : 0)));
    [v_split setFrame:NSMakeRect(0, 0, left, size.height)];
    [self resizeVerticalSubiewsWithOldSize:NSZeroSize];
    _splitViewsRestored = YES;
  }
  if (inspector)
  {
    CGFloat width = NSWidth([fileInspectorArea frame]);
    right = MIN(MAX(180, width > 0 ? width : 300), MAX(0, available - left - 220));
    [fileInspectorArea setFrame:NSMakeRect(size.width - right, 0, right, size.height)];
  }
  [contentSplit setFrame:NSMakeRect(left + (navigator ? divider : 0), 0,
                                    MAX(0, available - left - right), size.height)];
  [self resizeContentSubviews];
}

// Content: the editor takes what the bottom area leaves.
- (void)resizeContentSubviews
{
  if (!contentSplit || !editorArea) return;
  NSSize size = [contentSplit bounds].size;
  if (![self isBottomAreaVisible])
  {
    [editorArea setFrame:NSMakeRect(0,0,size.width,size.height)];
    return;
  }
  CGFloat divider = [contentSplit dividerThickness];
  CGFloat height = [bottomView frame].size.height;
  if (height <= 0 || [bottomView frame].size.width <= 0) height = bottomHeight;
  height = MAX(0,MIN(MAX(80,height),size.height - divider - 120));
  CGFloat editorHeight = MAX(0,size.height - divider - height);
  BOOL flipped = [contentSplit isFlipped];
  [editorArea setFrame:NSMakeRect(0,flipped ? 0 : height + divider,size.width,editorHeight)];
  [bottomView setFrame:NSMakeRect(0,flipped ? editorHeight + divider : 0,size.width,height)];
}

- (CGFloat)splitView:(NSSplitView *)split constrainMinCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
  if (split == contentSplit) return MAX(120,proposed);
  if (split != h_split) return MAX(80, proposed);
  if ([self isNavigatorVisible] && index == 0) return MAX(160, proposed);
  return MAX(NSMinX([contentSplit frame]) + 220, proposed);
}

- (CGFloat)splitView:(NSSplitView *)split constrainMaxCoordinate:(CGFloat)proposed ofSubviewAt:(NSInteger)index
{
  if (split != h_split) return MIN(proposed, NSHeight([split bounds]) - 80);
  if ([self isNavigatorVisible] && index == 0)
    return MIN(proposed, NSMinX([contentSplit frame]) + NSWidth([contentSplit frame]) - 220);
  return MIN(proposed, NSWidth([split bounds]) - 180);
}

- (void)         splitView:(NSSplitView *)sender
 resizeSubviewsWithOldSize:(NSSize)oldSize
{
  if (sender == contentSplit)
  {
    [self resizeContentSubviews];
  }
  else if (sender == v_split)
  {
    [self resizeVerticalSubiewsWithOldSize:oldSize];
  }
  else
  {
    [self resizeHorizontalSubiewsWithOldSize:oldSize];
  }

  return;
}

@end

@implementation PCProjectWindow (Restoration)

// ============================================================================
// ==== Window restoration
// ============================================================================

// The path that reopens the project: the .xcodeproj or the project directory.
- (NSString *)_restorablePath
{
  NSString *sourcePath = [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"];

  return sourcePath ?: [project projectPath];
}

+ (void)restoreWindowWithIdentifier:(NSString *)identifier
                              state:(NSCoder *)state
                  completionHandler:(PCWindowRestorationHandler)completionHandler
{
  NSString         *path = [state decodeObjectOfClass:[NSString class]
                                               forKey:PCRestorableProjectPathKey];
  id               delegate = [NSApp delegate];
  PCProjectManager *manager = nil;
  PCProject        *restored = nil;

  if ([delegate respondsToSelector:@selector(projectManager)])
  {
    manager = [delegate projectManager];
  }
  // Older startup code created and opened this sample automatically.
  NSString *samplePath = [[NSHomeDirectory() stringByAppendingPathComponent:@"PCExample"] stringByStandardizingPath];
  if ([path length] > 0 && ![[path stringByStandardizingPath] isEqualToString:samplePath]
      && [[NSFileManager defaultManager] fileExistsAtPath:path])
  {
    restored = [manager openProjectAt:path makeActive:YES];
  }
  if (restored == nil)
  {
    PCCallRestorationHandler(completionHandler, nil,
                             [NSError errorWithDomain:NSCocoaErrorDomain
                                                 code:NSFileReadNoSuchFileError
                                             userInfo:nil]);
    return;
  }
  PCCallRestorationHandler(completionHandler, [[restored projectWindow] window], nil);
}

- (void)window:(NSWindow *)window willEncodeRestorableState:(NSCoder *)state
{
  PCProjectEditor *editorManager = [project projectEditor];
  id<CodeEditor>  activeEditor = [editorManager activeEditor];
  NSMutableArray  *windowedFiles = [NSMutableArray array];
  NSEnumerator    *enumerator = [[editorManager allEditors] objectEnumerator];
  id<CodeEditor>  editor;

  [state encodeObject:[self _restorablePath] forKey:PCRestorableProjectPathKey];
  if (activeEditor != nil && ![activeEditor isWindowed] && [activeEditor path] != nil)
  {
    [state encodeObject:[activeEditor path] forKey:PCRestorableActiveFileKey];
  }
  while ((editor = [enumerator nextObject]) != nil)
  {
    if ([editor isWindowed] && [editor path] != nil)
    {
      [windowedFiles addObject:[editor path]];
    }
  }
  if ([windowedFiles count] > 0)
  {
    [state encodeObject:windowedFiles forKey:PCRestorableWindowedFilesKey];
  }
}

- (void)window:(NSWindow *)window didDecodeRestorableState:(NSCoder *)state
{
  PCProjectEditor *editorManager = [project projectEditor];
  NSFileManager   *fm = [NSFileManager defaultManager];
  NSString        *activeFile;
  NSArray         *windowedFiles;
  NSEnumerator    *enumerator;
  NSString        *file;

  activeFile = [state decodeObjectOfClass:[NSString class]
                                   forKey:PCRestorableActiveFileKey];
  windowedFiles = [state decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class],
                                                [NSString class], nil]
                                        forKey:PCRestorableWindowedFilesKey];
  if ([windowedFiles isKindOfClass:[NSArray class]])
  {
    enumerator = [windowedFiles objectEnumerator];
    while ((file = [enumerator nextObject]) != nil)
    {
      if ([file isKindOfClass:[NSString class]] && [fm fileExistsAtPath:file])
      {
        [editorManager openEditorForFilePath:file windowed:YES];
      }
    }
  }
  if ([activeFile isKindOfClass:[NSString class]] && [fm fileExistsAtPath:activeFile])
  {
    [editorManager openEditorForFilePath:activeFile windowed:NO];
  }
}

@end
