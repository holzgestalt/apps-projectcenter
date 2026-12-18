/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2002-2021 Free Software Foundation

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

#import <ProjectCenter/PCCompat.h>

#import "PCEditor.h"
#import <ProjectCenter/PCLaunchPath.h>
#import "PCEditorView.h"
#import "PCLineNumberRulerView.h"

#import <Protocols/Preferences.h>
#import "Modules/Preferences/EditorFSC/PCEditorFSCPrefs.h"
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCProjectBuilder.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCDefinitionFinder.h>
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCLogController.h>

#import <AppKit/NSFont.h>

#define PARENTHESIS_HL_DELAY     0.1
#define STATUS_LINE_UPDATE_DELAY 0.1
#define PCJumpBarHeight 26.0

@implementation PCEditor (UInterface)

- (BOOL)_rulerPreferenceForKey:(NSString *)key
{
  id <PCPreferences> prefs;

  prefs = [[_editorManager projectManager] prefController];
  return [prefs boolForKey:key defaultValue:YES];
}

- (void)_applyRulerPreferencesToScrollView:(NSScrollView *)scrollView
{
  PCLineNumberRulerView *lineRuler;

  if (scrollView == nil)
  {
    return;
  }

  /* A code editor has no use for a tab-stop ruler: line numbers only. */
  [scrollView setRulersVisible:YES];
  [scrollView setHasHorizontalRuler:NO];
  [scrollView setHasVerticalRuler:YES];
  lineRuler = (PCLineNumberRulerView *)[scrollView verticalRulerView];
  if ([lineRuler isKindOfClass:[PCLineNumberRulerView class]])
  {
    [lineRuler setShowsLineNumbers:
     [self _rulerPreferenceForKey:EditorShowSideRuler]];
  }
}

- (BOOL)_showsInvisibles
{
  id <PCPreferences> prefs = [[_editorManager projectManager] prefController];

  return [prefs boolForKey:EditorShowInvisibles defaultValue:NO] == YES;
}

- (void)_rulerPreferencesChanged:(NSNotification *)notification
{
  [self _applyRulerPreferencesToScrollView:
   [_extEditorView enclosingScrollView]];
  [self _applyRulerPreferencesToScrollView:
   [_intEditorView enclosingScrollView]];
  [_extEditorView setShowsInvisibles:[self _showsInvisibles]];
  [_intEditorView setShowsInvisibles:[self _showsInvisibles]];
  [self _applyColorsToView:_extEditorView];
  [self _applyColorsToView:_intEditorView];
}

/* The background and selection colors of Preferences (the system's when none
 * is chosen). The text color is set when the view is made. */
- (void)_applyColorsToView:(PCEditorView *)view
{
  id <PCPreferences> prefs = [[_editorManager projectManager] prefController];

  if (view == nil)
  {
    return;
  }
  if (_isEditable)
  {
    ASSIGN(textBackgroundColor, PCEditorFSCColor(prefs, EditorBackgroundColor));
  }
  [view setBackgroundColor:textBackgroundColor];
  /* Only the background: selected text keeps its own (syntax) colors. */
  [view setSelectedTextAttributes:
        [NSDictionary dictionaryWithObject:PCEditorFSCColor(prefs, EditorSelectionColor)
                                    forKey:NSBackgroundColorAttributeName]];
}

/* Edit → Show Invisibles: a preference, so every editor follows it. */
- (void)setShowsInvisibles:(BOOL)flag
{
  id <PCPreferences> prefs = [[_editorManager projectManager] prefController];

  [prefs setBool:flag forKey:EditorShowInvisibles notify:YES];
}

- (void)_installLineNumberRulerForScrollView:(NSScrollView *)scrollView
                                  editorView:(PCEditorView *)editorView
{
  PCLineNumberRulerView *ruler;

  ruler = [[PCLineNumberRulerView alloc] initWithScrollView:scrollView
                                                   textView:editorView];
  [scrollView setVerticalRulerView:ruler];
  [scrollView setHasHorizontalRuler:NO];
  [scrollView setRulersVisible:YES];
  [scrollView setHasVerticalRuler:YES];
  [ruler setShowsLineNumbers:
   [self _rulerPreferenceForKey:EditorShowSideRuler]];
  RELEASE(ruler);
}

- (void)_createWindow
{
  NSScrollView    *_extScrollView;
  unsigned int style;
  NSRect       winContentRect;
  NSRect       rect;
  float        windowWidth;
  NSView       *containerView;

  //  PCLogInfo(self, @"[_createWindow]");

  style = NSWindowStyleMaskTitled
  | NSWindowStyleMaskClosable
  | NSWindowStyleMaskMiniaturizable
  | NSWindowStyleMaskResizable;


  windowWidth = [[NSFont userFixedPitchFontOfSize:0.0] widthOfString:@"A"];
  windowWidth *= 80;
  windowWidth += 35;
  rect = NSMakeRect(0,0,windowWidth,320);

  _window = [[NSWindow alloc] initWithContentRect:rect
                                        styleMask:style
                                          backing:NSBackingStoreBuffered
                                            defer:YES];
  [_window setReleasedWhenClosed:NO];
  [_window setMinSize:NSMakeSize(512,320)];
  [_window setDelegate:self];
  [_window center];
  winContentRect = [[_window contentView] frame];

  // Scroll view
  _extScrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,16,windowWidth,320-16)];
  [_extScrollView setHasHorizontalScroller:NO];
  [_extScrollView setHasVerticalScroller:YES];
  [_extScrollView setAutoresizingMask: (NSViewWidthSizable|NSViewHeightSizable)];
  rect = [[_extScrollView contentView] frame];

  // Text view in ScrollView
  _extEditorView = [self _createEditorViewWithFrame:rect];
  [_extScrollView setDocumentView:_extEditorView];
  [self _installLineNumberRulerForScrollView:_extScrollView
                                  editorView:_extEditorView];
  RELEASE(_extEditorView);

  // Status Line
  _extStatusField = [[NSTextField alloc] initWithFrame: NSMakeRect(20, 0, winContentRect.size.width, 15)];
  [_extStatusField setBezeled:NO];
  [_extStatusField setEditable:NO];
  [_extStatusField setSelectable:NO];
  [_extStatusField setDrawsBackground:NO];
  [_extStatusField setAutoresizingMask: NSViewWidthSizable];
  [_extStatusField setFont:[NSFont userFixedPitchFontOfSize:10.0]];

  // Container of Scroll + Status Field
  containerView = [[NSView alloc] initWithFrame:winContentRect];
  [containerView setAutoresizingMask: (NSViewWidthSizable|NSViewHeightSizable)];
  [containerView addSubview:_extStatusField];
  [containerView addSubview:_extScrollView];
  RELEASE(_extScrollView);
  RELEASE(_extStatusField);

  // Include scroll view
  [_window setContentView:containerView];
  [_window makeFirstResponder:_extEditorView];
  RELEASE(containerView);

  // Honor "edited" state
  [_window setDocumentEdited:_isEdited];
}

- (void)_createInternalView
{
  NSScrollView    *_intScrollView;
  NSRect contRect = NSMakeRect(0,0,512,320);
  NSRect rect;

  // Scroll view, below the jump bar
  _intScrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,16,512,320-16-PCJumpBarHeight)];
  [_intScrollView setHasHorizontalScroller:NO];
  [_intScrollView setHasVerticalScroller:YES];
  [_intScrollView setBorderType:NSNoBorder];
  [_intScrollView setAutoresizingMask:(NSViewWidthSizable|NSViewHeightSizable)];
  rect = [[_intScrollView contentView] frame];

  // Text view
  _intEditorView = [self _createEditorViewWithFrame:rect];

  // Status Line
  _intStatusField = [[NSTextField alloc] initWithFrame:NSMakeRect(20,0,512,15)];
  [_intStatusField setBezeled:NO];
  [_intStatusField setEditable:NO];
  [_intStatusField setSelectable:NO];
  [_intStatusField setDrawsBackground:NO];
  [_intStatusField setAutoresizingMask: NSViewWidthSizable];
  [_intStatusField setFont:[NSFont userFixedPitchFontOfSize:10.0]];

  // Container of Scroll + Status field
  _containerView = [[NSView alloc] initWithFrame:contRect];
  [_containerView setAutoresizingMask: (NSViewWidthSizable|NSViewHeightSizable)];
  [_containerView addSubview:_intStatusField];
  [_containerView addSubview:_intScrollView];

  /* Jump bar, as in Xcode: project, groups and file of this editor. */
  _jumpBar = [[NSPathControl alloc] initWithFrame:
              NSMakeRect(0, 320 - PCJumpBarHeight, 512, PCJumpBarHeight)];
  [_jumpBar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [_jumpBar setPathStyle:NSPathStyleStandard];
  [_jumpBar setTarget:self];
  [_jumpBar setAction:@selector(_jumpBarClicked:)];
  [_containerView addSubview:_jumpBar];
  RELEASE(_jumpBar);
  [self _updateJumpBar];
  RELEASE(_intStatusField);
  RELEASE(_intScrollView);

  /*
   * Setting up ext view / scroll view / window
   */
  [_intScrollView setDocumentView:_intEditorView];
  [self _installLineNumberRulerForScrollView:_intScrollView
                                  editorView:_intEditorView];
  RELEASE(_intEditorView);
}

- (void)setFileHistoryView:(NSView *)view
{
  NSRect pathFrame = [_jumpBar frame];
  CGFloat width = NSWidth([view frame]);

  pathFrame.origin.x = width;
  pathFrame.size.width = MAX(0, NSWidth([_containerView bounds]) - width);
  [_jumpBar setFrame:pathFrame];
  [view setFrame:NSMakeRect(0, NSMinY(pathFrame), width, NSHeight(pathFrame))];
  [_containerView addSubview:view];
}

