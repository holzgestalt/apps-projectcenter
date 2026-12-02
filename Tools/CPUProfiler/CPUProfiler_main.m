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

#import <AppKit/AppKit.h>
#import <limits.h>
#import "PCProfile.h"
#import "PCProfileRecorder.h"

@interface PCProfilerController : NSObject <NSApplicationDelegate, NSSplitViewDelegate,
  NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate>
{
  NSWindow *_window;
  NSTextField *_pidField;
  NSPopUpButton *_duration;
  NSPopUpButton *_runningApps;
  NSButton *_recordButton;
  NSTextField *_status;
  NSTextField *_stackTitle;
  NSOutlineView *_callTree;
  NSTableView *_stackTable;
  PCProfile *_profile;
  NSArray *_stack;
  BOOL _recording;
}
@end

static NSTextField *PCLabel(NSString *text, NSRect frame, BOOL heading)
{
  NSTextField *label = [[[NSTextField alloc] initWithFrame:frame] autorelease];
  [label setStringValue:text];
  [label setEditable:NO];
  [label setSelectable:NO];
  [label setBordered:NO];
  [label setDrawsBackground:NO];
  [label setFont:heading ? [NSFont boldSystemFontOfSize:13] : [NSFont systemFontOfSize:13]];
  [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
  return label;
}

static NSButton *PCButton(NSString *title, NSRect frame, id target, SEL action)
{
  NSButton *button = [[[NSButton alloc] initWithFrame:frame] autorelease];
  [button setTitle:title];
#ifdef GNUSTEP
  [button setBezelStyle:NSRoundedBezelStyle];
#else
  [button setBezelStyle:NSBezelStyleRounded];
#endif
  [button setTarget:target];
  [button setAction:action];
  return button;
}

static NSArray *PCRunningApps(void)
{
  NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
  NSMutableArray *runningApps = [NSMutableArray array];
  NSInteger ownPID = [[NSProcessInfo processInfo] processIdentifier];
#ifdef GNUSTEP
  for (NSDictionary *application in [workspace launchedApplications])
  {
    NSString *name = [application objectForKey:@"NSApplicationName"];
    NSInteger pid = [[application objectForKey:@"NSApplicationProcessIdentifier"] integerValue];
#else
  for (NSRunningApplication *application in [workspace runningApplications])
  {
    if ([application isTerminated] || [application activationPolicy] == NSApplicationActivationPolicyProhibited)
      continue;
    NSString *name = [application localizedName];
    NSInteger pid = [application processIdentifier];
#endif
    if ([name length] && pid > 0 && pid != ownPID)
      [runningApps addObject:[NSDictionary dictionaryWithObjectsAndKeys:name, @"name",
        [NSNumber numberWithInteger:pid], @"pid", nil]];
  }
  NSArray *order = [NSArray arrayWithObjects:
    [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES selector:@selector(localizedStandardCompare:)],
    [NSSortDescriptor sortDescriptorWithKey:@"pid" ascending:YES], nil];
  return [runningApps sortedArrayUsingDescriptors:order];
}

static NSTableColumn *PCAddColumn(NSTableView *table, NSString *identifier,
  NSString *title, CGFloat width, BOOL flexible)
{
  NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:identifier] autorelease];
  [[column headerCell] setStringValue:title];
  [[column dataCell] setLineBreakMode:NSLineBreakByTruncatingTail];
  [column setMinWidth:flexible ? 100 : width];
  [column setWidth:width];
  [column setEditable:NO];
  [column setResizingMask:NSTableColumnUserResizingMask |
    (flexible ? NSTableColumnAutoresizingMask : 0)];
  [table addTableColumn:column];
  return column;
}

static void PCAddMetricColumn(NSTableView *table, NSString *identifier, NSString *title, CGFloat width)
{
  NSTableColumn *column = PCAddColumn(table, identifier, title, width, NO);
  [[column dataCell] setAlignment:NSTextAlignmentRight];
}

static NSString *PCWeightPercent(unsigned long long weight, unsigned long long total)
{
  return total ? [NSString stringWithFormat:@"%.1f%%", 100.0 * weight / total] : @"";
}

