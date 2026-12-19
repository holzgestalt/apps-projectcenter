/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2002-2015 Free Software Foundation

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
#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCBundleManager.h>

#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectWindow.h>
#import "../Headers/ProjectCenter/PCProjectBrowser.h"
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCProjectLoadedFiles.h>

#import <ProjectCenter/PCLogController.h>

#define PCHistoryBarHeight 26.0
#define PCHistoryButtonWidth 32.0

@interface PCProjectEditor (CreateUI)

- (void) _createComponentView;

@end

@implementation PCProjectEditor (CreateUI)

- (void) _createComponentView
{
  NSRect     frame;
  NSTextView *textView;

  frame = NSMakeRect(0,0,562,248);
  _componentView = [[NSBox alloc] initWithFrame:frame];
  [_componentView setTitlePosition:NSNoTitle];
  [_componentView setTransparent:YES];
  [_componentView setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
  [_componentView setContentViewMargins:NSMakeSize(0.0,0.0)];

  frame = NSMakeRect (0, 0, 562, 40);
  _scrollView = [[NSScrollView alloc] initWithFrame:frame];
  [_scrollView setHasHorizontalScroller:NO];
  [_scrollView setHasVerticalScroller:YES];
  [_scrollView setBorderType:NSNoBorder];
  [_scrollView setAutoresizingMask:(NSViewWidthSizable|NSViewHeightSizable)];

  // This is a placeholder!
  frame = [[_scrollView contentView] frame];
  textView =   [[NSTextView alloc] initWithFrame:frame];
  [textView setMinSize:NSMakeSize (0, 0)];
  [textView setMaxSize:NSMakeSize(1e7, 1e7)];
  [textView setRichText:NO];
  [textView setEditable:NO];
  [textView setSelectable:YES];
  [textView setVerticallyResizable:YES];
  [textView setHorizontallyResizable:NO];
  [textView setAutoresizingMask:(NSViewWidthSizable|NSViewHeightSizable)];
  [[textView textContainer] setWidthTracksTextView:YES];
  [_scrollView setDocumentView:textView];
  RELEASE(textView);

  frame.size = NSMakeSize([_scrollView contentSize].width,1e7);
  [[textView textContainer] setContainerSize:frame.size];

  [_componentView setContentView:_scrollView];
  //  RELEASE(_scrollView);

  [_componentView sizeToFit];
}

@end

@implementation PCProjectEditor
// ===========================================================================
// ==== Initialisation
// ===========================================================================

- (id)init
{
  if ((self = [super init]))
  {
    PCLogStatus(self, @"[init]");
    _componentView = nil;
    _fileHistory = [[NSMutableArray alloc] init];
    _fileHistoryIndex = -1;
  }

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog (@"PCProjectEditor: dealloc");
#endif

  //  [[NSNotificationCenter defaultCenter] removeObserver:self];

  [_fileHistoryView removeFromSuperview];
  if (_componentView)
  {
    RELEASE(_scrollView);
    RELEASE(_componentView);
  }
  RELEASE(_embeddedEditor);
  RELEASE(_fileHistoryView);
  RELEASE(_fileHistory);

  //  RELEASE(_editorsDict);

  [super dealloc];
}

- (NSView *)componentView
{
  if (_componentView == nil)
  {
    [self _createComponentView];
  }

  return _componentView;
}

- (id<CodeEditor>)embeddedEditor
{
  return _embeddedEditor;
}

- (PCProject *)project
{
  return _project;
}

- (void)setProject:(PCProject *)aProject
{
  _project = aProject;
}

// ===========================================================================
// ==== File navigation history
// ===========================================================================

- (NSInteger)_historyIndexFromIndex:(NSInteger)index direction:(NSInteger)direction
{
  NSString *currentPath = _fileHistoryIndex >= 0
    ? [_fileHistory objectAtIndex:_fileHistoryIndex] : nil;

  for (index += direction;
       index >= 0 && index < (NSInteger)[_fileHistory count];
       index += direction)
  {
    NSString *path = [_fileHistory objectAtIndex:index];
    id<CodeEditor> editor = [self editorForFile:path];

    if (![path isEqual:currentPath]
        && ((editor != nil && ![editor isWindowed])
            || [[NSFileManager defaultManager] fileExistsAtPath:path]))
    {
      return index;
    }
  }
  return -1;
}

- (void)_updateFileHistoryButtons
{
  [_historyBackButton setEnabled:([self _historyIndexFromIndex:_fileHistoryIndex direction:-1] >= 0)];
  [_historyForwardButton setEnabled:([self _historyIndexFromIndex:_fileHistoryIndex direction:1] >= 0)];
}

- (void)_recordFileHistory:(NSString *)path
{
  NSUInteger next;

  if (_navigatingFileHistory || [path length] == 0
      || (_fileHistoryIndex >= 0 && [[_fileHistory objectAtIndex:_fileHistoryIndex] isEqual:path]))
  {
    return;
  }

  next = _fileHistoryIndex + 1;
  if (next < [_fileHistory count])
  {
    [_fileHistory removeObjectsInRange:NSMakeRange(next, [_fileHistory count] - next)];
  }
  [_fileHistory addObject:[[path copy] autorelease]];
  _fileHistoryIndex = next;
}

- (void)_navigateFileHistory:(NSInteger)direction
{
  NSInteger index = [self _historyIndexFromIndex:_fileHistoryIndex direction:direction];

  _navigatingFileHistory = YES;
  @try
  {
    while (index >= 0)
    {
      NSString *path = [_fileHistory objectAtIndex:index];
      id<CodeEditor> editor = [self editorForFile:path];

      if (editor != nil && ![editor isWindowed])
      {
        [self orderFrontEditorForFile:path];
      }
      else
      {
        editor = [self openEditorForFilePath:path windowed:NO];
      }

      if (editor != nil && _embeddedEditor == editor)
      {
        _fileHistoryIndex = index;
        break;
      }

      // Remove entries that can no longer be opened and try the next file.
      [_fileHistory removeObjectAtIndex:index];
      if (index < _fileHistoryIndex)
      {
        _fileHistoryIndex--;
      }
      index = [self _historyIndexFromIndex:_fileHistoryIndex direction:direction];
    }
  }
  @finally
  {
    _navigatingFileHistory = NO;
    [self _updateFileHistoryButtons];
  }
}

- (void)goBack:(id)sender
{
  [self _navigateFileHistory:-1];
}

- (void)goForward:(id)sender
{
  [self _navigateFileHistory:1];
}

- (NSButton *)_historyButtonAtX:(CGFloat)x
                          image:(NSString *)imageName
                          title:(NSString *)title
                        toolTip:(NSString *)toolTip
                         action:(SEL)action
{
  NSButton *button = [[[NSButton alloc] initWithFrame:
                       NSMakeRect(x, 0, PCHistoryButtonWidth, PCHistoryBarHeight)] autorelease];
  NSImage *image = [NSImage imageNamed:imageName];

  [button setBordered:NO];
  if (image != nil)
  {
    [button setImage:image];
    [button setImagePosition:NSImageOnly];
  }
  else
  {
    [button setTitle:title];
  }
  [button setToolTip:toolTip];
  [button setTarget:self];
  [button setAction:action];
  [_fileHistoryView addSubview:button];
  return button;
}

- (void)_showEmbeddedEditor:(id<CodeEditor>)editor
{
  NSView *content;

  [self componentView];
  if (_embeddedEditor == editor)
  {
    return;
  }

  if (_fileHistoryView == nil)
  {
    _fileHistoryView = [[NSView alloc] initWithFrame:
                        NSMakeRect(0, 0, 2 * PCHistoryButtonWidth, PCHistoryBarHeight)];
    [_fileHistoryView setAutoresizingMask:NSViewMaxXMargin | NSViewMinYMargin];
    _historyBackButton = [self _historyButtonAtX:0 image:NSImageNameGoLeftTemplate
                                          title:@"‹" toolTip:_(@"Previous file") action:@selector(goBack:)];
    _historyForwardButton = [self _historyButtonAtX:PCHistoryButtonWidth image:NSImageNameGoRightTemplate
                                             title:@"›" toolTip:_(@"Next file") action:@selector(goForward:)];
  }

  content = [editor componentView];
  [_fileHistoryView removeFromSuperview];
  if ([editor respondsToSelector:@selector(setFileHistoryView:)])
  {
    [editor setFileHistoryView:_fileHistoryView];
  }
  else
  {
    // Keep history navigation available in editors without a path bar.
    NSRect bounds = [[_componentView contentView] bounds];
    NSView *container = [[[NSView alloc] initWithFrame:bounds] autorelease];
    CGFloat bodyHeight = MAX(0, NSHeight(bounds) - PCHistoryBarHeight);

    [container setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [content setFrame:NSMakeRect(0, 0, NSWidth(bounds), bodyHeight)];
    [content setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_fileHistoryView setFrameOrigin:NSMakePoint(0, bodyHeight)];
    [container addSubview:content];
    [container addSubview:_fileHistoryView];
    content = container;
  }
  [_componentView setContentView:content];
  ASSIGN(_embeddedEditor, editor);
}

// ===========================================================================
// ==== Project and Editor handling
// ===========================================================================

// TODO: Should it be editor or parser?
- (BOOL)editorProvidesBrowserItemsForItem:(NSString *)item
{
  NSString        *file = [[_project projectBrowser] nameOfSelectedFile];
  PCBundleManager *bundleManager = [[_project projectManager] bundleManager];
  NSDictionary    *infoTable = nil;

  if ([item length] == 0)
  {
    return NO;
  }

  // File selected and editor should already be loaded
  if (file != nil)
  {
    if ([[item substringToIndex:1] isEqualToString:@"@"])
    {
      NSArray *methods;
      id<CodeEditor> editor = [self activeEditor];
      BOOL hasMethods = NO;

      methods = [editor browserItemsForItem: item];
      NSLog(@"[PCPE] we have class/protocol/whatever");
      hasMethods = [methods count];
      return hasMethods;
    }
  }

  // Category selected
  infoTable = [bundleManager infoForBundleType:@"editor"
                                       keyName:@"FileTypes"
                                   keyContains:[item pathExtension]];

  if ([[infoTable objectForKey:@"ProvidesBrowserItems"] isEqualToString:@"YES"])
  {
    return YES;
  }

  return NO;
}

- (id<CodeEditor>) openEditorForFilePath: (NSString *)filePath
                                windowed: (BOOL)windowed
{
  PCProject      *activeProject = [[_project projectManager] activeProject];
  NSString       *fileName = [filePath lastPathComponent];
  PCProjectBrowser *browser = [_project projectBrowser];
  NSString       *categoryPath = [[[browser categoryPathForFilePath:filePath] copy] autorelease];
  BOOL           editable = YES;
  id<CodeEditor> editor = nil;
  NSFileManager  *mgr = [NSFileManager defaultManager];

  NSLog(@"PCPE: fileName: %@, filePath: %@, project: %@",
        fileName, filePath, [activeProject projectName]);

  if (![mgr fileExistsAtPath: filePath])
  {
    return nil;
  }

  // Determine if file should be opened for read only
  if (!(categoryPath ? [browser isEditableFileAtPath:filePath] : [_project isEditableFile:fileName]))
  {
    editable = NO;
  }

  // Set the 'editor' var either by requesting already opened
  // editor or by creating the new one.
  editor = [self openEditorForFile:filePath
                          editable:editable
                          windowed:windowed];
  if (!editor)
  {
    NSLog(@"We don't have editor for file: %@", fileName);
    [self setActiveEditor: nil];
    return nil;
  }

  // Category path was changed by user's clicking inside browser.
  // That's why new category path must be transfered to editor.
  [editor setCategoryPath:categoryPath ?: @"/"];
  [self orderFrontEditorForFile:filePath];

  // Reload last column because editor has just been loaded
  [[_project projectBrowser] reloadLastColumnAndNotify:NO];
  [editor fileStructureItemSelected:fileName];

  return editor;
}

// Called by PCProjectBrowser
// categoryPath:
// 1. "/Classes/Class.m/- init"
// 2. "/Subprojects/Project/Classes/Class.m/- init"
// 3. "/Library/gnustep-gui"
- (id<CodeEditor>)openEditorForCategoryPath:(NSString *)categoryPath
                                   windowed:(BOOL)windowed
{
  NSArray        *pathArray = [categoryPath pathComponents];
  NSString       *pathLastObject = [pathArray lastObject];
  PCProject      *activeProject = [[_project projectManager] activeProject];
  NSString       *category = [[_project projectBrowser] nameOfSelectedCategory];
  NSString       *categoryKey = [activeProject keyForCategory:category];
  NSString       *fileName = nil;
  NSString       *filePath = nil;
  BOOL           editable = YES;
  id<CodeEditor> editor;

  fileName = [[_project projectBrowser] projectFileForCategoryPath:categoryPath];
  if (fileName == nil)
  {
    return nil;
  }

  filePath = [activeProject pathForFile:fileName forKey:categoryKey];

  /*  NSLog(@"PCPE: fileName: %@ filePath: %@ project: %@",
   fileName, filePath, [activeProject projectName]);*/

  // Determine if file should be opened for read only
  if (![_project isEditableFile:fileName])
  {
    editable = NO;
  }

  //  NSLog(@"fileName: %@ > %@", fileName, listEntry);

  // Set the 'editor' var either by requesting already opened
  // editor or by creating the new one.
  editor = [self openEditorForFile:filePath
                          editable:editable
                          windowed:windowed];
  if (!editor)
  {
    NSLog(@"We don't have editor for file: %@", fileName);
    [self setActiveEditor: nil];
    return nil;
  }

  // Category path was changed by user's clicking inside browser.
  // That's why new category path must be transfered to editor.
  [editor setCategoryPath:categoryPath];
  [self orderFrontEditorForFile:filePath];

  pathLastObject = [pathArray lastObject];
  /*  NSLog(@"pathArray: c: %i %@", [pathArray count], pathArray);
   NSLog(@"pathArray: lastObject %@", [pathArray lastObject]);
   NSLog(@"lastObject[1]: %@",
   [pathLastObject substringWithRange:NSMakeRange(0,1)]);*/

  if ([pathLastObject isEqualToString:@"/"])
  {
    pathLastObject = [pathArray objectAtIndex:[pathArray count]-2];

    if ([pathLastObject isEqualToString:[fileName lastPathComponent]]) // file selected
    { // Reload last column because editor has just been loaded
      [[_project projectBrowser] reloadLastColumnAndNotify:NO];
    }
    else
    {
      [editor fileStructureItemSelected:pathLastObject];
    }
  }
  else // TODO: rethink
  {
    NSLog(@"[PCE] rethink? openEditorForCategoryPath - pathLastObject: %@", pathLastObject);
    [editor fileStructureItemSelected:pathLastObject];
  }

  return editor;
}

- (void)orderFrontEditorForFile:(NSString *)path
{
  id<CodeEditor> editor = [_editorsDict objectForKey:path];

  if (!editor)
  {
    return;
  }

  if ([editor isWindowed])
  {
    [editor show];
  }
  else
  {
    [self _showEmbeddedEditor:editor];
    [self _recordFileHistory:[editor path]];
    [self _updateFileHistoryButtons];
    [self setActiveEditor:editor];
    [[_project projectWindow] setCustomContentView:_componentView];
    [[_project projectLoadedFiles] selectEditorTabForFile:path];
    [[_project projectWindow] makeFirstResponder:[editor editorView]];
    [[_project projectWindow] makeKeyAndOrderFront:self];

    NSLog(@"PCPE: categoryPath - %@", [editor categoryPath]);
    [[_project projectBrowser] setPath:[editor categoryPath]];
  }
}

// ===========================================================================
// ==== File handling
// ===========================================================================

- (BOOL)saveFileAs:(NSString *)file
{
  id<CodeEditor> editor = [self activeEditor];
  NSString       *categoryPath = nil;
  BOOL           res;

  if (editor != nil)
  {
    categoryPath = [editor categoryPath];
    res = [super saveFileAs:file];
    [editor setCategoryPath:categoryPath];

    return res;
  }

  return NO;
}

- (BOOL)closeAllEditors
{
  if (![super closeAllEditors])
  {
    return NO;
  }

  [self setActiveEditor:nil];
  [_fileHistoryView removeFromSuperview];
  [_componentView setContentView:_scrollView];
  DESTROY(_embeddedEditor);
  return YES;
}

// ===========================================================================
// ==== Notifications
// ===========================================================================

- (void)editorDidOpen:(NSNotification *)aNotif
{
  /*  PCEditor         *editor = [aNotif object];
   PCProjectBrowser *browser = [_project projectBrowser];
   NSString         *path = [browser path];

   // Active editor is set after PCEditorDidBecomeActiveNotification will be
   // sent, but we should do it here for loading list of classes into browser.
   [self setActiveEditor:editor];
   [browser reloadLastColumnAndNotify:NO];
   [browser setPath:path];*/
  NSLog(@"PCProjectEditor editorDidOpen!");
}

- (void)editorDidClose:(NSNotification *)aNotif
{
  id editor = [aNotif object];

  // It is not our editor
  if (![[_editorsDict allValues] containsObject:editor])
  {
    return;
  }

  [_editorsDict removeObjectForKey:[editor path]];

  PCProjectWindow *window = [_project projectWindow];
  BOOL isShowingFileEditor = [window customContentView] == _componentView;
  if (_embeddedEditor != editor)
  {
    if ([self activeEditor] == editor)
    {
      [self setActiveEditor:isShowingFileEditor ? _embeddedEditor : nil];
    }
    [self _updateFileHistoryButtons];
    return;
  }

  DESTROY(_embeddedEditor);
  id<CodeEditor> lastEditor = nil;
  for (id<CodeEditor> candidate in [_editorsDict allValues])
  {
    if (![candidate isWindowed])
    {
      lastEditor = candidate;
      break;
    }
  }

  if (lastEditor != nil)
  {
    if (isShowingFileEditor)
    {
      [self orderFrontEditorForFile:[lastEditor path]];
    }
    else
    {
      [self _showEmbeddedEditor:lastEditor];
      if ([self activeEditor] == editor) [self setActiveEditor:nil];
    }
  }
  else
  {
    PCProjectBrowser *browser = [_project projectBrowser];

    [_fileHistoryView removeFromSuperview];
    [_componentView setContentView:_scrollView];
    if (isShowingFileEditor)
    {
      [window makeFirstResponder:_scrollView];
      [browser setPath:[browser pathToSelectedCategory]];
    }
    [self setActiveEditor:nil];
  }
  [self _updateFileHistoryButtons];
}

- (void)editorDidChangeFileName:(NSNotification *)notification
{
  NSDictionary *info = [notification object];
  NSString *oldPath = [info objectForKey:@"OldFile"];
  NSString *newPath = [info objectForKey:@"NewFile"];

  if ([oldPath length] > 0 && [newPath length] > 0
      && [self editorForFile:oldPath] == [info objectForKey:@"Editor"])
  {
    for (NSUInteger index = 0; index < [_fileHistory count]; index++)
    {
      if ([[_fileHistory objectAtIndex:index] isEqual:oldPath])
      {
        [_fileHistory replaceObjectAtIndex:index withObject:newPath];
      }
    }
  }
  [super editorDidChangeFileName:notification];
  [self _updateFileHistoryButtons];
}

- (void)editorDidBecomeActive:(NSNotification *)aNotif
{
  id<CodeEditor> editor = [aNotif object];
  NSString       *categoryPath = [editor categoryPath];

  if (![[_editorsDict allValues] containsObject:editor])
  {
    return;
  }

  [self setActiveEditor:editor];

  if (categoryPath)
  {
    [[_project projectBrowser] setPath:categoryPath];
  }
}

@end