- (void)_updateJumpBar
{
  NSMutableArray *pathItems = [NSMutableArray array];
  NSMutableArray *paths = [NSMutableArray array];
  PCProject *project = nil;
  NSArray *components;

  if (_jumpBar == nil || _path == nil)
  {
    return;
  }
  if ([_editorManager respondsToSelector:@selector(project)])
  {
    project = [_editorManager project];
  }
  components = [[project projectBrowser] navigatorItemsForFilePath:_path];
  if (components == nil)
  {
    /* Not in the navigator (e.g. a library source shown by the debugger):
     * its folders and name. */
    NSArray *parts = [_path pathComponents];
    NSUInteger first = [parts count] > 3 ? [parts count] - 3 : 1;
    NSMutableArray *list = [NSMutableArray array];
    NSUInteger i;

    for (i = first; i < [parts count]; i++)
    {
      NSString *partial = [NSString pathWithComponents:
                           [parts subarrayWithRange:NSMakeRange(0, i + 1)]];
      [list addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                       [parts objectAtIndex:i], @"Title",
                       [[NSWorkspace sharedWorkspace] iconForFile:partial], @"Icon",
                       partial, @"File", nil]];
    }
    components = list;
  }
  for (NSUInteger index = 0; index < [components count]; index++)
  {
    NSDictionary *component = [components objectAtIndex:index];
    NSDictionary *previous = index > 0 ? [components objectAtIndex:index - 1] : nil;
    NSPathControlItem *item = [[[NSPathControlItem alloc] init] autorelease];
    NSImage *icon = [[[component objectForKey:@"Icon"] copy] autorelease];

    [icon setSize:NSMakeSize(16, 16)];
    [item setTitle:[component objectForKey:@"Title"]];
    [item setImage:icon];
    [pathItems addObject:item];
    /* Where each item's siblings come from, by index (Cocoa's
     * NSPathControlItem has no URL setter to carry it): the navigator row
     * above it (none for the top rows), or the folder above it. */
    if ([component objectForKey:@"Path"])
    {
      [paths addObject:previous
             ? [NSDictionary dictionaryWithObjectsAndKeys:
                [previous objectForKey:@"Path"], @"Path",
                [component objectForKey:@"Path"], @"Current", nil]
             : [NSDictionary dictionaryWithObject:[component objectForKey:@"Path"]
                                           forKey:@"Current"]];
    }
    else
    {
      [paths addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        [[component objectForKey:@"File"] stringByDeletingLastPathComponent], @"Directory",
                        [component objectForKey:@"File"], @"Current", nil]];
    }
  }
  [_jumpBar setPathItems:pathItems];
  ASSIGN(_jumpBarPaths, paths);
}

/* The items of a jump bar menu: the rows inside the navigator row at
 * source's Path (the top rows when it has none), or the files in the folder
 * at its Directory. */
- (NSArray *)_jumpBarEntriesForSource:(NSDictionary *)source
{
  NSString       *directory = [source objectForKey:@"Directory"];
  NSMutableArray *entries;
  NSFileManager  *manager;
  NSArray        *names;
  PCProject      *project = nil;

  if (directory == nil)
  {
    if ([_editorManager respondsToSelector:@selector(project)])
    {
      project = [_editorManager project];
    }
    return [[project projectBrowser] navigatorChildrenOfPath:[source objectForKey:@"Path"]];
  }
  entries = [NSMutableArray array];
  manager = [NSFileManager defaultManager];
  names = [[manager contentsOfDirectoryAtPath:directory error:NULL]
           sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
  for (NSString *name in names)
  {
    NSString *file = [directory stringByAppendingPathComponent:name];
    BOOL     isDirectory = NO;

    if ([name hasPrefix:@"."]
        || ![manager fileExistsAtPath:file isDirectory:&isDirectory])
    {
      continue;
    }
    [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        name, @"Title",
                        [[NSWorkspace sharedWorkspace] iconForFile:file], @"Icon",
                        file, isDirectory ? @"Directory" : @"File",
                        [NSNumber numberWithBool:isDirectory], @"Group", nil]];
  }
  return entries;
}

/* The navigator paths and folders of the jump bar's items, and this file:
 * the menu entries to check. */
- (NSSet *)_jumpBarCurrentKeys
{
  NSMutableSet *keys = [NSMutableSet set];

  for (NSDictionary *source in _jumpBarPaths)
  {
    if ([source objectForKey:@"Current"])
    {
      [keys addObject:[source objectForKey:@"Current"]];
    }
  }
  if (_path)
  {
    [keys addObject:[_path stringByStandardizingPath]];
  }
  return keys;
}

/* Fills menu with entries: files open in the editor, groups and folders get
 * a submenu that is filled when it opens. The entries on the way to this file
 * are checked. */
- (void)_fillJumpBarMenu:(NSMenu *)menu
             withEntries:(NSArray *)entries
{
  NSSet *current = [self _jumpBarCurrentKeys];

  for (NSDictionary *entry in entries)
  {
    NSMenuItem *item = [[[NSMenuItem alloc] initWithTitle:[entry objectForKey:@"Title"]
                                                   action:NULL
                                            keyEquivalent:@""] autorelease];
    NSImage    *icon = [[[entry objectForKey:@"Icon"] copy] autorelease];

    [icon setSize:NSMakeSize(16, 16)];
    [item setImage:icon];
    [item setRepresentedObject:entry];
    if (([entry objectForKey:@"Path"] && [current containsObject:[entry objectForKey:@"Path"]])
        || ([entry objectForKey:@"Directory"] && [current containsObject:[entry objectForKey:@"Directory"]])
        || ([entry objectForKey:@"File"] && [current containsObject:[entry objectForKey:@"File"]]))
    {
      [item setState:NSControlStateValueOn];
    }
    if ([[entry objectForKey:@"Group"] boolValue])
    {
      NSMenu *submenu = [[[NSMenu alloc] initWithTitle:[entry objectForKey:@"Title"]] autorelease];

      [submenu setDelegate:(id)self];
      [item setSubmenu:submenu];
    }
    else if ([entry objectForKey:@"File"])
    {
      [item setTarget:self];
      [item setAction:@selector(_jumpBarOpenItem:)];
    }
    else
    {
      [item setEnabled:NO];
    }
    [menu addItem:item];
  }
}

/* A group's submenu, filled when it first opens. */
- (void)menuNeedsUpdate:(NSMenu *)menu
{
  NSMenu       *supermenu = [menu supermenu];
  NSInteger    index = supermenu ? [supermenu indexOfItemWithSubmenu:menu] : -1;
  NSDictionary *entry;
  NSDictionary *source;

  if (index < 0 || [menu numberOfItems] > 0)
  {
    return;
  }
  entry = [[supermenu itemAtIndex:index] representedObject];
  if (![entry isKindOfClass:[NSDictionary class]])
  {
    return;
  }
  source = [entry objectForKey:@"Path"]
           ? [NSDictionary dictionaryWithObject:[entry objectForKey:@"Path"] forKey:@"Path"]
           : [NSDictionary dictionaryWithObject:[entry objectForKey:@"Directory"] forKey:@"Directory"];
  [self _fillJumpBarMenu:menu
             withEntries:[self _jumpBarEntriesForSource:source]];
}

/* A menu of the clicked item's siblings, as in Xcode's jump bar. */
- (void)_jumpBarClicked:(id)sender
{
  NSPathCell          *cell = [_jumpBar cell];
  NSPathComponentCell *clicked = [cell clickedPathComponentCell];
  NSUInteger          index = clicked ? [[cell pathComponentCells] indexOfObjectIdenticalTo:clicked]
                                      : NSNotFound;
  NSDictionary        *source;
  NSMenu              *menu;
  NSMenuItem          *checked = nil;
  NSRect              rect = NSZeroRect;
  NSInteger           i;

  if (index == NSNotFound)
  {
    /* Cocoa may hand out other item objects than the ones that were set. */
    NSPathControlItem *item = [_jumpBar clickedPathItem];
    NSArray           *items = [_jumpBar pathItems];

    for (i = 0; i < (NSInteger)[items count]; i++)
    {
      if ([[[items objectAtIndex:i] title] isEqualToString:[item title]])
      {
        index = i;
        break;
      }
    }
  }
  if (index == NSNotFound || index >= [_jumpBarPaths count])
  {
    return;
  }
  source = [_jumpBarPaths objectAtIndex:index];
  menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  [self _fillJumpBarMenu:menu
             withEntries:[self _jumpBarEntriesForSource:source]];
  if ([menu numberOfItems] == 0)
  {
    return;
  }
  for (i = 0; i < [menu numberOfItems]; i++)
  {
    if ([[menu itemAtIndex:i] state] == NSControlStateValueOn)
    {
      checked = [menu itemAtIndex:i];
      break;
    }
  }
  if (clicked)
  {
    rect = [cell rectOfPathComponentCell:clicked withFrame:[_jumpBar bounds] inView:_jumpBar];
  }
  if (NSIsEmptyRect(rect))
  {
    NSPoint point = [_jumpBar convertPoint:[[NSApp currentEvent] locationInWindow] fromView:nil];

    rect = NSMakeRect(point.x, 0, 0, NSHeight([_jumpBar bounds]));
  }
  /* The checked item over the clicked one, as a pop-up button does. */
  [menu popUpMenuPositioningItem:checked
                      atLocation:NSMakePoint(NSMinX(rect), [_jumpBar isFlipped] ? NSMinY(rect) : NSMaxY(rect))
                          inView:_jumpBar];
}