static NSView *PCProfilerPane(NSTableView *table, NSTextField *title, NSRect frame)
{
  NSView *pane = [[[NSView alloc] initWithFrame:frame] autorelease];
  NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:
    NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame) - 30)] autorelease];
  [title setFrame:NSMakeRect(12, NSHeight(frame) - 24, NSWidth(frame) - 24, 18)];
  [title setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [scroll setHasVerticalScroller:YES];
  [scroll setHasHorizontalScroller:YES];
  [scroll setDocumentView:table];
  [table setUsesAlternatingRowBackgroundColors:YES];
  [table setRowHeight:21];
  [pane addSubview:title];
  [pane addSubview:scroll];
  return pane;
}

@implementation PCProfilerController

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [_window release];
  [_profile release];
  [_stack release];
  [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
  NSMenu *mainMenu = [[[NSMenu alloc] initWithTitle:@"CPU Profiler"] autorelease];
  NSMenuItem *appItem = [[[NSMenuItem alloc] initWithTitle:@"CPU Profiler"
    action:NULL keyEquivalent:@""] autorelease];
  NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"CPU Profiler"] autorelease];
  [appMenu addItemWithTitle:@"Quit CPU Profiler" action:@selector(terminate:) keyEquivalent:@"q"];
  [mainMenu addItem:appItem];
  [mainMenu setSubmenu:appMenu forItem:appItem];
  [NSApp setMainMenu:mainMenu];

  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1050, 620)
    styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
      NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
    backing:NSBackingStoreBuffered defer:NO];
  [_window setTitle:@"ProjectCenter CPU Profiler"];
  [_window setMinSize:NSMakeSize(780, 400)];
  [_window setReleasedWhenClosed:NO];
  NSView *content = [_window contentView];

  NSTextField *pidLabel = PCLabel(@"Process ID", NSMakeRect(16, 580, 76, 20), NO);
  _pidField = [[[NSTextField alloc] initWithFrame:NSMakeRect(94, 579, 84, 23)] autorelease];
#ifndef GNUSTEP
  [_pidField setAccessibilityLabel:@"Process ID"];
#endif
  [_pidField setToolTip:@"Enter the PID of a running process."];
  [_pidField setDelegate:self];
  _runningApps = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(183, 576, 238, 30)
    pullsDown:NO] autorelease];
  [_runningApps setTarget:self];
  [_runningApps setAction:@selector(selectRunningApp:)];
  [_runningApps setToolTip:@"Choose a running app to fill in its process ID."];
#ifndef GNUSTEP
  [_runningApps setAccessibilityLabel:@"Running Applications"];
