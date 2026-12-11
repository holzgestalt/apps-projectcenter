/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2004 Free Software Foundation

 Authors: Philippe C.D. Robert
 Serg Stoyan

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
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectEditor.h>

#import <ProjectCenter/PCLogController.h>

#import <Protocols/CodeEditor.h>
#import <ProjectCenter/PCProjectLoadedFiles.h>

#import "Modules/Preferences/Misc/PCMiscPrefs.h"
#ifdef GNUSTEP
#import <GNUstepGUI/GSTabBar.h>
#import <ProjectCenter/PCEditorManager.h>
#endif


// ============================================================================
// ==== Editor tabs
// ============================================================================

#ifndef GNUSTEP
/* On Cocoa, the tabs above the editor are a segmented control, one segment
 * for each open file, which themes draw as their platform's tabs or linked buttons. The
 * control's identifier, PCEditorTabs, tells a theme that it is a tab bar. */
@interface PCEditorTabControl : NSSegmentedControl
{
  @public
  PCProjectLoadedFiles *files;   // not retained
  NSArray              *paths;
}
- (NSInteger)_segmentAtPoint:(NSPoint)point;
@end

@interface PCEditorTabBar : NSView
{
  @public
  PCEditorTabControl *control;
  NSBox              *separator;
  NSMutableArray     *closeButtons;
  NSInteger          hoveredTab;
}
- (void)setPaths:(NSArray *)paths selected:(NSInteger)index;
- (void)selectTabAtIndex:(NSInteger)index;
- (void)tile;
@end

static const CGFloat PCEditorTabBarHeight = 30;
static const CGFloat PCEditorTabMaxWidth = 200;
static const CGFloat PCEditorTabMinWidth = 60;

@implementation PCEditorTabControl

- (void)dealloc
{
  [paths release];
  [super dealloc];
}

- (NSInteger)_segmentAtPoint:(NSPoint)point
{
  NSInteger i;
  CGFloat   x = 0;

  for (i = 0; i < [self segmentCount]; i++)
  {
    x += [self widthForSegment:i];
    if (point.x < x)
    {
      return i;
    }
  }
  return -1;
}

- (NSString *)_pathForEvent:(NSEvent *)event
{
  NSInteger segment = [self _segmentAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];

  return segment >= 0 && segment < [paths count] ? [paths objectAtIndex:segment] : nil;
}

- (void)closeTab:(id)sender
{
  [files closeFile:[sender representedObject]];
}

- (void)closeOtherTabs:(id)sender
{
  [files closeFilesOtherThan:[sender representedObject]];
}

- (NSMenu *)menuForEvent:(NSEvent *)event
{
  NSString   *path = [self _pathForEvent:event];
  NSMenu     *menu;
  NSMenuItem *item;

  if (path == nil)
  {
    return [super menuForEvent:event];
  }
  menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  item = [menu addItemWithTitle:@"Close Tab" action:@selector(closeTab:) keyEquivalent:@""];
  [item setTarget:self];
  [item setRepresentedObject:path];
  item = [menu addItemWithTitle:@"Close Other Tabs" action:@selector(closeOtherTabs:) keyEquivalent:@""];
  [item setTarget:self];
  [item setRepresentedObject:path];
  [item setEnabled:[paths count] > 1];
  return menu;
}

/* A middle click closes the tab, as in browsers. */
- (void)otherMouseUp:(NSEvent *)event
{
  NSString *path = [self _pathForEvent:event];

  if ([event buttonNumber] == 2 && path != nil)
  {
    [files closeFile:path];
    return;
  }
  [super otherMouseUp:event];
}

@end

@implementation PCEditorTabBar

- (id)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame]))
  {
    [self setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    control = [[PCEditorTabControl alloc] initWithFrame:NSMakeRect(6, 3, 100, 24)];
    [control setIdentifier:@"PCEditorTabs"];
    [[control cell] setTrackingMode:NSSegmentSwitchTrackingSelectOne];
    [control setSegmentCount:0];
    [self addSubview:control];
    separator = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), 1)];
    [separator setBoxType:NSBoxSeparator];
    [separator setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
    [self addSubview:separator];
    closeButtons = [NSMutableArray new];
    hoveredTab = -1;
  }
  return self;
}