- (void)_jumpBarOpenItem:(id)sender
{
  NSString *file = [[sender representedObject] objectForKey:@"File"];

  if (file == nil || [file isEqual:[_path stringByStandardizingPath]])
  {
    return;
  }
  [self _editorForFile:file];
}

/* The editor of file, opened in the project window as from the navigator. */
- (id<CodeEditor>)_editorForFile:(NSString *)file
{
  id<CodeEditor> editor;

  if ([file isEqual:[_path stringByStandardizingPath]])
  {
    return (id<CodeEditor>)self;
  }
  if ([_editorManager respondsToSelector:@selector(openEditorForFilePath:windowed:)])
  {
    return [_editorManager openEditorForFilePath:file windowed:NO];
  }
  editor = [_editorManager openEditorForFile:file editable:YES windowed:NO];
  [_editorManager orderFrontEditorForFile:file];
  return editor;
}

- (NSPathControl *)jumpBar
{
  return _jumpBar;
}

- (PCEditorView *)_createEditorViewWithFrame:(NSRect)fr
{
  PCEditorView       *ev = nil;
  NSTextContainer    *tc = nil;
  NSLayoutManager    *lm = nil;

  /*
   * setting up the objects needed to manage the view but using the
   * shared textStorage.
   */

  lm = [[NSLayoutManager alloc] init];
  tc = [[NSTextContainer alloc] initWithContainerSize:fr.size];
  [lm addTextContainer:tc];
  RELEASE(tc);

  [_storage addLayoutManager:lm];
  RELEASE(lm);

  ev = [[PCEditorView alloc] initWithFrame:fr textContainer:tc];
  [ev setTextColor:textColor];
  [ev setEditor:self];
  if (_highlightSyntax)
  {
    [ev createSyntaxHighlighterForFileType:[_path pathExtension]];
    [[ev textStorage] setFont:[ev editorFont]];
  }

  [ev setMinSize:NSMakeSize(0, 0)];
  [ev setMaxSize:NSMakeSize(1e7, 1e7)];
  [ev setRichText:YES];
  [ev setUsesFindPanel: YES];
  [ev setVerticallyResizable:YES];
  [ev setHorizontallyResizable:NO];
  [ev setAutoresizingMask:NSViewWidthSizable|NSViewHeightSizable];
  [ev setTextContainerInset:NSMakeSize(5, 5)];
  [[ev textContainer] setWidthTracksTextView:YES];

  [[ev textContainer] setContainerSize:NSMakeSize(fr.size.width, 1e7)];
  [ev updateEditorParagraphStyle];

  [ev setEditable:_isEditable];
  [ev setShowsInvisibles:[self _showsInvisibles]];
  [ev setBuildIssues:_trackedBuildIssues];

  [self _applyColorsToView:ev];
  [ev turnOffLigatures:self];

  // Activate undo
  [ev setAllowsUndo: YES];

  [ev setDelegate:self];

  [[NSNotificationCenter defaultCenter]
   addObserver:self
   selector:@selector(textDidChange:)
   name:NSTextDidChangeNotification
   object:ev];

  return ev;
}

@end

/* Source files are read in the encoding their project gives them (Xcode's
 * fileEncoding; 0 when there is none), else as UTF-8. A UTF-16 file (with
 * its byte order mark) stays UTF-16, and a UTF-8 byte order mark is kept.
 * A file that doesn't decode is read in the default C string encoding, as
 * before, else as Latin-1. The encoding is returned so that saving keeps
 * it. */
static NSString *PCEditorReadText(NSString *path,
                                  NSStringEncoding projectEncoding,
                                  NSStringEncoding *encoding,
                                  BOOL *hasUTF8BOM)
{
  NSData              *data = [NSData dataWithContentsOfFile:path];
  const unsigned char *bytes = [data bytes];
  NSUInteger          length = [data length];
  NSString            *text = nil;

  *encoding = NSUTF8StringEncoding;
  *hasUTF8BOM = NO;
  if (data == nil)
  {
    return nil;
  }
  if (length >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE)
                      || (bytes[0] == 0xFE && bytes[1] == 0xFF)))
  {
    *encoding = NSUnicodeStringEncoding;
  }
  else if (length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
  {
    *hasUTF8BOM = YES;
    data = [data subdataWithRange:NSMakeRange(3, length - 3)];
  }
  if (projectEncoding != 0 && *encoding == NSUTF8StringEncoding
      && (*hasUTF8BOM == NO || projectEncoding == NSUTF8StringEncoding))
  {
    text = [[NSString alloc] initWithData:data encoding:projectEncoding];
    if (text != nil)
    {
      *encoding = projectEncoding;
      return AUTORELEASE(text);
    }
  }
  text = [[NSString alloc] initWithData:data encoding:*encoding];
  if (text == nil && *encoding == NSUTF8StringEncoding && *hasUTF8BOM == NO)
  {
    *encoding = [NSString defaultCStringEncoding];
    text = [[NSString alloc] initWithData:data encoding:*encoding];
    if (text == nil)
    {
      *encoding = NSISOLatin1StringEncoding;
      text = [[NSString alloc] initWithData:data encoding:*encoding];
    }
  }
  return AUTORELEASE(text);
}

/* The bytes to save text in the encoding it was read in. Text that the
 * encoding can't hold is saved as UTF-8, which then becomes the encoding. */
static NSData *PCEditorTextData(NSString *text,
                                NSStringEncoding *encoding,
                                BOOL hasUTF8BOM)
{
  NSData        *data = [text dataUsingEncoding:*encoding];
  NSMutableData *withBOM;

  if (data == nil)
  {
    *encoding = NSUTF8StringEncoding;
    data = [text dataUsingEncoding:NSUTF8StringEncoding];
  }
  if (*encoding == NSUTF8StringEncoding && hasUTF8BOM)
  {
    withBOM = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:3];
    [withBOM appendData:data];
    data = withBOM;
  }
  return data;
}

@implementation PCEditor

- (id)_projectFileSettingForKey:(NSString *)key
{
  PCProject    *project = nil;
  NSDictionary *settings;

  if ([_editorManager respondsToSelector:@selector(project)])
  {
    project = [_editorManager project];
  }
  settings = [[project projectDict] objectForKey:key];
  if (![settings isKindOfClass:[NSDictionary class]])
  {
    return nil;
  }
  return [settings objectForKey:[_path stringByStandardizingPath]];
}

/* The encoding the project keeps for the file (Xcode's fileEncoding), or 0. */
- (NSStringEncoding)_projectEncoding
{
  return [[self _projectFileSettingForKey:@"XCODE_FILE_ENCODINGS"] unsignedIntegerValue];
}

- (NSDictionary *)projectIndentation
{
  return [self _projectFileSettingForKey:@"XCODE_FILE_INDENTATION"];
}

- (BOOL)_rangeIsValidForEditorSelection:(NSRange)range
{
  NSUInteger length;

  length = [_storage length];
  if (range.location == NSNotFound || range.length == 0)
  {
    return NO;
  }
  if (range.location > length || range.length > length - range.location)
  {
    NSLog(@"PCEditor: ignoring invalid parser range %@ for file %@",
          NSStringFromRange(range), _path);
    return NO;
  }

  return YES;
}

- (void)_selectRangeInVisibleEditor:(NSRange)range
{
  PCEditorView *editorView;

  if (![self _rangeIsValidForEditorSelection:range])
  {
    return;
  }

  editorView = _intEditorView != nil ? _intEditorView : _extEditorView;
  if (editorView != nil)
  {
    [editorView setSelectedRange:range];
    [editorView scrollRangeToVisible:range];
  }
}

// ===========================================================================
// ==== Initialization
// ===========================================================================

- (id)init
{
  if ((self = [super init]))
  {
    _extEditorView = nil;
    _intEditorView = nil;
    _storage = nil;
    _categoryPath = nil;
    _window = nil;

    _isEdited = NO;
    _isWindowed = NO;
    _isExternal = YES;

    _highlightSyntax = YES;
    _encoding = NSUTF8StringEncoding;
    _hasUTF8BOM = NO;

    ASSIGN(defaultFont, [PCEditorView defaultEditorFont]);
    ASSIGN(highlightFont, [PCEditorView defaultEditorFont]);
    ASSIGN(highlightColor, [NSColor greenColor]);
    ASSIGN(textColor, [NSColor textColor]);
    ASSIGN(backgroundColor, [NSColor textBackgroundColor]);
    ASSIGN(readOnlyColor, [NSColor windowBackgroundColor]);

    highlighted_chars[0] = NSNotFound;
    highlighted_chars[1] = NSNotFound;

    undoManager = [[NSUndoManager alloc] init];
  }

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog(@"PCEditor: %@ dealloc", [_path lastPathComponent]);
#endif

  [_extEditorView setEditor: nil];
  [_window setDelegate: nil];


  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [_window close];
  RELEASE(_jumpBarPaths);

  // _window is setReleasedWhenClosed:YES
  RELEASE(_path);
  RELEASE(_categoryPath);
  RELEASE(_storage);
  RELEASE(_window);

  //  RELEASE(parserClasses);
  RELEASE(parserMethods);
  RELEASE(aParser);

  RELEASE(defaultFont);
  RELEASE(highlightFont);
  RELEASE(textColor);
  RELEASE(backgroundColor);
  RELEASE(readOnlyColor);
  RELEASE(textBackgroundColor);

  RELEASE(undoManager);

  RELEASE(_lastSaveDate);
  RELEASE(_buildIssues);
  RELEASE(_buildIssueSourceDate);
  RELEASE(_trackedBuildIssues);

  [super dealloc];
}