#endif
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(runningAppsWillOpen:)
    name:NSPopUpButtonWillPopUpNotification object:_runningApps];

  NSTextField *durationLabel = PCLabel(@"Duration", NSMakeRect(434, 580, 65, 20), NO);
  _duration = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(500, 576, 97, 30) pullsDown:NO] autorelease];
  const NSInteger durations[] = {5, 10, 20, 30};
  for (NSUInteger index = 0; index < sizeof(durations) / sizeof(durations[0]); index++)
  {
    NSInteger seconds = durations[index];
    [_duration addItemWithTitle:[NSString stringWithFormat:@"%ld sec", (long)seconds]];
    [[_duration lastItem] setTag:seconds];
  }
  [_duration selectItemAtIndex:1];
  _recordButton = PCButton(@"Record", NSMakeRect(605, 575, 100, 32), self, @selector(record:));
  [_recordButton setKeyEquivalent:@"\r"];

  for (NSView *control in [NSArray arrayWithObjects:pidLabel, _pidField, _runningApps,
    durationLabel, _duration, _recordButton, nil])
  {
    [control setAutoresizingMask:NSViewMinYMargin];
    [content addSubview:control];
  }

  NSSplitView *split = [[[NSSplitView alloc] initWithFrame:NSMakeRect(0, 32, 1050, 530)] autorelease];
  [split setVertical:YES];
  [split setDividerStyle:NSSplitViewDividerStyleThin];
  [split setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [split setDelegate:self];

  CGFloat callTreeWidth = 695;
  CGFloat stackOffset = callTreeWidth + [split dividerThickness];
  CGFloat stackWidth = NSWidth([split bounds]) - stackOffset;
  _callTree = [[[NSOutlineView alloc] initWithFrame:NSMakeRect(0, 0, callTreeWidth, 500)] autorelease];
  [_callTree setIndentationPerLevel:8];
  [_callTree setAutoresizesOutlineColumn:NO];
  [_callTree setColumnAutoresizingStyle:NSTableViewNoColumnAutoresizing];
  PCAddMetricColumn(_callTree, @"weight", @"Weight", 66);
  PCAddMetricColumn(_callTree, @"self", @"Self", 62);
  PCAddMetricColumn(_callTree, @"percent", @"% Total", 49);
  [_callTree setOutlineTableColumn:PCAddColumn(_callTree, @"symbol", @"Symbol", 375, YES)];
  PCAddColumn(_callTree, @"image", @"Binary", 135, NO);
  [_callTree setDataSource:self];
  [_callTree setDelegate:self];
  [split addSubview:PCProfilerPane(_callTree, PCLabel(@"Call Tree", NSZeroRect, YES),
    NSMakeRect(0, 0, callTreeWidth, 530))];

  _stackTitle = PCLabel(@"Heaviest Stack Trace", NSZeroRect, YES);
  _stackTable = [[[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, stackWidth, 500)] autorelease];
  PCAddColumn(_stackTable, @"symbol", @"Symbol", stackWidth, YES);
  [_stackTable setColumnAutoresizingStyle:NSTableViewFirstColumnOnlyAutoresizingStyle];
  [_stackTable setDataSource:self];
  [_stackTable setDelegate:self];
  [split addSubview:PCProfilerPane(_stackTable, _stackTitle, NSMakeRect(stackOffset, 0, stackWidth, 530))];

  [content addSubview:split];
  [split adjustSubviews];
  [split setPosition:callTreeWidth ofDividerAtIndex:0];
  [self fitCallTreeSymbolColumn];

  _status = PCLabel(@"", NSMakeRect(16, 7, 1018, 20), NO);
  [_status setAutoresizingMask:NSViewWidthSizable];
  [content addSubview:_status];
  [self refreshRunningAppsSelectingProjectCenter:YES];
  [_status setStringValue:@"Choose a running app or enter a process ID."];
  [_window center];
  [_window makeKeyAndOrderFront:nil];
#ifndef GNUSTEP
  [NSApp activateIgnoringOtherApps:YES];
#endif
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application
{
  return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application
{
  if (_recording)
  {
    // Let the recorder flush its results and remove its working directory before quitting.
    [_window makeKeyAndOrderFront:nil];
    return NSTerminateCancel;
  }
  return NSTerminateNow;
}

- (CGFloat)splitView:(NSSplitView *)split constrainMinCoordinate:(CGFloat)coordinate
  ofSubviewAt:(NSInteger)divider
{
  return 530;
}

- (CGFloat)splitView:(NSSplitView *)split constrainMaxCoordinate:(CGFloat)coordinate
  ofSubviewAt:(NSInteger)divider
{
  return NSWidth([split bounds]) - 245;
}

- (void)splitViewDidResizeSubviews:(NSNotification *)notification
{
  [self fitCallTreeSymbolColumn];
}

- (NSInteger)targetPID
{
  NSString *input = [[_pidField stringValue]
    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  NSScanner *scanner = [NSScanner scannerWithString:input];
  long long pid = 0;
  if (![scanner scanLongLong:&pid] || ![scanner isAtEnd] || pid <= 0 ||
      pid > INT_MAX || pid == [[NSProcessInfo processInfo] processIdentifier])
    return 0;
  return (NSInteger)pid;
}

- (void)setTargetPID:(NSInteger)pid
{
  // A PID is an identifier. Keep thousands separators out of the editable value.
  [_pidField setStringValue:[NSString stringWithFormat:@"%ld", (long)pid]];
}

- (void)selectRunningAppForPID:(NSInteger)pid
{
  NSInteger index = [_runningApps indexOfItemWithTag:pid];
  [_runningApps selectItemAtIndex:index >= 0 ? index : 0];
}

- (void)refreshRunningAppsSelectingProjectCenter:(BOOL)selectProjectCenter
{
  NSArray *apps = PCRunningApps();
  [_runningApps removeAllItems];
  [_runningApps addItemWithTitle:[apps count] ? @"Running Applications" : @"No Running Applications"];
  [[_runningApps menu] setAutoenablesItems:NO];
  [[_runningApps lastItem] setEnabled:NO];

  NSInteger pid = [self targetPID];
  for (NSDictionary *app in apps)
  {
    NSString *name = [app objectForKey:@"name"];
    NSInteger appPID = [[app objectForKey:@"pid"] integerValue];
    [_runningApps addItemWithTitle:[NSString stringWithFormat:@"%@ (%ld)", name, (long)appPID]];
    [[_runningApps lastItem] setTag:appPID];
    if (selectProjectCenter && !pid && [name isEqualToString:@"ProjectCenter"])
    {
      pid = appPID;
      [self setTargetPID:pid];
    }
  }
  [self selectRunningAppForPID:pid];
}

- (void)runningAppsWillOpen:(NSNotification *)notification
{
  [self refreshRunningAppsSelectingProjectCenter:NO];
}

- (void)selectRunningApp:(NSPopUpButton *)sender
{
  NSInteger pid = [[sender selectedItem] tag];
  if (pid > 0)
    [self setTargetPID:pid];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
  [self selectRunningAppForPID:[self targetPID]];
}

- (void)record:(id)sender
{
  if (_recording)
    return;
  NSInteger pid = [self targetPID];
  if (!pid)
  {
    [_status setStringValue:@"Enter the PID of a running target process."];
    [_window makeFirstResponder:_pidField];
    return;
  }

  _recording = YES;
  [_recordButton setEnabled:NO];
  [_runningApps setEnabled:NO];
  [_pidField setEnabled:NO];
  [_duration setEnabled:NO];
  NSInteger seconds = [[_duration selectedItem] tag];
  [_status setStringValue:[NSString stringWithFormat:@"Recording process %ld for %ld seconds, then resolving symbols…",
    (long)pid, (long)seconds]];
  NSArray *request = [NSArray arrayWithObjects:[NSNumber numberWithInteger:pid],
    [NSNumber numberWithInteger:seconds], nil];
  [NSThread detachNewThreadSelector:@selector(recordOnWorker:) toTarget:self withObject:request];
}

- (void)recordOnWorker:(NSArray *)request
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  NSString *failure = nil;
  PCProfile *profile = PCRecordProfile([[request objectAtIndex:0] integerValue],
    [[request objectAtIndex:1] integerValue], &failure);
  [self performSelectorOnMainThread:@selector(recordingFinished:)
    withObject:profile ?: failure ?: @"The recording failed." waitUntilDone:NO];
  [pool drain];
}

- (void)recordingFinished:(id)result
{
  _recording = NO;
  [_recordButton setEnabled:YES];
  [_runningApps setEnabled:YES];
  [_pidField setEnabled:YES];
  [_duration setEnabled:YES];

  if (![result isKindOfClass:[PCProfile class]])
  {
    [_status setStringValue:@"Recording failed."];
    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    [alert setMessageText:@"Could not record CPU samples"];
    [alert setInformativeText:result];
    [alert runModal];
    return;
  }

  [_profile release];
  _profile = [result retain];
  [_callTree reloadData];
  [_callTree deselectAll:nil];
  // Expand the leading branch while preserving disclosure controls for the rest of the tree.
  for (PCProfileNode *node = [[[_profile root] children] firstObject]; [[node children] count];
       node = [[node children] firstObject])
    [_callTree expandItem:node];
  [self fitCallTreeSymbolColumn];
  [self updateHeaviestStack];

  NSUInteger samples = [_profile sampleCount];
  [_status setStringValue:samples ? [NSString stringWithFormat:@"%lu CPU samples captured.", (unsigned long)samples] :
    @"No CPU stacks captured. Record again while the target is working."];
}

- (void)fitCallTreeSymbolColumn
{
  NSScrollView *scroll = [_callTree enclosingScrollView];
  NSClipView *clipView = [scroll contentView];
  if (!clipView)
    return;

  NSTableColumn *symbol = [_callTree outlineTableColumn];
  CGFloat visibleWidth = MIN(NSWidth([clipView frame]), NSWidth([scroll bounds]));
  CGFloat fixedWidth = 0;
  for (NSTableColumn *column in [_callTree tableColumns])
    if (column != symbol)
      fixedWidth += [column width];

  [symbol setWidth:MAX([symbol minWidth], visibleWidth - fixedWidth)];
  NSSize size = [_callTree frame].size;
  size.width = fixedWidth + [symbol width];
  [_callTree setFrameSize:size];
}

- (NSInteger)outlineView:(NSOutlineView *)view numberOfChildrenOfItem:(id)item
{
  return [[(item ?: [_profile root]) children] count];
}

- (id)outlineView:(NSOutlineView *)view child:(NSInteger)index ofItem:(id)item
{
  return [[(item ?: [_profile root]) children] objectAtIndex:index];
}

- (BOOL)outlineView:(NSOutlineView *)view isItemExpandable:(id)item
{
  return [[item children] count] > 0;
}

- (id)outlineView:(NSOutlineView *)view objectValueForTableColumn:(NSTableColumn *)column
  byItem:(PCProfileNode *)node
{
  NSString *identifier = [column identifier];
  if ([identifier isEqualToString:@"symbol"])
    return [[node frame] symbol];
  if ([identifier isEqualToString:@"image"])
    return [[[node frame] image] lastPathComponent];
  if ([identifier isEqualToString:@"weight"])
    return [_profile displayWeight:[node weight]];
  if ([identifier isEqualToString:@"self"])
    return [_profile displayWeight:[node selfWeight]];
  return PCWeightPercent([node weight], [[_profile root] weight]);
}

- (void)displayFrame:(PCProfileFrame *)frame inCell:(NSCell *)cell
{
  CGFloat size = [NSFont systemFontSize];
  [cell setFont:[_profile isApplicationFrame:frame] ?
    [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size]];
}

- (void)outlineView:(NSOutlineView *)view willDisplayCell:(id)cell
  forTableColumn:(NSTableColumn *)column item:(PCProfileNode *)node
{
  [self displayFrame:[node frame] inCell:cell];
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification
{
  [self updateHeaviestStack];
}

- (void)updateHeaviestStack
{
  NSInteger row = [_callTree selectedRow];
  PCProfileNode *node = row >= 0 ? [_callTree itemAtRow:row] : [_profile root];
  [_stack release];
  _stack = [[node heaviestStack] retain];
  [_stackTable reloadData];
  if ([_stack count])
    [_stackTable scrollRowToVisible:0];
  [_stackTitle setStringValue:[_stack count] ?
    [NSString stringWithFormat:@"Heaviest Stack Trace  ·  %@%@", [_profile displayWeight:[node heaviestWeight]],
      [self stackWeightSuffix]] : @"Heaviest Stack Trace"];
}

- (NSString *)stackWeightSuffix
{
#ifdef GNUSTEP
  return @" samples";
#else
  return @"";
#endif
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)view
{
  return [_stack count];
}

- (void)tableView:(NSTableView *)view willDisplayCell:(id)cell
  forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  PCProfileNode *node = [_stack objectAtIndex:row];
  [self displayFrame:[node frame] inCell:cell];
}

- (id)tableView:(NSTableView *)view objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  PCProfileNode *node = [_stack objectAtIndex:row];
  return [[node frame] symbol];
}

@end

int main(int argc, const char **argv)
{
  NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
  [NSApplication sharedApplication];
  PCProfilerController *controller = [[PCProfilerController alloc] init];
  [NSApp setDelegate:controller];
  [NSApp run];
  [NSApp setDelegate:nil];
  [controller release];
  [pool drain];
  return 0;
}