- (void)dealloc
{
  [control release];
  [separator release];
  [closeButtons release];
  [super dealloc];
}

/* Each tab's close button, at its start. On Cocoa it shows on the selected
 * tab and the one under the mouse, as in Xcode; GNUstep views have no
 * tracking areas, so there it always shows. */
- (NSButton *)_newCloseButton
{
  NSButton *button = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)];
  NSImage  *image = nil;

#ifndef GNUSTEP
  image = [NSImage imageWithSystemSymbolName:@"xmark" accessibilityDescription:@"Close"];
  image = [image imageWithSymbolConfiguration:
           [NSImageSymbolConfiguration configurationWithPointSize:9 weight:NSFontWeightSemibold]];
#else
  image = [NSImage imageNamed:NSImageNameStopProgressTemplate];
#endif
  [button setBordered:NO];
  [button setButtonType:NSButtonTypeMomentaryChange];
  if (image)
  {
    [button setImage:image];
    [button setImagePosition:NSImageOnly];
  }
  else
  {
    [button setTitle:@"\u00D7"];
  }
  [button setToolTip:@"Close Tab"];
  [button setTarget:self];
  [button setAction:@selector(closeTabButton:)];
  return button;
}

- (void)closeTabButton:(id)sender
{
  NSInteger index = [closeButtons indexOfObjectIdenticalTo:sender];

  if (index != NSNotFound && index < [control->paths count])
  {
    [control->files closeFile:[control->paths objectAtIndex:index]];
  }
}

- (void)_updateCloseButtons
{
  NSInteger i;

  for (i = 0; i < [closeButtons count]; i++)
  {
#ifdef GNUSTEP
    [[closeButtons objectAtIndex:i] setHidden:NO];
#else
    [[closeButtons objectAtIndex:i] setHidden:i != [control selectedSegment] && i != hoveredTab];
#endif
  }
}

#ifndef GNUSTEP
- (void)updateTrackingAreas
{
  for (NSTrackingArea *area in [self trackingAreas])
  {
    [self removeTrackingArea:area];
  }
  [self addTrackingArea:[[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                      options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited
                                                              | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                        owner:self
                                                     userInfo:nil] autorelease]];
  [super updateTrackingAreas];
}

- (void)mouseMoved:(NSEvent *)event
{
  NSPoint   point = [control convertPoint:[event locationInWindow] fromView:nil];
  NSInteger tab = NSPointInRect(point, [control bounds]) ? [control _segmentAtPoint:point] : -1;

  if (tab != hoveredTab)
  {
    hoveredTab = tab;
    [self _updateCloseButtons];
  }
}

- (void)mouseExited:(NSEvent *)event
{
  hoveredTab = -1;
  [self _updateCloseButtons];
}
#endif