- (NSString *)filePath
{
  return _path;
}

- (void)_setTrackedBuildIssues:(NSArray *)issues
{
  ASSIGN(_trackedBuildIssues, issues);
  [_intEditorView setBuildIssues:issues];
  [_extEditorView setBuildIssues:issues];
}

- (void)_setBuildIssues:(NSArray *)issues
{
  NSString *string = [_storage string];
  NSUInteger length = [string length];
  NSUInteger line = 1, start = 0, end = 0, contentsEnd = 0;
  NSMutableArray *tracked;

  if (_buildIssues == issues || [_buildIssues isEqualToArray:issues])
  {
    return;
  }
  ASSIGN(_buildIssues, issues);
  tracked = [NSMutableArray arrayWithCapacity:[issues count]];
  for (NSDictionary *issue in [issues sortedArrayUsingDescriptors:@[
         [NSSortDescriptor sortDescriptorWithKey:@"Line" ascending:YES]]])
  {
    NSUInteger target = [[issue objectForKey:@"Line"] unsignedIntegerValue];
    NSRange range;
    NSMutableDictionary *entry;

    if (target == 0)
    {
      continue;
    }
    while (line < target && start < length)
    {
      [string getLineStart:NULL end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(start, 0)];
      if (end == length && contentsEnd == end)
      {
        break;
      }
      start = end;
      line++;
    }
    if (line != target)
    {
      break;
    }
    contentsEnd = start;
    if (start < length)
    {
      [string getLineStart:NULL end:NULL contentsEnd:&contentsEnd forRange:NSMakeRange(start, 0)];
    }
    range = PCBuildIssueUnderline(string, NSMakeRange(start, contentsEnd - start),
                                  [[issue objectForKey:@"Column"] integerValue]);
    if (range.location == NSNotFound)
    {
      range = NSMakeRange(start, 0);
    }
    entry = [[issue mutableCopy] autorelease];
    [entry setObject:[NSValue valueWithRange:range] forKey:PCBuildIssueEditorRangeKey];
    [tracked addObject:entry];
  }
  [self _setTrackedBuildIssues:tracked];
}

- (void)_updateBuildIssuesFromBuilder:(PCProjectBuilder *)builder
{
  NSDate *sourceDate = [builder buildIssueSourceDate];
  BOOL matchesBuild = !_isEdited && _lastSaveDate != nil && sourceDate != nil
    && [_lastSaveDate compare:sourceDate] != NSOrderedDescending;

  if (sourceDate != _buildIssueSourceDate && ![sourceDate isEqualToDate:_buildIssueSourceDate])
  {
    ASSIGN(_buildIssueSourceDate, sourceDate);
    [self _setBuildIssues:nil];
  }
  if (matchesBuild)
  {
    [self _setBuildIssues:[builder issuesForFile:_path]];
  }
}

- (void)_buildIssuesChanged:(NSNotification *)notification
{
  [self _updateBuildIssuesFromBuilder:[notification object]];
}

- (void)_buildIssueTextChanged:(NSNotification *)notification
{
  NSRange edited;
  NSUInteger length;
  NSInteger delta, replacedLength;
  NSMutableArray *remaining;

  if ([_trackedBuildIssues count] == 0 || !([_storage editedMask] & NSTextStorageEditedCharacters))
  {
    return;
  }
  /* At WillProcessEditing the characters have changed, but the storage
   * has not yet expanded the range to fix attributes. */
  edited = [_storage editedRange];
  length = [_storage length];
  delta = [_storage changeInLength];
  if (edited.location > length)
  {
    [self _setTrackedBuildIssues:nil];
    return;
  }
  edited.length = MIN(edited.length, length - edited.location);
  replacedLength = (NSInteger)edited.length - delta;
  if (replacedLength < 0)
  {
    [self _setTrackedBuildIssues:nil];
    return;
  }
  remaining = [NSMutableArray arrayWithCapacity:[_trackedBuildIssues count]];
  for (NSMutableDictionary *issue in _trackedBuildIssues)
  {
    NSRange range = [[issue objectForKey:PCBuildIssueEditorRangeKey] rangeValue];

    if (edited.location + replacedLength <= range.location)
    {
      range.location = (NSInteger)range.location + delta;
      [issue setObject:[NSValue valueWithRange:range] forKey:PCBuildIssueEditorRangeKey];
    }
    else if (edited.location < NSMaxRange(range)
             || (range.length == 0 && edited.location == range.location))
    {
      // The diagnosed text was changed. The next build will diagnose it again.
      continue;
    }
    [remaining addObject:issue];
  }
  [self _setTrackedBuildIssues:remaining];
}

// --- Protocol
- (void)setParser:(id)parser
{
  //  NSLog(@"RC aParser:%i parser:%i",
  //	[aParser retainCount], [parser retainCount]);
  ASSIGN(aParser, parser);
  //  NSLog(@"RC aParser:%i parser:%i",
  //	[aParser retainCount], [parser retainCount]);
}

- (id)openFileAtPath:(NSString *)filePath
       editorManager:(id)editorManager
            editable:(BOOL)editable
{
  NSString            *text;
  NSAttributedString  *attributedString = [NSAttributedString alloc];
  NSMutableDictionary *attributes = [NSMutableDictionary new];
  NSFont              *font;
  id <PCPreferences>  prefs;
  NSFileManager       *fm;

  // Inform about future file opening
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorWillOpenNotification
   object:self];

  _editorManager = editorManager;
  _path = [filePath copy];
  _isEditable = editable;
  prefs = [[_editorManager projectManager] prefController];
  [[NSNotificationCenter defaultCenter]
   addObserver:self
   selector:@selector(_rulerPreferencesChanged:)
   name:PCPreferencesDidChangeNotification
   object:prefs];

  // Prepare
  font = [NSFont userFixedPitchFontOfSize:0.0];
  /* System colors unless others are chosen in Preferences, so the text
   * follows dark mode. */
  ASSIGN(textBackgroundColor,
         editable ? PCEditorFSCColor(prefs, EditorBackgroundColor) : readOnlyColor);
  ASSIGN(textColor, PCEditorFSCColor(prefs, EditorForegroundColor));

  [attributes setObject:font forKey:NSFontAttributeName];
  [attributes setObject:textColor forKey:NSForegroundColorAttributeName];
  [attributes setObject:[NSNumber numberWithInt: 0] // disable ligatures
                 forKey:NSLigatureAttributeName];

  text  = PCEditorReadText(_path, [self _projectEncoding], &_encoding, &_hasUTF8BOM);
  attributedString = [attributedString initWithString:text attributes:attributes];
  [attributes release];

  _storage = [[NSTextStorage alloc] init];
  [_storage setAttributedString:attributedString];
  RELEASE(attributedString);

  fm = [NSFileManager defaultManager];
  ASSIGN(_lastSaveDate, [[fm attributesOfItemAtPath:[_path stringByResolvingSymlinksInPath] error:NULL] fileModificationDate]);

  if ([_editorManager isKindOfClass:[PCProjectEditor class]])
  {
    PCProjectBuilder *builder = [[_editorManager project] projectBuilder];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];

    if (builder != nil)
    {
      [center addObserver:self selector:@selector(_buildIssuesChanged:)
                     name:PCProjectBuilderDidChangeNotification object:builder];
      [center addObserver:self selector:@selector(_buildIssuesChanged:)
                     name:PCProjectBuilderIssuesDidChangeNotification object:builder];
      [center addObserver:self selector:@selector(_buildIssueTextChanged:)
                     name:NSTextStorageWillProcessEditingNotification object:_storage];
      [self _updateBuildIssuesFromBuilder:builder];
    }
  }

  //  [self _createInternalView];
  /*  if (categoryPath) // category == nil if we're non project editor
   {
   NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

   if (![[ud objectForKey:SeparateEditor] isEqualToString:@"YES"])
   {
   [self _createInternalView];
   }
   }*/

  // File open was finished
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidOpenNotification
   object:self];

  return self;
}

- (id)openExternalEditor:(NSString *)editor
                withPath:(NSString *)file
           editorManager:(id)aDelegate
{
  NSTask         *editorTask = nil;
  NSArray        *ea = nil;
  NSMutableArray *args = nil;
  NSString       *app = nil;

  if (!(self = [super init]))
  {
    return nil;
  }

  _editorManager = aDelegate;
  _path = [file copy];

  // Task
  ea = [editor componentsSeparatedByString:@" "];
  args = [NSMutableArray arrayWithArray:ea];
  app = [ea objectAtIndex:0];

  [[NSNotificationCenter defaultCenter]
   addObserver:self
   selector:@selector (externalEditorDidClose:)
   name:NSTaskDidTerminateNotification
   object:nil];

  editorTask = [[NSTask alloc] init];
  [editorTask setLaunchPath:app];
  [args removeObjectAtIndex:0];
  [args addObject:file];
  [editorTask setArguments:args];

  [editorTask launch];
  //  AUTORELEASE(editorTask);

  // Inform about file opening
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidOpenNotification
   object:self];

  return self;
}
// --- Protocol End

- (void)externalEditorDidClose:(NSNotification *)aNotif
{
  NSString *path = [[[aNotif object] arguments] lastObject];

  if (![path isEqualToString:_path])
  {
    NSLog(@"external editor task terminated");
    return;
  }

  NSLog(@"Our Editor task terminated");

  // Inform about closing
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidCloseNotification
   object:self];
}

// ===========================================================================
// ==== CodeEditor protocol
// ===========================================================================

// --- Accessor methods

- (id)editorManager
{
  return _editorManager;
}

- (NSWindow *)editorWindow
{
  return _window;
}

