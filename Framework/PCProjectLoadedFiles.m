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
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCProjectWindow.h>

#import <ProjectCenter/PCLogController.h>

#import <Protocols/CodeEditor.h>
#import <ProjectCenter/PCProjectLoadedFiles.h>

#import "Modules/Preferences/Misc/PCMiscPrefs.h"
#import <GNUstepGUI/GSTabBar.h>
#import <ProjectCenter/PCEditorManager.h>
#import "PCXcodeProjectEditor.h"


// ============================================================================
// ==== Editor tabs
// ============================================================================

/* The represented object of each tab is the path to its file or project. */
@interface NSView (PCEditorTabVisibility)
- (void)updateEditorTabVisibility;
@end

@interface PCProjectLoadedFiles (TabBar) <GSTabBarDelegate>
- (void)_setTabPaths:(NSArray *)paths selected:(NSInteger)selected;
- (void)editorDidChangeEditedState:(NSNotification *)aNotif;
@end

@implementation PCProjectLoadedFiles

- (id)initWithProject:(PCProject *)aProj
{
  NSAssert(aProj, @"Project is mandatory!");

  PCLogStatus(self, @"init");

  if ((self = [super init]))
  {
    project = aProj;
    editedFiles = [[NSMutableArray alloc] init];
    projectSettingsEditors = [[NSMutableDictionary alloc] init];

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
  [tabBar setDelegate:nil];
  RELEASE(tabBar);
  RELEASE(editedFiles);
  RELEASE(projectSettingsEditors);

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
  [self _setTabPaths:[self editedFilesRep] selected:[filesList selectedRow]];
}

- (void)_selectRow:(NSInteger)row
{
  if (row < 0 || row >= [editedFiles count])
  {
    return;
  }
  [filesList selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  [tabBar selectItemAtIndex:row];
}

- (void)selectEditorTabForFile:(NSString *)path
{
  NSUInteger row = path ? [[self editedFilesRep] indexOfObject:path] : NSNotFound;
  if (row != NSNotFound)
  {
    [self _selectRow:row];
  }
}

- (void)tabClicked:(id)sender
{
  NSInteger row = [tabBar indexOfSelectedItem];

  if (row < 0 || row >= [editedFiles count])
  {
    return;
  }
  [self _selectRow:row];
  [self click:self];
}

- (void)openProjectSettingsAtPath:(NSString *)path
{
  if (![path length]) return;
  path = [path stringByStandardizingPath];
  if (![projectSettingsEditors objectForKey:path])
  {
    PCXcodeProjectEditor *editor = [[PCXcodeProjectEditor alloc] initWithProject:project];
    if (!editor) return;
    NSString *rootPath = [[[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"] stringByStandardizingPath];
    [editor setProjectPath:[path isEqual:rootPath] ? nil : path];
    [projectSettingsEditors setObject:editor forKey:path];
    RELEASE(editor);
    [editedFiles addObject:path];
    [self _reloadFiles];
  }
  [self _selectRow:[[self editedFilesRep] indexOfObject:path]];
  [self click:self];
}

- (PCXcodeProjectEditor *)projectSettingsEditorForView:(NSView *)view
{
  for (PCXcodeProjectEditor *editor in [projectSettingsEditors objectEnumerator])
  {
    if ([editor view] == view) return editor;
  }
  return nil;
}

- (void)closeFile:(NSString *)path
{
  PCXcodeProjectEditor *settings = [projectSettingsEditors objectForKey:path];
  if (settings)
  {
    PCProjectWindow *window = [project projectWindow];
    NSInteger row = [tabBar indexOfItemWithRepresentedObject:path];
    NSInteger selected = [tabBar indexOfSelectedItem];
    BOOL wasShown = [window customContentView] == [settings view];
    [editedFiles removeObject:path];
    [self _reloadFiles];
    if (wasShown)
    {
      [window showProjectEditor:self];
      if ([editedFiles count] > 0)
      {
        [self _selectRow:MIN(row, (NSInteger)[editedFiles count] - 1)];
        [self click:self];
      }
      else
      {
        [[project projectBrowser] setPath:nil];
      }
    }
    else if (selected != row)
    {
      [self _selectRow:selected > row ? selected - 1 : selected];
    }
    [projectSettingsEditors removeObjectForKey:path];
    return;
  }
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
    if (row >= 0) filePath = [[self editedFilesRep] objectAtIndex:row];
  }

  sortType = type;
  [self _reloadFiles];


  if (filePath)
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
  NSInteger row = [filesList selectedRow];
  if (row < 0 || row >= [editedFiles count]) return;

  NSString *path = [[self editedFilesRep] objectAtIndex:row];
  PCXcodeProjectEditor *settings = [projectSettingsEditors objectForKey:path];
  if (settings)
  {
    PCProjectWindow *window = [project projectWindow];
    if ([window customContentView] != [settings view])
    {
      [window setCustomContentView:[settings view]];
      [[project projectEditor] setActiveEditor:nil];
      [settings reload];
      [window makeFirstResponder:[settings targetOutlineView]];
    }
    [[project projectBrowser] selectXcodeProjectAtPath:path];
    return;
  }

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
    NSString *selectedPath = [[[tabBar selectedItem] representedObject] retain];
    [editedFiles removeObject:filePath];
    [self _reloadFiles];

    if (selectedPath && [projectSettingsEditors objectForKey:selectedPath])
    {
      [self _selectRow:[[self editedFilesRep] indexOfObject:selectedPath]];
    }
    else if ([editedFiles count] > 0)
    {
      filePath = [editedFiles objectAtIndex:0];
      for (NSString *path in editedFiles)
      {
        if ([projectSettingsEditors objectForKey:path] == nil)
        {
          filePath = path;
          break;
        }
      }
      [self _selectRow:[[self editedFilesRep] indexOfObject:filePath]];
      if ([projectSettingsEditors objectForKey:filePath]) [self click:self];
    }
    [selectedPath release];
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
      if ([projectSettingsEditors objectForKey:path])
      {
        [item setImage:[NSImage imageNamed:@"FileProject"]];
      }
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
    NSView *area = [tabBar superview];
    if ([area respondsToSelector:@selector(updateEditorTabVisibility)])
    {
      [area updateEditorTabVisibility];
    }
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