- (void)tile
{
  NSInteger count = [control segmentCount];
  CGFloat   available = NSWidth([self bounds]) - 12;
  CGFloat   width = count ? floor(available / count) : 0;
  NSInteger i;

  width = MAX(PCEditorTabMinWidth, MIN(PCEditorTabMaxWidth, width));
  for (i = 0; i < count; i++)
  {
    [control setWidth:width forSegment:i];
  }
  [control sizeToFit];
  [control setFrameOrigin:NSMakePoint(6, floor((NSHeight([self bounds]) - NSHeight([control frame])) / 2))];

  /* One close button for each tab, above the control. */
  while ([closeButtons count] > count)
  {
    [[closeButtons lastObject] removeFromSuperview];
    [closeButtons removeLastObject];
  }
  while ([closeButtons count] < count)
  {
    NSButton *button = [self _newCloseButton];

    [closeButtons addObject:button];
    [self addSubview:button positioned:NSWindowAbove relativeTo:control];
    [button release];
  }
  {
    NSRect  frame = [control frame];
    CGFloat x = NSMinX(frame);

    for (i = 0; i < count; i++)
    {
      NSButton *button = [closeButtons objectAtIndex:i];

      [button setFrame:NSMakeRect(x + 5, NSMidY(frame) - 8, 16, 16)];
      x += [control widthForSegment:i];
    }
  }
  [self _updateCloseButtons];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize
{
  [super resizeSubviewsWithOldSize:oldSize];
  [self tile];
}

- (void)setPaths:(NSArray *)paths selected:(NSInteger)index
{
  NSInteger i;
  BOOL      wasHidden = [self isHidden];

  ASSIGN(control->paths, paths);
  [control setSegmentCount:[paths count]];
  for (i = 0; i < [paths count]; i++)
  {
    NSString *path = [paths objectAtIndex:i];

    [control setLabel:[path lastPathComponent] forSegment:i];
    [[control cell] setToolTip:path forSegment:i];
  }
  [self tile];
  [self selectTabAtIndex:index];
  /* Shown while files are open; the editor area makes room for it. */
  [self setHidden:[paths count] == 0];
  if (wasHidden != [self isHidden])
  {
    [[self superview] resizeSubviewsWithOldSize:[[self superview] bounds].size];
  }
  [self setNeedsDisplay:YES];
}

- (void)selectTabAtIndex:(NSInteger)index
{
  if (index >= 0 && index < [control segmentCount])
  {
    [control setSelectedSegment:index];
  }
  [self _updateCloseButtons];
}

@end
#endif

#ifdef GNUSTEP
/* On GNUstep, the tabs above the editor are a GSTabBar, which the theme
 * shows as its platform's tabs (AdwTabBar, GtkNotebook). Each tab's
 * represented object is its file's path. */
@interface PCProjectLoadedFiles (TabBar) <GSTabBarDelegate>
- (void)_setTabPaths:(NSArray *)paths selected:(NSInteger)selected;
- (void)editorDidChangeEditedState:(NSNotification *)aNotif;
@end
#endif

@implementation PCProjectLoadedFiles

- (id)initWithProject:(PCProject *)aProj
{
  NSAssert(aProj, @"Project is mandatory!");

  PCLogStatus(self, @"init");

  if ((self = [super init]))
  {
    project = aProj;
    editedFiles = [[NSMutableArray alloc] init];

    // Column
    filesColumn = [(NSTableColumn *)[NSTableColumn alloc]
                   initWithIdentifier:@"Files List"];
    [filesColumn setEditable:NO];

    // Table
    filesList = [[NSTableView alloc]
                 initWithFrame:NSMakeRect(0,0,160,128)];
    [filesList setAllowsMultipleSelection:NO];
    [filesList setAllowsColumnReordering:NO];
    [filesList setAllowsColumnResizing:NO];
    [filesList setAllowsEmptySelection:YES];
    [filesList setAllowsColumnSelection:NO];
    [filesList setCornerView:nil];
    [filesList setHeaderView:nil];
    [filesList addTableColumn:filesColumn];
    [filesList setDataSource:self];
    [filesList setGridStyleMask:NSTableViewGridNone];
    [filesList setTarget:self];
    [filesList setDoubleAction:@selector(doubleClick:)];
    [filesList setAction:@selector(click:)];

    // Scrollview
    filesScroll = [[NSScrollView alloc] initWithFrame:
                   NSMakeRect (0, 0, 80, 128)];
    [filesScroll setDocumentView:filesList];
    [filesScroll setHasHorizontalScroller:NO];
    [filesScroll setHasVerticalScroller:YES];
    [filesScroll setBorderType:NSNoBorder];

    // Tabs
#ifdef GNUSTEP
    tabBar = [[GSTabBar alloc] initWithFrame:NSMakeRect(0, 0, 400, [GSTabBar defaultHeight])];
    [tabBar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [tabBar setDelegate:self];
    [tabBar setTarget:self];
    [tabBar setAction:@selector(tabClicked:)];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(editorDidChangeEditedState:)
                                                 name:PCEditorDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(editorDidChangeEditedState:)
                                                 name:PCEditorDidSaveNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(editorDidChangeEditedState:)
                                                 name:PCEditorDidRevertNotification
                                               object:nil];
#else
    tabBar = [[PCEditorTabBar alloc] initWithFrame:NSMakeRect(0, 0, 400, PCEditorTabBarHeight)];
    tabBar->control->files = self;
    [tabBar->control setTarget:self];
    [tabBar->control setAction:@selector(tabClicked:)];
#endif
    [tabBar setHidden:YES];

    sortType = PHSortByTime;

    [self _reloadFiles];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(fileDidOpen:)
     name:PCEditorDidOpenNotification
     object:nil];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(fileDidClose:)
     name:PCEditorDidCloseNotification
     object:nil];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(editorDidBecomeActive:)
     name:PCEditorDidBecomeActiveNotification
     object:nil];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(editorDidChangeFileName:)
     name:PCEditorDidChangeFileNameNotification
     object:nil];
  }

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog (@"PCProjectLoadedFiles: dealloc");
#endif

  [[NSNotificationCenter defaultCenter] removeObserver:self];

  RELEASE(filesColumn);
  RELEASE(filesList);
  RELEASE(filesScroll);