- (NSView *)editorView
{
  if (!_containerView)
  {
    [self _createInternalView];
  }
  return _intEditorView;
}

- (NSView *)componentView
{
  if (!_containerView)
  {
    [self _createInternalView];
  }
  return _containerView;
}

- (NSString *)path
{
  return _path;
}

- (void)setPath:(NSString *)path
{
  NSMutableDictionary *notifDict = [[NSMutableDictionary dictionary] retain];

  // Prepare notification object
  [notifDict setObject:self forKey:@"Editor"];
  [notifDict setObject:_path forKey:@"OldFile"];
  [notifDict setObject:path forKey:@"NewFile"];

  // Set path
  [_path autorelease];
  _path = [path copy];
  [self _setBuildIssues:nil];

  // Post notification
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidChangeFileNameNotification
   object:notifDict];

  [notifDict autorelease];
}

- (NSString *)categoryPath
{
  return _categoryPath;
}

- (void)setCategoryPath:(NSString *)path
{
  [_categoryPath autorelease];
  _categoryPath = [path copy];
  [self _updateJumpBar];
}

- (BOOL)isEdited
{
  return _isEdited;
}

- (void)setIsEdited:(BOOL)yn
{
  if (_window)
  {
    [_window setDocumentEdited:yn];
  }
  _isEdited = yn;
}

- (NSImage *)fileIcon
{
  NSString *fileExtension = [[_path lastPathComponent] uppercaseString];
  NSString *imageName = nil;
  NSString *imagePath = nil;
  NSBundle *bundle = nil;
  NSImage  *image = nil;

  fileExtension = [[[_path lastPathComponent] pathExtension] uppercaseString];
  if (_isEdited)
  {
    imageName = [NSString stringWithFormat:@"File%@H", fileExtension];
  }
  else
  {
    imageName = [NSString stringWithFormat:@"File%@", fileExtension];
  }

  bundle = [NSBundle bundleForClass:NSClassFromString(@"PCEditor")];

  imagePath = [bundle pathForResource:imageName ofType:@"tiff"];
  if (imagePath)
  {
    image = [[NSImage alloc] initWithContentsOfFile:imagePath];
  }
  else
  {
    NSLog(@"no image for %@", imageName);
  }
  return AUTORELEASE(image);
}

- (NSArray *)_methodsForClass:(NSString *)className
{
  NSEnumerator   *enumerator;
  NSDictionary   *method;
  NSDictionary   *class;
  NSMutableArray *items = [NSMutableArray array];
  NSRange        classRange = NSMakeRange(NSNotFound, 0);
  NSRange        methodRange;

  ASSIGN(parserClasses, [aParser classNames]);
  ASSIGN(parserMethods, [aParser methodNames]);

  enumerator = [parserClasses objectEnumerator];
  while ((class = [enumerator nextObject]))
  {
    if ([[class objectForKey:@"ClassName"] isEqualToString:className])
    {
      classRange = NSRangeFromString([class objectForKey:@"ClassBodyRange"]);
      break;
    }
  }

  methodRange = NSMakeRange(0, 0);
  enumerator = [parserMethods objectEnumerator];
  while ((method = [enumerator nextObject]))
  {
    //      NSLog(@"Method> %@", method);
    methodRange = NSRangeFromString([method objectForKey:@"MethodBodyRange"]);
    if ([self _rangeIsValidForEditorSelection:classRange] &&
        [self _rangeIsValidForEditorSelection:methodRange] &&
        NSIntersectionRange(classRange, methodRange).length != 0)
    {
      [items addObject:[method objectForKey:@"MethodName"]];
    }
  }

  return items;
}

- (NSArray *)browserItemsForItem:(NSString *)item
{
  NSEnumerator   *enumerator;
  NSDictionary   *method;
  NSDictionary   *class;
  NSMutableArray *items = [NSMutableArray array];

  NSLog(@"PCEditor: asked for browser items for: %@", item);

  [aParser setString:[_storage string]];

  // If item is .m or .h file show class list
  if ([[item pathExtension] isEqualToString:@"m"] || [[item pathExtension] isEqualToString:@"mm"]
      || [[item pathExtension] isEqualToString:@"h"])
  {
    ASSIGN(parserClasses, [aParser classNames]);

    enumerator = [parserClasses objectEnumerator];
    while ((class = [enumerator nextObject]))
    {
      NSLog(@"Class> %@", class);
      [items addObject:[class objectForKey:@"ClassName"]];
    }
  }

  // If item starts with "@" show method list
  NSLog(@"should show method list for %@", item);
  if ([item length] > 0 && [[item substringToIndex:1] isEqualToString:@"@"])
  {
    ASSIGN(parserMethods, [aParser methodNames]);

    enumerator = [parserMethods objectEnumerator];
    while ((method = [enumerator nextObject]))
    {
      NSLog(@"Method> %@", method);
      [items addObject:[method objectForKey:@"MethodName"]];
    }
    return [self _methodsForClass:item];
  }

  return items;
}

- (void)show
{
  if (_isWindowed)
  {
    [_window makeKeyAndOrderFront:nil];
  }
}

- (void)setWindowed:(BOOL)yn
{
  if ( (yn && _isWindowed) || (!yn && !_isWindowed) )
  {
    return;
  }

  if (yn && !_isWindowed)
  {
    [self _createWindow];
    [_window setTitle:[NSString stringWithFormat: @"%@",
                       [_path stringByAbbreviatingWithTildeInPath]]];
  }
  else if (!yn && _isWindowed)
  {
    [_window close];
  }

  _isWindowed = yn;
}

- (BOOL)isWindowed
{
  return _isWindowed;
}

// --- Object managment

- (BOOL)saveFileIfNeeded
{
  if ((_isEdited))
  {
    return [self saveFile];
  }

  return YES;
}

- (BOOL)saveFile
{
  BOOL           saved = NO;
  NSFileManager  *fm;
  NSDate         *fileModDate;

  if (_isEdited == NO)
  {
    return YES;
  }

  fm = [NSFileManager defaultManager];

  fileModDate = [[fm attributesOfItemAtPath:[_path stringByResolvingSymlinksInPath] error:NULL] fileModificationDate];
  // Check if the file was ever written and its time is the same as the current file modification date
  if (!(_lastSaveDate && [fileModDate isEqualToDate:_lastSaveDate]))
  {
    NSInteger choice;

    PCLogInfo(self, @"File modified externally. %@ - %@", _lastSaveDate, fileModDate);
    choice = PCRunAlert(@"Overwrite File?",
                             @"File %@ was modified externally. Overwrite?",
                             @"Cancel", @"Reload", @"Proceed", [_path lastPathComponent]);
    if (choice == NSAlertSecondButtonReturn)
    {
      if ([self revertFileToSaved] == YES)
        return NO;
      NSLog(@"reload failed");
      return NO;
    }
    if (choice != NSAlertThirdButtonReturn)
    {
      return NO;
    }
  }

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorWillSaveNotification
   object:self];

  saved = [PCEditorTextData([_storage string], &_encoding, _hasUTF8BOM)
           writeToFile:_path atomically:YES];

  if (saved == YES)
  {
    [self setIsEdited:NO];

    // re-read date just saved
    ASSIGN(_lastSaveDate, [[fm attributesOfItemAtPath:[_path stringByResolvingSymlinksInPath] error:NULL] fileModificationDate]);
    // Send the notification to Gorm...
    if([[_path pathExtension] isEqual: @"h"])
    {
      [[NSDistributedNotificationCenter defaultCenter]
       postNotificationName: @"GormParseClassNotification"
       object: _path];
    }

    [[NSNotificationCenter defaultCenter]
     postNotificationName:PCEditorDidSaveNotification
     object:self];
  }
  else
  {
    PCRunAlert(@"Save File",
                    @"Couldn't save file '%@'!",
                    @"OK", nil, nil, [_path lastPathComponent]);
  }

  return saved;
}

- (BOOL)saveFileTo:(NSString *)path
{
  NSStringEncoding encoding = _encoding;

  return [PCEditorTextData([_storage string], &encoding, _hasUTF8BOM)
          writeToFile:path atomically:YES];
}

- (BOOL)revertFileToSaved
{
  NSString           *text = nil;
  NSAttributedString *as = nil;
  NSDictionary       *at = nil;
  NSFont             *ft = nil;
  NSFileManager      *fm;

  if (_isEdited == NO)
  {
    return YES;
  }

  if (NSAlertFirstButtonReturn !=
      PCRunAlert(@"Revert",
                      @"%@ has been modified.  "
                      @"Are you sure you want to undo changes?",
                      @"Revert", @"Cancel", nil,
                      [_path lastPathComponent]))
  {
    return NO;
  }

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorWillRevertNotification
   object:self];

  text = PCEditorReadText(_path, [self _projectEncoding], &_encoding, &_hasUTF8BOM);
  if (text == nil)
  {
    return NO;
  }

  // This is temporary
  ft = [NSFont userFixedPitchFontOfSize:0.0];
  at = [NSDictionary dictionaryWithObjectsAndKeys:
        ft, NSFontAttributeName,
        [NSNumber numberWithInt: 0], NSLigatureAttributeName,
        nil];

  as = [[NSAttributedString alloc] initWithString:text attributes:at];

  [self setIsEdited:NO];

  // Operate on the text storage!
  [_storage setAttributedString:as];
  RELEASE(as);
  [_intEditorView updateEditorParagraphStyle];
  [_extEditorView updateEditorParagraphStyle];

  [_intEditorView setNeedsDisplay:YES];
  [_extEditorView setNeedsDisplay:YES];

  fm = [NSFileManager defaultManager];
  ASSIGN(_lastSaveDate, [[fm attributesOfItemAtPath:[_path stringByResolvingSymlinksInPath] error:NULL] fileModificationDate]);

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidRevertNotification
   object:self];

  return YES;
}

/* Only the part that differs is replaced, as an edit that can be undone: the
 * selection, the scroll position and the earlier undo steps stay valid. */
- (void)_replaceTextWithText:(NSString *)text
{
  NSString     *oldText = [_storage string];
  NSUInteger   oldLength = [oldText length];
  NSUInteger   newLength = [text length];
  NSUInteger   shorter = MIN(oldLength, newLength);
  NSUInteger   start = 0;
  NSUInteger   end = 0;
  NSRange      range;
  NSString     *replacement;
  PCEditorView *view = _intEditorView != nil ? _intEditorView : _extEditorView;

  while (start < shorter
         && [oldText characterAtIndex:start] == [text characterAtIndex:start])
  {
    start++;
  }
  // Don't split a surrogate pair
  if (start > 0 && ([text characterAtIndex:start - 1] & 0xFC00) == 0xD800)
  {
    start--;
  }
  while (end < shorter - start
         && [oldText characterAtIndex:oldLength - end - 1]
         == [text characterAtIndex:newLength - end - 1])
  {
    end++;
  }
  if (end > 0 && ([text characterAtIndex:newLength - end] & 0xFC00) == 0xDC00)
  {
    end--;
  }
  range = NSMakeRange(start, oldLength - start - end);
  replacement = [text substringWithRange:NSMakeRange(start, newLength - start - end)];

  if (view != nil)
  {
    [self unhighlightCharacter:view];
    [view breakUndoCoalescing];
    // Registers the undo; a read-only view refuses, but shows the new text too
    [view shouldChangeTextInRange:range replacementString:replacement];
  }
  if (oldLength == 0)
  {
    // There is no text to take the attributes from
    NSDictionary       *attributes;
    NSAttributedString *string;

    attributes = [NSDictionary dictionaryWithObjectsAndKeys:
                  view != nil ? [view editorFont] : defaultFont, NSFontAttributeName,
                  textColor, NSForegroundColorAttributeName,
                  [NSNumber numberWithInt:0], NSLigatureAttributeName,
                  nil];
    string = [[NSAttributedString alloc] initWithString:replacement attributes:attributes];
    [_storage replaceCharactersInRange:range withAttributedString:string];
    RELEASE(string);
    [view updateEditorParagraphStyle];
  }
  else
  {
    [_storage replaceCharactersInRange:range withString:replacement];
  }
  [view breakUndoCoalescing];
  [view didChangeText];
}

- (void)reloadFileIfChanged
{
  NSFileManager    *fm = [NSFileManager defaultManager];
  NSDate           *date;
  NSString         *text;
  NSStringEncoding encoding;
  BOOL             hasUTF8BOM;

  // Unsaved changes stay; -saveFile asks whether to overwrite the file
  if (_isEdited || _storage == nil)
  {
    return;
  }
  // No date: the file was removed, or is just being replaced
  date = [[fm attributesOfItemAtPath:[_path stringByResolvingSymlinksInPath] error:NULL] fileModificationDate];
  if (date == nil || [date isEqualToDate:_lastSaveDate])
  {
    return;
  }
  text = PCEditorReadText(_path, [self _projectEncoding], &encoding, &hasUTF8BOM);
  if (text == nil)
  {
    return;
  }

  _encoding = encoding;
  _hasUTF8BOM = hasUTF8BOM;
  ASSIGN(_lastSaveDate, date);
  if ([text isEqualToString:[_storage string]])
  {
    return;
  }

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorWillRevertNotification
   object:self];

  // Keeps -textDidChange: from announcing this as the user's edit
  _isEdited = YES;
  [self _replaceTextWithText:text];
  [self setIsEdited:NO];

  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidRevertNotification
   object:self];
}

// FIXME: Do we really need this method?
- (BOOL)closeFile:(id)sender save:(BOOL)save
{
  if (save == YES)
  {
    [self saveFileIfNeeded];
  }

  // Close window first if visible
  if (_isWindowed && [_window isVisible] && (sender != _window))
  {
    [_window close];
  }

  // Inform about closing
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidCloseNotification
   object:self];

  return YES;
}

- (BOOL)close:(id)sender
{
  if ([self editorShouldClose] == YES)
  {
    // Close window first if visible
    if (_isWindowed && [_window isVisible] && (sender != _window))
    {
      [_window close];
    }

    // Inform about closing
    [[NSNotificationCenter defaultCenter]
     postNotificationName:PCEditorDidCloseNotification
     object:self];

    return YES;
  }

  return NO;
}

- (BOOL)editorShouldClose
{
  if (_isEdited)
  {
    NSInteger ret;

    if (_isWindowed && [_window isVisible])
    {
      [_window makeKeyAndOrderFront:self];
    }

    ret = PCRunAlert(@"Close File",
                          @"File %@ has been modified. Save?",
                          @"Save and Close", @"Don't save", @"Cancel",
                          [_path lastPathComponent]);
    switch (ret)
    {
      case NSAlertFirstButtonReturn: // Save And Close
        if ([self saveFile] == NO)
        {
          return NO;
        }
        break;

      case NSAlertSecondButtonReturn: // Don't save
        break;

      default:
        return NO;
    }

    [self setIsEdited:NO];
  }

  return YES;
}

// ===========================================================================
// ==== Window delegate
// ===========================================================================

- (BOOL)windowShouldClose:(id)sender
{
  if ([sender isEqual:_window])
  {
    if (_containerView)
    {
      // Just close if this file also displayed in int view
      _isWindowed = NO;
      return YES;
    }
    else
    {
      return [self close:sender];
    }
  }

  return NO;
}

- (void)windowDidBecomeKey:(NSNotification *)aNotification
{
  /*  if ([[aNotification object] isEqual:_window] && [_window isVisible])
   {
   [_window makeFirstResponder:_extEditorView];
   }*/
}

- (void)windowDidResignKey:(NSNotification *)aNotification
{
  /*  if ([[aNotification object] isEqual:_window] && [_window isVisible])
   {
   [_window makeFirstResponder:_extEditorView];
   }*/
  [self resignFirstResponder:_extEditorView];
}


- (NSUndoManager *)windowWillReturnUndoManager:(NSWindow *)window
{
  return undoManager;
}

// Also while the view isn't first responder or in a window
- (NSUndoManager *)undoManagerForTextView:(NSTextView *)textView
{
  return undoManager;
}


// ===========================================================================
// ==== TextView (_intEditorView, _extEditorView) delegate
// ===========================================================================

- (void)textDidChange:(NSNotification *)aNotification
{
  id object = [aNotification object];

  if ([object isKindOfClass:[PCEditorView class]]
      && (object == _intEditorView || object == _extEditorView))
  {
    if (_isEdited == NO)
    {
      [[NSNotificationCenter defaultCenter]
       postNotificationName:PCEditorWillChangeNotification
       object:self];

      [self setIsEdited:YES];

      [[NSNotificationCenter defaultCenter]
       postNotificationName:PCEditorDidChangeNotification
       object:self];
    }
  }
}

- (NSRange)textView:(NSTextView *)textView
willChangeSelectionFromCharacterRange:(NSRange)oldSelectedCharRange
   toCharacterRange:(NSRange)newSelectedCharRange
{
  NSDebugLog(@"Will change selection from %@ to %@", NSStringFromRange(oldSelectedCharRange), NSStringFromRange(newSelectedCharRange));

  if (editorTextViewIsPressingKey == NO)
  {
    // unhighlight also invalidates old locations
    if (textView == _intEditorView || textView == _extEditorView)
      [self unhighlightCharacter: textView];
  }

  return newSelectedCharRange;
}

- (void)textViewDidChangeSelection:(NSNotification *)notification
{
  id object;

  object = [notification object];

  NSDebugLog(@"received textViewDidChangeSelection notification");
  // calculate current line
  if ([object isKindOfClass:[NSTextView class]])
  {
    if (nil != lsTimer)
    {
      [lsTimer invalidate];
      lsTimer = nil;
    }

    lsTimer = [NSTimer scheduledTimerWithTimeInterval:STATUS_LINE_UPDATE_DELAY
                                               target:self
                                             selector:@selector(computeCurrentLineFromTimer:)
                                             userInfo:object
                                              repeats:NO];
  }
}

- (void)editorTextViewWillPressKey:sender
{
  editorTextViewIsPressingKey = YES;

  if (sender == _intEditorView || sender == _extEditorView)
    [self unhighlightCharacter: sender];
  else
    NSLog(@"PCEditor: unexpected sender");
}

- (void)editorTextViewDidPressKey:sender
{
  if (sender == _intEditorView || sender == _extEditorView)
  {
    if (nil != phlTimer)
    {
      [phlTimer invalidate];
      phlTimer = nil;
    }

    phlTimer = [NSTimer scheduledTimerWithTimeInterval:PARENTHESIS_HL_DELAY
                                                target:self
                                              selector:@selector(computeNewParenthesisNestingFromTimer:)
                                              userInfo:sender
                                               repeats:NO];
  }
  else
    NSLog(@"PCEditor: unexpected sender");

  editorTextViewIsPressingKey = NO;
}

- (BOOL)becomeFirstResponder:(PCEditorView *)view
{
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidBecomeActiveNotification
   object:self];

  return YES;
}

- (BOOL)resignFirstResponder:(PCEditorView *)view
{
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCEditorDidResignActiveNotification
   object:self];

  return YES;
}


// ===========================================================================
// ==== Parser and scrolling and Line Status
// ===========================================================================

// === Scrolling