#ifdef GNUSTEP
  [tabBar setDelegate:nil];
#else
  tabBar->control->files = nil;
#endif
  RELEASE(tabBar);
  RELEASE(editedFiles);

  [super dealloc];
}

- (NSView *)componentView
{
  return filesScroll;
}

- (NSView *)tabBarView
{
  return tabBar;
}

/* The list and the tabs show the same files, in the same order, with the
 * same one selected. */
- (void)_reloadFiles
{
  [filesList reloadData];
#ifdef GNUSTEP
  [self _setTabPaths:[self editedFilesRep] selected:[filesList selectedRow]];
#else
  [tabBar setPaths:[self editedFilesRep] selected:[filesList selectedRow]];
#endif
}

- (void)_selectRow:(NSInteger)row
{
  if (row < 0 || row >= [editedFiles count])
  {
    return;
  }
  [filesList selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
#ifdef GNUSTEP
  [tabBar selectItemAtIndex:row];
#else
  [tabBar selectTabAtIndex:row];
#endif
}

- (void)tabClicked:(id)sender
{
#ifdef GNUSTEP
  NSInteger row = [tabBar indexOfSelectedItem];
#else
  NSInteger row = [tabBar->control selectedSegment];
#endif

  if (row < 0 || row >= [editedFiles count])
  {
    return;
  }
  [self _selectRow:row];
  [self click:self];
}

- (void)closeFile:(NSString *)path
{
  [[project projectEditor] closeEditorForFile:path];
}

- (void)closeFilesOtherThan:(NSString *)path
{
  for (NSString *file in [NSArray arrayWithArray:editedFiles])
  {
    if (![file isEqualToString:path])
    {
      [self closeFile:file];
    }
  }
}

- (NSArray *)editedFilesRep
{
  if (sortType == PHSortByName)
  {
    NSArray *sortedArray = nil;

    sortedArray = [editedFiles
                   sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];

    return sortedArray;
  }

  return editedFiles;
}

- (void)setSortType:(PHSortType)type
{
  NSInteger      row;
  NSString *filePath = nil;

  if ([editedFiles count] > 0)
  {
    row = [filesList selectedRow];
    filePath = [[self editedFilesRep] objectAtIndex:row];
  }

  sortType = type;
  [self _reloadFiles];


  if ([editedFiles count] > 0)
  {
    row = [[self editedFilesRep] indexOfObject:filePath];
    [self _selectRow:row];
  }
}

- (void)setSortByTime
{
  [self setSortType:PHSortByTime];
}

- (void)setSortByName
{
  [self setSortType:PHSortByName];
}

- (void)selectNextFile
{
  NSInteger row = [filesList selectedRow];

  if (row == ([filesList numberOfRows]-1))
  {
    [self _selectRow:0];
  }
  else
  {
    [self _selectRow:row+1];
  }
  [self click:self];
}

- (void)selectPreviousFile
{
  NSInteger row = [filesList selectedRow];

  if (row == 0)
  {
    [self _selectRow:[filesList numberOfRows]-1];
  }
  else
  {
    [self _selectRow:row-1];
  }
  [self click:self];
}

- (void)click:(id)sender
{
  NSInteger       row = [filesList selectedRow];
  NSString  *path = [[self editedFilesRep] objectAtIndex:row];

  [[project projectEditor] orderFrontEditorForFile:path];
}

- (void)doubleClick:(id)sender
{
  // TODO: Open separate editor window for file
  //  PCLogInfo(self, @"ProjectLoadedFiles doubleClick received");
}

// ===========================================================================
// ==== Notifications
// ===========================================================================

- (void)fileDidOpen:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];
  NSString       *filePath = nil;
  NSInteger            row;

  if ([editor editorManager] != [project projectEditor])
  {
    PCLogWarning(self, @"File opened from other project");
    return;
  }

  //  PCLogInfo(self, @"File did open in project %@", [project projectName]);

  filePath = [editor path];

  /* Like tabs, the files keep their order: a new one is added at the end. */
  if ([editedFiles containsObject:filePath] == NO)
  {
    [editedFiles addObject:filePath];
  }
  [self _reloadFiles];

  row = [[self editedFilesRep] indexOfObject:filePath];
  [self _selectRow:row];

  //  PCLogInfo(self, @"fileDidOpen.END");
}