- (void)fileStructureItemSelected:(NSString *)item
{
  NSString *firstSymbol;

  NSLog(@"[PCEditor] selected file structure item: %@", item);

  if ([item length] == 0)
  {
    return;
  }
  firstSymbol = [item substringToIndex:1];
  if ([firstSymbol isEqualToString:@"@"])      // class selected
  {
    [self scrollToClassName:item];
  }
  else if ([firstSymbol isEqualToString:@"-"]  // method selected
           || [firstSymbol isEqualToString:@"+"])
  {
    [self scrollToMethodName:item];
  }
}

- (void)scrollToClassName:(NSString *)className
{
  NSEnumerator   *enumerator = nil;
  NSDictionary   *class = nil;
  NSRange        classNameRange;

  NSLog(@"SCROLL to class: \"%@\"", className);

  classNameRange = NSMakeRange(0, 0);
  enumerator = [parserClasses objectEnumerator];
  while ((class = [enumerator nextObject]))
  {
    if ([[class objectForKey:@"ClassName"] isEqualToString:className])
    {
      classNameRange =
      NSRangeFromString([class objectForKey:@"ClassNameRange"]);
      break;
    }
  }

  NSLog(@"classNameRange: %@", NSStringFromRange(classNameRange));
  [self _selectRangeInVisibleEditor:classNameRange];
}

- (void)scrollToMethodName:(NSString *)methodName
{
  NSEnumerator   *enumerator = nil;
  NSDictionary   *method = nil;
  NSRange        methodNameRange;

  NSLog(@"SCROLL to method: \"%@\"", methodName);

  methodNameRange = NSMakeRange(0, 0);
  enumerator = [parserMethods objectEnumerator];
  while ((method = [enumerator nextObject]))
  {
    if ([[method objectForKey:@"MethodName"] isEqualToString:methodName])
    {
      methodNameRange =
      NSRangeFromString([method objectForKey:@"MethodNameRange"]);
      break;
    }
  }

  NSLog(@"methodNameRange: %@", NSStringFromRange(methodNameRange));
  [self _selectRangeInVisibleEditor:methodNameRange];
}

- (void)scrollToLineNumber:(NSUInteger)lineNumber
{
  if (lineNumber == 0 || lineNumber == NSNotFound)
  {
    return;
  }
  if (_intEditorView != nil)
  {
    [_intEditorView goToLineNumber:lineNumber];
    [_intEditorView centerSelectionInVisibleArea:self];
  }
  if (_extEditorView != nil)
  {
    [_extEditorView goToLineNumber:lineNumber];
    [_extEditorView centerSelectionInVisibleArea:self];
  }
}

- (void)goToBuildIssueAtLine:(NSUInteger)line column:(NSInteger)column
{
  PCEditorView *editorView = _isWindowed ? _extEditorView : _intEditorView;

  for (NSDictionary *issue in _trackedBuildIssues)
  {
    if ([[issue objectForKey:@"Line"] unsignedIntegerValue] == line
        && [[issue objectForKey:@"Column"] integerValue] == column)
    {
      NSRange range = [[issue objectForKey:PCBuildIssueEditorRangeKey] rangeValue];

      [editorView goToBuildIssueAtCharacterIndex:range.location];
      [editorView centerSelectionInVisibleArea:self];
      return;
    }
  }
  [editorView goToBuildIssueAtLine:line column:column];
  [editorView centerSelectionInVisibleArea:self];
}

- (void)computeCurrentLineFromTimer: (NSTimer *)timer
{
  lsTimer = nil;
  [self computeCurrentLine:[timer userInfo]];
}

- (void)computeCurrentLine: (NSTextView *)editorView
{
  NSTextView *tv = editorView;
  NSString *str = [tv string];
  NSRange selection;
  NSUInteger selLine = NSNotFound;
  NSUInteger selColumn = NSNotFound;

  // for speed reasons we cache [NSString characterAtIndex:index]
  SEL charAtIndexSel = @selector(characterAtIndex:);
  unichar (*charAtIndexFunc)(NSString *, SEL, NSUInteger);
  charAtIndexFunc = (unichar (*)(NSString *, SEL, NSUInteger))
  [str methodForSelector:charAtIndexSel];

  selection = [tv selectedRange];
  // now we calculate given the selection the line count, splitting on \n
  // calling lineRangeForRange / paragraphForRange does the same thing
  // we want to avoid to scan the string twice
  {
    NSUInteger i;
    unichar ch;
    NSUInteger nlCount;
    NSUInteger lineStart;

    nlCount = 0;
    lineStart = 0;
    for (i = 0; i < selection.location; i++)
    {
      // ch = [str characterAtIndex:i];
      ch = (*charAtIndexFunc)(str, charAtIndexSel, i);
      if (ch == (unichar)0x000A) // new line
      {
        nlCount++;
        lineStart = i + 1;
      }
    }

    selLine = nlCount + 1;
    selColumn = selection.location - lineStart + 1;
  }

  if (selLine != NSNotFound && selColumn != NSNotFound)
  {
    NSString *status;

    status = [NSString stringWithFormat:@"%u, %u",
              (unsigned)selLine, (unsigned)selColumn];
    [_intStatusField setStringValue: status];
    [_extStatusField setStringValue: status];
  }
}

@end

// ===========================================================================
// ==== Menu actions
// ===========================================================================
@implementation PCEditor (Menu)

- (void)pipeOutputOfCommand:(NSString *)command
{
  NSTask * task;
  NSPipe * inPipe, * outPipe;
  NSString * inString, * outString;
  NSFileHandle * inputHandle;

  inString = [[_intEditorView string] substringWithRange:
              [_intEditorView selectedRange]];
  inPipe = [NSPipe pipe];
  outPipe = [NSPipe pipe];

  task = [[NSTask new] autorelease];

  [task setLaunchPath: PCLaunchPath(@"/bin/sh")];
  [task setArguments: [NSArray arrayWithObjects: @"-c", command, nil]];
  [task setStandardInput: inPipe];
  [task setStandardOutput: outPipe];
  [task setStandardError: outPipe];

  inputHandle = [inPipe fileHandleForWriting];

  [task launch];
  [inputHandle writeData: [inString
                           dataUsingEncoding: NSUTF8StringEncoding]];
  [inputHandle closeFile];
  [task waitUntilExit];
  outString = [[[NSString alloc]
                initWithData: [[outPipe fileHandleForReading] availableData]
                encoding: NSUTF8StringEncoding]
               autorelease];
  if ([task terminationStatus] != 0)
  {
    if (PCRunAlert(_(@"Error running command"),
                        _(@"The command returned with a non-zero exit status"
                          @" -- aborting pipe.\n"
                          @"Do you want to see the command's output?\n"),
                        _(@"No"), _(@"Yes"), nil) == NSAlertSecondButtonReturn)
    {
      PCRunAlert(_(@"The command's output"),
                      @"%@", nil, nil, nil, outString);
    }
  }
  else
  {
    [_intEditorView replaceCharactersInRange:[_intEditorView selectedRange]
                                  withString:outString];
    [self textDidChange: nil];
  }
}

- (void)findNext:sender
{
  //  [[TextFinder sharedInstance] findNext:self];
}

- (void)findPrevious:sender
{
  //  [[TextFinder sharedInstance] findPrevious:self];
}

- (void)jumpToSelection:sender
{
  [_intEditorView scrollRangeToVisible:[_intEditorView selectedRange]];
}

// ===========================================================================
// ==== Jump to Definition
// ===========================================================================

/* One finder per project, so that each file is parsed once until it
 * changes. Its parser is a new one: the editors' parsers hold their own
 * file. */
- (PCDefinitionFinder *)_definitionFinderForProject:(PCProject *)project
{
  static NSMutableDictionary *finders = nil;
  NSString                   *key = [project projectPath] ?: @"";
  PCDefinitionFinder         *finder;
  id<CodeParser>             parser;

  if (finders == nil)
  {
    finders = [[NSMutableDictionary alloc] init];
  }
  finder = [finders objectForKey:key];
  if (finder == nil && aParser != nil)
  {
    parser = [[[aParser class] alloc] init];
    finder = [[PCDefinitionFinder alloc] initWithParser:parser];
    [finders setObject:finder forKey:key];
    [finder release];
    [parser release];
  }
  return finder;
}

/* The project's Objective-C sources and headers, and this file. */
- (NSArray *)_definitionFilesOfProject:(PCProject *)project
{
  NSMutableArray *files = [NSMutableArray arrayWithObject:[_path stringByStandardizingPath]];
  NSDictionary   *projectDict = [project projectDict];
  NSString       *root = [project projectPath];

  for (NSString *key in @[@"HEADER_FILES", @"CLASS_FILES", @"OTHER_SOURCES"])
  {
    for (NSString *file in [projectDict objectForKey:key])
    {
      if (![file isKindOfClass:[NSString class]])
      {
        continue;
      }
      [files addObject:[([file isAbsolutePath] ? file : [root stringByAppendingPathComponent:file])
                        stringByStandardizingPath]];
    }
  }
  return files;
}

- (void)jumpToDefinitionAtIndex:(NSUInteger)index inView:(NSTextView *)view
{
  NSString           *text = [_storage string];
  NSString           *symbol = [PCDefinitionFinder symbolInText:text atIndex:index];
  PCProject          *project = nil;
  PCDefinitionFinder *finder;
  NSArray            *definitions;
  NSMenu             *menu;
  NSRect             caret;

  if ([_editorManager respondsToSelector:@selector(project)])
  {
    project = [_editorManager project];
  }
  finder = [self _definitionFinderForProject:project];
  if (symbol == nil || finder == nil)
  {
    NSBeep();
    return;
  }
  definitions = [finder definitionsOfSymbol:symbol
                                    inFiles:[self _definitionFilesOfProject:project]
                                      texts:[NSDictionary dictionaryWithObject:text
                                                                        forKey:[_path stringByStandardizingPath]]];
  if ([definitions count] == 0)
  {
    NSBeep();
    return;
  }
  if ([definitions count] == 1)
  {
    [self _openDefinition:[definitions objectAtIndex:0]];
    return;
  }

  /* Several: a list at the insertion point, as Xcode shows it. */
  menu = [[[NSMenu alloc] initWithTitle:symbol] autorelease];
  for (NSDictionary *definition in definitions)
  {
    NSString   *title = [NSString stringWithFormat:@"%@ — %@:%@",
                         [definition objectForKey:PCDefinitionTitle],
                         [[definition objectForKey:PCDefinitionFile] lastPathComponent],
                         [definition objectForKey:PCDefinitionLine]];
    NSMenuItem *item = [menu addItemWithTitle:title
                                       action:@selector(_openDefinitionItem:)
                                keyEquivalent:@""];

    [item setTarget:self];
    [item setRepresentedObject:definition];
  }
  {
    NSLayoutManager *layoutManager = [view layoutManager];
    NSRange         glyphs = [layoutManager glyphRangeForCharacterRange:
                              NSMakeRange(MIN(index, [text length] ? [text length] - 1 : 0),
                                          [text length] ? 1 : 0)
                                               actualCharacterRange:NULL];
    NSPoint         origin = [view textContainerOrigin];

    caret = NSOffsetRect([layoutManager boundingRectForGlyphRange:glyphs
                                                  inTextContainer:[view textContainer]],
                         origin.x, origin.y);
  }
  [menu popUpMenuPositioningItem:nil
                      atLocation:NSMakePoint(NSMinX(caret), [view isFlipped] ? NSMaxY(caret) : NSMinY(caret))
                          inView:view];
}

- (void)_openDefinitionItem:(id)sender
{
  [self _openDefinition:[sender representedObject]];
}

- (void)_openDefinition:(NSDictionary *)definition
{
  NSString       *file = [definition objectForKey:PCDefinitionFile];
  NSRange        range = NSRangeFromString([definition objectForKey:PCDefinitionRange]);
  id<CodeEditor> editor = [self _editorForFile:file];

  if ([(NSObject *)editor respondsToSelector:@selector(selectCharacterRange:)])
  {
    [(PCEditor *)editor selectCharacterRange:range];
  }
  else
  {
    [editor scrollToLineNumber:[[definition objectForKey:PCDefinitionLine] unsignedIntegerValue]];
  }
}

- (void)selectCharacterRange:(NSRange)range
{
  NSUInteger length = [_storage length];

  if (range.location > length)
  {
    return;
  }
  range.length = MIN(range.length, length - range.location);
  if (_intEditorView != nil)
  {
    [_intEditorView setSelectedRange:range];
    [_intEditorView centerSelectionInVisibleArea:self];
    [[_intEditorView window] makeFirstResponder:_intEditorView];
  }
  if (_extEditorView != nil)
  {
    [_extEditorView setSelectedRange:range];
    [_extEditorView centerSelectionInVisibleArea:self];
  }
}

@end

// ===========================================================================
// ==== Parenthesis highlighting
// ===========================================================================

/**
 * Checks whether a character is a delimiter.
 *
 * This function checks whether `character' is a delimiter character,
 * (i.e. one of "(", ")", "[", "]", "{", "}") and returns YES if it
 * is and NO if it isn't. Additionaly, if `character' is a delimiter,
 * `oppositeDelimiter' is set to a string denoting it's opposite
 * delimiter and `searchBackwards' is set to YES if the opposite
 * delimiter is located before the checked delimiter character, or
 * to NO if it is located after the delimiter character.
 */
static inline BOOL CheckDelimiter(unichar character,
                                  unichar * oppositeDelimiter,
                                  BOOL * searchBackwards)
{
  if (character == '(')
  {
    *oppositeDelimiter = ')';
    *searchBackwards = NO;

    return YES;
  }
  else if (character == ')')
  {
    *oppositeDelimiter = '(';
    *searchBackwards = YES;

    return YES;
  }
  else if (character == '[')
  {
    *oppositeDelimiter = ']';
    *searchBackwards = NO;

    return YES;
  }
  else if (character == ']')
  {
    *oppositeDelimiter = '[';
    *searchBackwards = YES;

    return YES;
  }
  else if (character == '{')
  {
    *oppositeDelimiter = '}';
    *searchBackwards = NO;

    return YES;
  }
  else if (character == '}')
  {
    *oppositeDelimiter = '{';
    *searchBackwards = YES;

    return YES;
  }
  else
  {
    return NO;
  }
}

/**
 * Attempts to find a delimiter in a certain string around a certain location.
 *
 * Attempts to locate `delimiter' in `string', starting at
 * location `startLocation' a searching forwards (backwards if
 * searchBackwards = YES) at most 1000 characters. The argument
 * `oppositeDelimiter' denotes what is considered to be the opposite
 * delimiter of the one being search for, so that nested delimiters
 * are ignored correctly.
 *
 * @return The location of the delimiter if it is found, or NSNotFound
 *      if it isn't.
 */
NSUInteger FindDelimiterInString(NSString * string,
                                 unichar delimiter,
                                 unichar oppositeDelimiter,
                                 NSUInteger startLocation,
                                 BOOL searchBackwards)
{
  NSUInteger i;
  NSUInteger length;
  unichar (*charAtIndex)(id, SEL, NSUInteger);
  SEL sel = @selector(characterAtIndex:);
  int nesting = 1;

  charAtIndex = (unichar (*)(id, SEL, NSUInteger)) [string
                                                    methodForSelector: sel];

  if (searchBackwards)
  {
    if (startLocation < 1000)
      length = startLocation;
    else
      length = 1000;

    for (i=1; i <= length; i++)
    {
      unichar c;

      c = charAtIndex(string, sel, startLocation - i);
      if (c == delimiter)
        nesting--;
      else if (c == oppositeDelimiter)
        nesting++;

      if (nesting == 0)
        break;
    }

    if (i > length)
      return NSNotFound;
    else
      return startLocation - i;
  }
  else
  {
    if ([string length] < startLocation + 1000)
      length = [string length] - startLocation;
    else
      length = 1000;

    for (i=1; i < length; i++)
    {
      unichar c;

      c = charAtIndex(string, sel, startLocation + i);
      if (c == delimiter)
        nesting--;
      else if (c == oppositeDelimiter)
        nesting++;

      if (nesting == 0)
        break;
    }

    if (i == length)
      return NSNotFound;
    else
      return startLocation + i;
  }
}

@implementation PCEditor (Parenthesis)

- (void)unhighlightCharacter: (NSTextView *)editorView
{
  unsigned      i;
  NSTextStorage *textStorage = [editorView textStorage];

  [textStorage beginEditing];

  for (i = 0; i < 2; i++)
  {
    if (highlighted_chars[i] == NSNotFound)
      continue;

    NSRange       r = NSMakeRange(highlighted_chars[i], 1);

    [textStorage removeAttribute:NSBackgroundColorAttributeName range:r];

    highlighted_chars[i] = NSNotFound;
  }

  [textStorage endEditing];
}

- (void)highlightCharacterPair:(NSTextView *)editorView
{
  unsigned i;
  NSTextStorage *textStorage = [editorView textStorage];

  [textStorage beginEditing];

  for (i = 0; i < 2; i++)
  {
    if (highlighted_chars[i] == NSNotFound)
      continue;

    NSRange       r = NSMakeRange(highlighted_chars[i], 1);

    NSAssert(textStorage, @"textstorage can't be nil");

    [textStorage addAttribute:NSBackgroundColorAttributeName
                        value:highlightColor
                        range:r];

  }
  [textStorage endEditing];
}

- (void)computeNewParenthesisNestingFromTimer:(NSTimer *)timer
{
  phlTimer = nil;
  [self computeNewParenthesisNesting:[timer userInfo]];
}

- (void)computeNewParenthesisNesting: (NSTextView *)editorView
{
  NSRange  selectedRange;
  NSString *myString;

  if ([[NSUserDefaults standardUserDefaults] boolForKey:@"DontTrackNesting"])
  {
    return;
  }

  NSAssert(editorView, @"computeNewParenthesis: editorView is nil");
  selectedRange = [editorView selectedRange];

  // make sure we un-highlit a previously highlit delimiter
  // should normally be already un-highlit by will change notif.
  [self unhighlightCharacter :editorView];

  // if we have a character at the selected location, check
  // to see if it is a delimiter character
  myString = [editorView string];
  if (selectedRange.length <= 1 && [myString length] > selectedRange.location)
  {
    unichar c;
    unichar oppositeDelimiter = 0;
    BOOL    searchBackwards = NO;

    c = [myString characterAtIndex:selectedRange.location];

    // if it is, search for the opposite delimiter in a range
    // of at most 1000 characters around it in either forward
    // or backward direction (depends on the kind of delimiter
    // we're searching for).
    if (CheckDelimiter(c, &oppositeDelimiter, &searchBackwards))
    {
      NSUInteger result;

      result = FindDelimiterInString(myString,
                                     oppositeDelimiter,
                                     c,
                                     selectedRange.location,
                                     searchBackwards);

      // and in case a delimiter is found, highlight it
      if (result != NSNotFound)
      {
        highlighted_chars[0] = selectedRange.location;
        highlighted_chars[1] = result;
        [self highlightCharacterPair :editorView];
      }
    }
  }
}

@end