- (void)fileDidClose:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];
  NSString       *filePath = [editor path];

  if ([editor editorManager] != [project projectEditor])
  {
    PCLogWarning(self, @"File from other project closed");
    return;
  }

  if ([editedFiles containsObject:filePath] == YES)
  {
    [editedFiles removeObject:filePath];
    [self _reloadFiles];

    if ([editedFiles count] > 0)
    {
      NSUInteger row;

      filePath = [editedFiles objectAtIndex:0];
      row = [[self editedFilesRep] indexOfObject:filePath];
      [self _selectRow:row];
    }
  }
}

- (void)editorDidBecomeActive:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];
  NSString       *filePath = nil;
  NSUInteger       index;
  NSUInteger       filesCount;

  if ([editor editorManager] != [project projectEditor])
  {
    return;
  }

  if ((filesCount = [editedFiles count]) > 0)
  {
    filePath = [editor path];
    index = [[self editedFilesRep] indexOfObject:filePath];
    if (index < filesCount)
    {
      [self _selectRow:index];
    }
  }
}

- (void)editorDidChangeFileName:(NSNotification *)aNotif
{
  NSDictionary   *_editorDict = [aNotif object];
  id<CodeEditor> _editor = [_editorDict objectForKey:@"Editor"];
  NSString       *_oldFileName = nil;
  NSString       *_newFileName = nil;
  NSUInteger       index;

  if ([_editor editorManager] != [project projectEditor])
  {
    return;
  }

  _oldFileName = [_editorDict objectForKey:@"OldFile"];
  _newFileName = [_editorDict objectForKey:@"NewFile"];
  if ([editedFiles count] > 0)
  {
    index = [editedFiles indexOfObject:_oldFileName];
    [editedFiles replaceObjectAtIndex:index withObject:_newFileName];
    [self _reloadFiles];
    [self _selectRow:index];
  }
}

@end

@implementation PCProjectLoadedFiles (LoadedFilesTableDelegate)

- (NSInteger)numberOfRowsInTableView: (NSTableView *)aTableView
{
  if (aTableView != filesList)
  {
    return 0;
  }

  return [editedFiles count];
}

- (id)            tableView: (NSTableView *)aTableView
  objectValueForTableColumn: (NSTableColumn *)aTableColumn
                        row: (NSInteger)rowIndex
{
  if (aTableView != filesList)
  {
    return nil;
  }

  if (sortType == PHSortByName)
  {
    NSArray *sortedArray = nil;

    sortedArray = [editedFiles
                   sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)];

    return [[sortedArray objectAtIndex:rowIndex] lastPathComponent];
  }

  return [[editedFiles objectAtIndex:rowIndex] lastPathComponent];
}

- (void) tableView:(NSTableView *)aTableView
    setObjectValue:anObject
    forTableColumn:(NSTableColumn *)aTableColumn
               row:(NSInteger)rowIndex
{
  /*  NSString *path = nil;
   NSParameterAssert (rowIndex >= 0 && rowIndex < [editedFiles count]);

   [editedFiles removeObjectAtIndex:rowIndex];
   [editedFiles insertObject:anObject atIndex:rowIndex];

   path =
   [filesPath removeObjectAtIndex:rowIndex];
   [filesPath insertObject:[editor path] atIndex:rowIndex];*/
}

@end


#ifdef GNUSTEP
@implementation PCProjectLoadedFiles (TabBar)

/* The tabs show the paths in order, with the same one selected as the list.
 * Tabs of files that stay open are kept, so their state is kept too. */
- (void)_setTabPaths:(NSArray *)paths selected:(NSInteger)selected
{
  BOOL       wasHidden = [tabBar isHidden];
  NSUInteger i;

  for (i = [tabBar numberOfItems]; i > 0; i--)
  {
    if (![paths containsObject:[[tabBar itemAtIndex:i - 1] representedObject]])
    {
      [tabBar removeItemAtIndex:i - 1];
    }
  }
  for (i = 0; i < [paths count]; i++)
  {
    NSString   *path = [paths objectAtIndex:i];
    NSUInteger index = [tabBar indexOfItemWithRepresentedObject:path];

    if (index == NSNotFound)
    {
      GSTabBarItem   *item = [GSTabBarItem itemWithTitle:[path lastPathComponent]];
      id<CodeEditor> editor = [[project projectEditor] activeEditor];

      [item setToolTip:path];
      [item setRepresentedObject:path];
      if ([[editor path] isEqualToString:path])
      {
        [item setEdited:[editor isEdited]];
      }
      [tabBar insertItem:item atIndex:i];
    }
    else if (index != i)
    {
      [tabBar moveItemAtIndex:index toIndex:i];
    }
  }
  /* Dragging tabs changes the order of the files, which only has a meaning
   * while they are sorted by time. */
  [tabBar setAllowsReordering:sortType == PHSortByTime];
  [tabBar selectItemAtIndex:selected];
  /* Shown while files are open; the editor area makes room for it. */
  [tabBar setHidden:[paths count] == 0];
  if (wasHidden != [tabBar isHidden])
  {
    [[tabBar superview] resizeSubviewsWithOldSize:[[tabBar superview] bounds].size];
  }
}

/* Closing a tab closes the file's editor, which may ask to save it; the
 * tab goes when the editor has closed. */
- (BOOL)tabBar:(GSTabBar *)bar shouldCloseItem:(GSTabBarItem *)item
{
  [self closeFile:[item representedObject]];
  return NO;
}

- (void)tabBar:(GSTabBar *)bar
   didMoveItem:(GSTabBarItem *)item
     fromIndex:(NSUInteger)from
       toIndex:(NSUInteger)to
{
  NSString *path = RETAIN([item representedObject]);

  if (sortType == PHSortByTime && [editedFiles containsObject:path]
      && to < [editedFiles count])
  {
    [editedFiles removeObject:path];
    [editedFiles insertObject:path atIndex:to];
    [filesList reloadData];
    [filesList selectRowIndexes:[NSIndexSet indexSetWithIndex:to] byExtendingSelection:NO];
  }
  RELEASE(path);
}

- (void)editorDidChangeEditedState:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];
  NSUInteger     index;

  if (![editor conformsToProtocol:@protocol(CodeEditor)]
      || [editor editorManager] != [project projectEditor])
  {
    return;
  }
  index = [tabBar indexOfItemWithRepresentedObject:[editor path]];
  if (index != NSNotFound)
  {
    [[tabBar itemAtIndex:index] setEdited:[editor isEdited]];
  }
}

@end
#endif
