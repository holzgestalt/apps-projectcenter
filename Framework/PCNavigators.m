/*
 PCNavigators.m

 Search, breakpoint, debug and issue navigators for the project window's sidebar.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#include <math.h>

#import "PCNavigators.h"
#import <ProjectCenter/PCCompat.h>

#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCProjectLauncher.h>
#import <ProjectCenter/PCProjectBuilder.h>
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCFileManager.h>
#import <Protocols/CodeEditor.h>
#import "PCFileTypeIcon.h"

/* GNUstep's programmatic tables retain cell-based mode by default. Register
 * view prototypes explicitly, just as its XIB loader does. */
#ifdef GNUSTEP
@interface NSTableView (PCNavigatorSupport)
- (void)_registerPrototypeViews:(NSArray *)views;
@end
#endif

@implementation PCNavigatorItem
+ (PCNavigatorItem *)itemWithTitle:(NSString *)aTitle icon:(NSImage *)anIcon info:(NSDictionary *)anInfo
{
  PCNavigatorItem *item = [[[self alloc] init] autorelease];
  item->title = [aTitle copy];
  item->icon = [anIcon retain];
  item->info = [anInfo retain];
  item->children = [NSMutableArray new];
  return item;
}
- (NSString *)title { return title; }
- (NSImage *)icon { return icon; }
- (NSDictionary *)info { return info; }
- (NSMutableArray *)children { return children; }
- (void)dealloc
{
  [title release]; [icon release]; [toolTip release];
  [info release]; [children release];
  [super dealloc];
}
@end

void PCAlignNavigatorCell(NSTableCellView *cell) {
	NSImageView *image = [cell imageView];
	NSTextField *label = [cell textField];
	NSRect imageFrame = [image frame];
	CGFloat spacing = NSMinX([label frame]) - NSMaxX(imageFrame);

	[image setTranslatesAutoresizingMaskIntoConstraints:NO];
	[label setTranslatesAutoresizingMaskIntoConstraints:NO];
	[[label cell] setUsesSingleLineMode:YES];
	[[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
	[cell addConstraints:@[
		[[image leadingAnchor] constraintEqualToAnchor:[cell leadingAnchor] constant:NSMinX(imageFrame)],
		[[image centerYAnchor] constraintEqualToAnchor:[cell centerYAnchor]],
		[[image widthAnchor] constraintEqualToConstant:NSWidth(imageFrame)],
		[[image heightAnchor] constraintEqualToConstant:NSHeight(imageFrame)],
		[[label leadingAnchor] constraintEqualToAnchor:[image trailingAnchor] constant:spacing],
		[[label trailingAnchor] constraintEqualToAnchor:[cell trailingAnchor] constant:-2],
		[[label centerYAnchor] constraintEqualToAnchor:[image centerYAnchor]]
	]];
}

void PCMakeSourceList(NSTableView *table, NSScrollView *scrollView)
{
#ifdef GNUSTEP
  [table setSelectionHighlightStyle:NSTableViewSelectionHighlightStyleSourceList];
#else
  /* The source list draws no background of its own; the sidebar's visual
   * effect view shows through. */
  [table setStyle:NSTableViewStyleSourceList];
  [table setBackgroundColor:[NSColor clearColor]];
  [scrollView setDrawsBackground:NO];
#endif
}

NSView *PCAddNavigatorFilterBar(NSView *view, NSScrollView *scrollView)
{
  NSRect bounds = [view bounds];
  CGFloat height = 34;
  NSView *bar = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(bounds), height)] autorelease];

  [scrollView setFrame:NSMakeRect(0, height, NSWidth(bounds), NSHeight(bounds) - height)];
  [bar setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  [view addSubview:bar];
  return bar;
}

void PCConfigureNavigatorFilterField(NSTextField *field)
{
  [field setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize] - 1]];
  [[field cell] setControlSize:NSControlSizeSmall];
  [field setBezelStyle:NSTextFieldRoundedBezel];
  [[field cell] setPlaceholderString:@"Filter"];
  [[field cell] setWraps:NO];
  [[field cell] setScrollable:YES];
  [field setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
}

static NSTableCellView *NavigatorCell(void)
{
  NSTableCellView *cell = [[[NSTableCellView alloc] initWithFrame:NSMakeRect(0,0,230,24)] autorelease];
  NSImageView *image = [[[NSImageView alloc] initWithFrame:NSMakeRect(2,4,16,16)] autorelease];
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(24,0,204,24)] autorelease];

  [cell setIdentifier:@"NavigatorItem"];
  [label setEditable:NO]; [label setSelectable:NO];
  [label setBezeled:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
  [label setFont:[NSFont systemFontOfSize:12]];
  [cell addSubview:image]; [cell addSubview:label];
  [cell setImageView:image]; [cell setTextField:label];
	PCAlignNavigatorCell(cell);
  [label bind:NSValueBinding toObject:cell withKeyPath:@"objectValue.title" options:nil];
  [image bind:NSValueBinding toObject:cell withKeyPath:@"objectValue.icon" options:nil];
  return cell;
}

static NSImage *SmallIcon(NSString *name)
{
  return [NSImage imageNamed:name];
}

// ============================================================================
// ==== PCNavigator
// ============================================================================

/* A navigator's outline, with Copy (the Edit menu, Command-C and the context
 * menu) for the selected rows; the navigator gives the text. */
@interface PCNavigatorOutlineView : NSOutlineView
{
  @public
  PCNavigator *navigator;       // not retained
}
@end

@implementation PCNavigatorOutlineView

- (NSArray *)_selectedItems
{
  NSMutableArray *items = [NSMutableArray array];
  NSIndexSet     *rows = [self selectedRowIndexes];
  NSUInteger     row;

  for (row = [rows firstIndex]; row != NSNotFound; row = [rows indexGreaterThanIndex:row])
  {
    [items addObject:[self itemAtRow:row]];
  }
  return items;
}

- (NSString *)_textToCopy
{
  NSArray *items = [self _selectedItems];

  return [items count] ? [navigator textForCopyingItems:items] : nil;
}

- (void)copy:(id)sender
{
  NSString     *text = [self _textToCopy];
  NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];

  if ([text length] == 0)
  {
    NSBeep();
    return;
  }
  [pasteboard declareTypes:[NSArray arrayWithObject:NSPasteboardTypeString] owner:nil];
  [pasteboard setString:text forType:NSPasteboardTypeString];
}

/* Not -validateMenuItem:, which NSOutlineView doesn't implement on macOS. */
- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
  if ([item action] == @selector(copy:))
  {
    return [[self _textToCopy] length] > 0;
  }
  return [super validateUserInterfaceItem:item];
}

- (NSMenu *)menuForEvent:(NSEvent *)event
{
  NSInteger row = [self rowAtPoint:[self convertPoint:[event locationInWindow] fromView:nil]];
  NSMenu    *menu;

  /* The clicked row, unless it is part of the selection. */
  if (row >= 0 && ![self isRowSelected:row])
  {
    [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  }
  if ([[self _textToCopy] length] == 0)
  {
    return [super menuForEvent:event];
  }
  menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  [[menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""] setTarget:self];
  return menu;
}

@end


@implementation PCNavigator

- (id)initWithProject:(PCProject *)aProject
{
  if ((self = [super init]))
  {
    NSTableColumn *column;

    project = aProject;
    roots = [NSMutableArray new];
    view = [[NSView alloc] initWithFrame:NSMakeRect(0,0,240,400)];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    scrollView = [[NSScrollView alloc] initWithFrame:[view bounds]];
    [scrollView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [scrollView setBorderType:NSNoBorder];
    [scrollView setHasVerticalScroller:YES];
    [scrollView setHasHorizontalScroller:NO];
    [scrollView setAutohidesScrollers:YES];
    outline = [[PCNavigatorOutlineView alloc] initWithFrame:[[scrollView contentView] bounds]];
    ((PCNavigatorOutlineView *)outline)->navigator = self;
    column = [[NSTableColumn alloc] initWithIdentifier:@"Navigator"];
    [column setWidth:230];
    [column setMinWidth:80];
    [outline addTableColumn:column];
    [outline setOutlineTableColumn:column];
    [column release];
    [outline setHeaderView:nil];
    [outline setGridStyleMask:NSTableViewGridNone];
#ifdef GNUSTEP
    [outline _registerPrototypeViews:[NSArray arrayWithObject:NavigatorCell()]];
#endif
    [outline setRowHeight:24];
    [outline setIndentationPerLevel:14];
    [outline setAllowsEmptySelection:YES];
    [outline setColumnAutoresizingStyle:NSTableViewFirstColumnOnlyAutoresizingStyle];
    [outline setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [outline setDataSource:(id)self];
    [outline setDelegate:(id)self];
    PCMakeSourceList(outline, scrollView);
    [scrollView setDocumentView:outline];
#ifndef GNUSTEP
    /* The source list style insets the rows. The column must fit between
     * the insets, or it doesn't grow with the table. */
    [outline sizeLastColumnToFit];
#endif
    [view addSubview:scrollView];
  }
  return self;
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [outline setDelegate:nil];
  [outline setDataSource:nil];
  [outline release];
  [scrollView release];
  [view release];
  [roots release];
  [super dealloc];
}

- (NSView *)view { return view; }
- (NSOutlineView *)outlineView { return outline; }
- (NSArray *)rootItems { return roots; }
- (void)reloadItems { }
- (void)selectionDidChange:(PCNavigatorItem *)item { }
- (NSString *)textForCopyingItems:(NSArray *)items { return nil; }

- (void)_reloadOutlineExpandingAll
{
  updatingSelection = YES;
  [outline reloadData];
  for (PCNavigatorItem *item in roots)
  {
    if ([item->children count])
    {
      [outline expandItem:item];
    }
  }
  updatingSelection = NO;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification
{
  NSInteger row = [outline selectedRow];

  if (updatingSelection)
  {
    return;
  }
  [self selectionDidChange:row >= 0 ? [outline itemAtRow:row] : nil];
}

- (NSInteger)outlineView:(NSOutlineView *)v numberOfChildrenOfItem:(id)item
{
  return item ? [((PCNavigatorItem *)item)->children count] : [roots count];
}

- (id)outlineView:(NSOutlineView *)v child:(NSInteger)index ofItem:(id)item
{
  return [(item ? ((PCNavigatorItem *)item)->children : roots) objectAtIndex:index];
}

- (BOOL)outlineView:(NSOutlineView *)v isItemExpandable:(id)item
{
  return [((PCNavigatorItem *)item)->children count] > 0;
}

- (id)outlineView:(NSOutlineView *)v objectValueForTableColumn:(NSTableColumn *)column byItem:(id)item
{
#ifdef GNUSTEP
  return ((PCNavigatorItem *)item)->title;
#else
  /* Cocoa sets the cell view's objectValue from this; its bindings need
   * the item. */
  return item;
#endif
}

- (NSView *)outlineView:(NSOutlineView *)v viewForTableColumn:(NSTableColumn *)column item:(id)item
{
  NSTableCellView *cell = NavigatorCell();
  [cell setObjectValue:item];
  [cell setToolTip:((PCNavigatorItem *)item)->toolTip];
  return cell;
}

@end

// ============================================================================
// ==== Search
// ============================================================================

static NSPasteboard *FindPasteboard(void)
{
#ifdef GNUSTEP
  return [NSPasteboard pasteboardWithName:NSFindPboard];
#else
  return [NSPasteboard pasteboardWithName:NSPasteboardNameFind];
#endif
}

/* The snippet starts close to the match so it remains visible in a narrow
 * navigator, even when the source has very long lines. */
static NSDictionary *SearchMatch(NSString *text, NSTextCheckingResult *result, NSUInteger line,
                                  NSUInteger start, NSUInteger contentsEnd)
{
  NSRange range = [result range];
  NSUInteger location = MIN(range.location, contentsEnd);
  NSUInteger from = location - MIN(location - start, 16);
  NSUInteger to = location + MIN(contentsEnd - location, 140);
  NSRange snippet = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(from, to - from)];
  NSString *prefix = [NSString stringWithFormat:@"%lu: %@", (unsigned long)line,
                      snippet.location > start ? @"…" : @""];
  NSString *title = [NSString stringWithFormat:@"%@%@%@", prefix,
                     [text substringWithRange:snippet], NSMaxRange(snippet) < contentsEnd ? @"…" : @""];
  NSRange highlight = NSIntersectionRange(range, snippet);

  if (highlight.length > 0) highlight.location = [prefix length] + highlight.location - snippet.location;
  return @{@"Line": @(line), @"Range": [NSValue valueWithRange:range],
           @"MatchedText": [text substringWithRange:range], @"Title": title,
           @"Highlight": [NSValue valueWithRange:highlight], @"Result": result};
}

static NSArray *SearchMatches(NSString *text, NSRegularExpression *expression, NSThread *thread)
{
  NSMutableArray *matches = [NSMutableArray array];
  NSUInteger length = [text length];
  __block NSUInteger line = 1, start = 0, end = 0, contentsEnd = 0;

  if (length)
    [text getLineStart:NULL end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(0, 0)];
  [expression enumerateMatchesInString:text options:NSMatchingReportProgress range:NSMakeRange(0, length)
                            usingBlock:^(NSTextCheckingResult *result, NSMatchingFlags flags, BOOL *stop) {
    if ([thread isCancelled])
    {
      *stop = YES;
      return;
    }
    if (!result) return;  // progress report
    NSRange range = [result range];
    while (range.location >= end && end < length)
    {
      line++;
      start = end;
      [text getLineStart:NULL end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(start, 0)];
    }
    if (range.location == length && contentsEnd < end)
    {
      line++;
      start = contentsEnd = end;
    }
    [matches addObject:SearchMatch(text, result, line, start, contentsEnd)];
  }];
  return matches;
}

/* Replacement templates use the capture ranges of the original match, so
 * lookbehind and lookahead continue to work when replacing just one match. */
static NSArray *SearchReplacementParts(NSString *replacement, NSUInteger captureCount)
{
  NSMutableArray *parts = [NSMutableArray array];
  NSMutableString *literal = [NSMutableString string];
  NSUInteger length = [replacement length];

  for (NSUInteger i = 0; i < length; i++)
  {
    unichar c = [replacement characterAtIndex:i];
    if (c == '\\' && i + 1 < length)
    {
      [literal appendString:[replacement substringWithRange:NSMakeRange(++i, 1)]];
    }
    else if (c == '$' && i + 1 < length &&
             [replacement characterAtIndex:i + 1] >= '0' && [replacement characterAtIndex:i + 1] <= '9')
    {
      NSUInteger capture = [replacement characterAtIndex:++i] - '0';
      if (capture > captureCount) return nil;
      while (i + 1 < length)
      {
        unichar digit = [replacement characterAtIndex:i + 1];
        if (digit < '0' || digit > '9' || capture > (NSUIntegerMax - (digit - '0')) / 10) break;
        NSUInteger next = capture * 10 + digit - '0';
        if (next > captureCount) break;
        capture = next;
        i++;
      }
      if ([literal length])
      {
        [parts addObject:[NSString stringWithString:literal]];
        [literal setString:@""];
      }
      [parts addObject:@(capture)];
    }
    else
    {
      [literal appendString:[replacement substringWithRange:NSMakeRange(i, 1)]];
    }
  }
  if ([literal length]) [parts addObject:[NSString stringWithString:literal]];
  return parts;
}

static NSString *SearchReplacement(NSArray *parts, NSTextCheckingResult *result, NSString *source)
{
  NSMutableString *replacement = [NSMutableString string];
  for (id part in parts)
  {
    if ([part isKindOfClass:[NSNumber class]])
    {
      NSRange capture = [result rangeAtIndex:[part unsignedIntegerValue]];
      if (capture.location != NSNotFound)
        [replacement appendString:[source substringWithRange:capture]];
    }
    else [replacement appendString:part];
  }
  return replacement;
}

/* Change the smallest range containing all the replacements as one undoable
 * editing operation, retaining the attributes of the intervening source. */
static BOOL ApplySearchReplacements(NSTextView *textView, NSArray *changes)
{
  NSRange first = [[[changes firstObject] objectForKey:@"Range"] rangeValue];
  NSRange last = [[[changes lastObject] objectForKey:@"Range"] rangeValue];
  NSRange affected = NSMakeRange(first.location, NSMaxRange(last) - first.location);
  NSTextStorage *storage = [textView textStorage];
  NSMutableAttributedString *updated = [[[storage attributedSubstringFromRange:affected] mutableCopy] autorelease];

  for (NSDictionary *change in [changes reverseObjectEnumerator])
  {
    NSRange range = [[change objectForKey:@"Range"] rangeValue];
    range.location -= affected.location;
    [updated replaceCharactersInRange:range withString:[change objectForKey:@"Replacement"]];
  }
  if (affected.length == 0 && [updated length])
    [updated setAttributes:[textView typingAttributes] range:NSMakeRange(0, [updated length])];

  [textView breakUndoCoalescing];
  if (![textView shouldChangeTextInRange:affected replacementString:[updated string]]) return NO;
  [storage replaceCharactersInRange:affected withAttributedString:updated];
  [textView didChangeText];
  [textView breakUndoCoalescing];
  [[textView undoManager] setActionName:@"Replace"];
  return YES;
}

@implementation PCSearchNavigator

- (id)initWithProject:(PCProject *)aProject
{
  if ((self = [super initWithProject:aProject]))
  {
    NSRect bounds = [view bounds];
    searchBar = [[[NSView alloc] initWithFrame:NSMakeRect(0, NSHeight(bounds) - 118,
                                                          NSWidth(bounds), 118)] autorelease];
    [searchBar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [scrollView setFrame:NSMakeRect(0, 0, NSWidth(bounds), NSHeight(bounds) - 118)];

    operationMode = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(6, 90, NSWidth(bounds) - 12, 24)
                                               pullsDown:NO] autorelease];
    [operationMode addItemsWithTitles:@[@"Find", @"Replace"]];
    [[operationMode cell] setControlSize:NSControlSizeSmall];
    [operationMode setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [operationMode setAutoresizingMask:NSViewWidthSizable];
    [operationMode setTarget:self];
    [operationMode setAction:@selector(operationModeChanged:)];
    [searchBar addSubview:operationMode];

    searchField = [[[NSSearchField alloc] initWithFrame:NSMakeRect(6, 62, NSWidth(bounds) - 12, 24)] autorelease];
    [[searchField cell] setPlaceholderString:@"Search in Project"];
    [[searchField cell] setSendsWholeSearchString:YES];
    [searchField setContinuous:NO];
    [searchField setToolTip:@"Search in Project"];
    [searchField setAutoresizingMask:NSViewWidthSizable];
    [searchField setTarget:self];
    [searchField setAction:@selector(search:)];
    [searchField setDelegate:(id)self];
    [searchBar addSubview:searchField];

    searchMode = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(6, 35, NSWidth(bounds) - 104, 24)
                                            pullsDown:NO] autorelease];
    [searchMode addItemsWithTitles:@[@"Text", @"Whole Words", @"Regular Expression"]];
    [[searchMode cell] setControlSize:NSControlSizeSmall];
    [searchMode setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [searchMode setAutoresizingMask:NSViewWidthSizable];
    [searchMode setTarget:self];
    [searchMode setAction:@selector(search:)];
    [searchBar addSubview:searchMode];

    matchCase = [[[NSButton alloc] initWithFrame:NSMakeRect(NSWidth(bounds) - 94, 35, 90, 24)] autorelease];
    [matchCase setButtonType:NSButtonTypeSwitch];
    [matchCase setTitle:@"Match Case"];
    [[matchCase cell] setControlSize:NSControlSizeSmall];
    [matchCase setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [matchCase setAutoresizingMask:NSViewMinXMargin];
    [matchCase setTarget:self];
    [matchCase setAction:@selector(search:)];
    [searchBar addSubview:matchCase];

    replacementField = [[[NSTextField alloc] initWithFrame:NSMakeRect(6, 88, NSWidth(bounds) - 12, 24)] autorelease];
    [[replacementField cell] setPlaceholderString:@"Replace With"];
    [[replacementField cell] setUsesSingleLineMode:YES];
    [replacementField setToolTip:@"Replacement text (empty to delete the match)"];
    [replacementField setAutoresizingMask:NSViewWidthSizable];
    [replacementField setHidden:YES];
    [searchBar addSubview:replacementField];

    CGFloat buttonWidth = (NSWidth(bounds) - 18) / 2;
    replaceButton = [[[NSButton alloc] initWithFrame:NSMakeRect(6, 34, buttonWidth, 24)] autorelease];
    [replaceButton setTitle:@"Replace"];
    [replaceButton setBezelStyle:NSBezelStyleRounded];
    [[replaceButton cell] setControlSize:NSControlSizeSmall];
    [replaceButton setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [replaceButton setToolTip:@"Replace the selected match"];
    [replaceButton setAutoresizingMask:NSViewWidthSizable | NSViewMaxXMargin];
    [replaceButton setTarget:self];
    [replaceButton setAction:@selector(replaceSelected:)];
    [replaceButton setEnabled:NO];
    [replaceButton setHidden:YES];
    [searchBar addSubview:replaceButton];

    replaceAllButton = [[[NSButton alloc] initWithFrame:NSMakeRect(12 + buttonWidth, 34, buttonWidth, 24)] autorelease];
    [replaceAllButton setTitle:@"Replace All"];
    [replaceAllButton setBezelStyle:NSBezelStyleRounded];
    [[replaceAllButton cell] setControlSize:NSControlSizeSmall];
    [replaceAllButton setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [replaceAllButton setToolTip:@"Replace all editable matches in the project"];
    [replaceAllButton setAutoresizingMask:NSViewWidthSizable | NSViewMinXMargin];
    [replaceAllButton setTarget:self];
    [replaceAllButton setAction:@selector(replaceAll:)];
    [replaceAllButton setEnabled:NO];
    [replaceAllButton setHidden:YES];
    [searchBar addSubview:replaceAllButton];

    searchStatus = [[[NSTextField alloc] initWithFrame:NSMakeRect(8, 6, NSWidth(bounds) - 16, 23)] autorelease];
    [searchStatus setEditable:NO];
    [searchStatus setSelectable:NO];
    [searchStatus setBordered:NO];
    [searchStatus setDrawsBackground:NO];
    [searchStatus setFont:[NSFont systemFontOfSize:[NSFont smallSystemFontSize]]];
    [searchStatus setTextColor:[NSColor secondaryLabelColor]];
    [searchStatus setStringValue:@"Press Return to search"];
    [[searchStatus cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [searchStatus setAutoresizingMask:NSViewWidthSizable];
    [searchBar addSubview:searchStatus];
    [view addSubview:searchBar];
    [outline setRowHeight:22];
  }
  return self;
}

- (void)dealloc
{
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_focusSearchField) object:nil];
  [self cancelSearch];
  [searchParameters release];
  [replacementSummary release];
  [nextMatch release];
  [super dealloc];
}

- (void)_setSearchStatus:(NSString *)status
{
  [searchStatus setStringValue:status];
  [searchStatus setToolTip:status];
}

- (BOOL)_hasCurrentSearchResults
{
  return searchParameters && !searchThread &&
    [[searchParameters objectForKey:@"Query"] isEqual:[searchField stringValue]] &&
    [[searchParameters objectForKey:@"Mode"] integerValue] == [searchMode indexOfSelectedItem] &&
    [[searchParameters objectForKey:@"Case"] boolValue] == ([matchCase state] == NSControlStateValueOn);
}

- (PCNavigatorItem *)_selectedMatch
{
  NSInteger row = [outline selectedRow];
  PCNavigatorItem *item = row >= 0 ? [outline itemAtRow:row] : nil;
  return [[item info] objectForKey:@"Range"] ? item : nil;
}

- (void)_updateReplaceButtons
{
  BOOL ready = [operationMode indexOfSelectedItem] == 1 && [self _hasCurrentSearchResults];
  BOOL any = NO;
  if (ready)
    for (PCNavigatorItem *group in roots)
      if ([[group->info objectForKey:@"Editable"] boolValue])
      {
        any = YES;
        break;
      }

  PCNavigatorItem *selected = [self _selectedMatch];
  PCNavigatorItem *group = selected ? [outline parentForItem:selected] : nil;
  [replaceButton setEnabled:ready && [[[group info] objectForKey:@"Editable"] boolValue]];
  [replaceAllButton setEnabled:any];
}

- (void)operationModeChanged:(id)sender
{
  BOOL replace = [operationMode indexOfSelectedItem] == 1;
  NSRect bounds = [view bounds];
  CGFloat height = replace ? 170 : 118;
  [searchBar setFrame:NSMakeRect(0, NSHeight(bounds) - height, NSWidth(bounds), height)];
  [scrollView setFrame:NSMakeRect(0, 0, NSWidth(bounds), MAX(0, NSHeight(bounds) - height))];
  [operationMode setFrameOrigin:NSMakePoint(6, height - 28)];
  [searchField setFrameOrigin:NSMakePoint(6, height - 56)];
  [replacementField setFrameOrigin:NSMakePoint(6, height - 82)];
  [searchMode setFrameOrigin:NSMakePoint(6, replace ? 61 : 35)];
  [matchCase setFrameOrigin:NSMakePoint(NSWidth(bounds) - 94, replace ? 61 : 35)];
  [replacementField setHidden:!replace];
  [replaceButton setHidden:!replace];
  [replaceAllButton setHidden:!replace];
  [searchField setNextKeyView:replace ? (NSView *)replacementField : (NSView *)searchMode];
  [replacementField setNextKeyView:searchMode];
  [self _updateReplaceButtons];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
  if ([notification object] == searchField)
    [self _updateReplaceButtons];
}

- (void)_focusSearchField
{
  NSWindow *window = [searchField window];
  if (!window) return;
  [window displayIfNeeded];
  /* Let the window focus the field's native control, if the active theme
   * provides one. Otherwise AppKit creates its ordinary field editor. */
  if (![searchField currentEditor])
    [window makeFirstResponder:searchField];
  [[searchField currentEditor] selectAll:self];
}

- (void)focusSearchField
{
  /* Command-E (Enter Selection) and the standard Find panel use this
   * pasteboard. Take its latest value before focusing the project search. */
  NSString *query = [FindPasteboard() stringForType:NSPasteboardTypeString];
  if ([query length] && ![query isEqualToString:[searchField stringValue]])
    [searchField setStringValue:query];
  [self _updateReplaceButtons];

#ifdef GNUSTEP
  /* A native theme may need to show the newly selected tab after the
   * current event before its search field can take keyboard focus. */
  [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_focusSearchField) object:nil];
  [self performSelector:@selector(_focusSearchField) withObject:nil afterDelay:0];
#else
  [self _focusSearchField];
#endif
}

- (void)cancelSearch
{
  [searchThread cancel];
  [searchThread release];
  searchThread = nil;
}

- (void)search:(id)sender
{
  [self _searchWithSummary:nil nextMatch:nil];
}

- (void)_searchWithSummary:(NSString *)summary nextMatch:(NSDictionary *)followingMatch
{
  NSString *query = [searchField stringValue];
  [self cancelSearch];
  DESTROY(searchParameters);
  ASSIGN(replacementSummary, summary);
  ASSIGN(nextMatch, followingMatch);
  [outline deselectAll:self];
  [roots removeAllObjects];
  [self _reloadOutlineExpandingAll];
  [self _updateReplaceButtons];
  if (![query length])
  {
    [self _setSearchStatus:@"Press Return to search"];
    return;
  }

  NSPasteboard *pasteboard = FindPasteboard();
  if (![query isEqualToString:[pasteboard stringForType:NSPasteboardTypeString]])
  {
    NSData *findOptions = [pasteboard dataForType:NSPasteboardTypeTextFinderOptions];
    NSArray *types = findOptions ? @[NSPasteboardTypeString, NSPasteboardTypeTextFinderOptions]
                                 : @[NSPasteboardTypeString];
    [pasteboard declareTypes:types owner:nil];
    [pasteboard setString:query forType:NSPasteboardTypeString];
    if (findOptions) [pasteboard setData:findOptions forType:NSPasteboardTypeTextFinderOptions];
  }

  NSInteger mode = [searchMode indexOfSelectedItem];
  NSString *pattern = mode == 2 ? query : [NSRegularExpression escapedPatternForString:query];
  if (mode == 1) pattern = [NSString stringWithFormat:@"(?<!\\w)%@(?!\\w)", pattern];
  NSRegularExpressionOptions options = NSRegularExpressionAnchorsMatchLines;
  if ([matchCase state] != NSControlStateValueOn) options |= NSRegularExpressionCaseInsensitive;
  NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern
                                                                             options:options error:NULL];
  if (!expression)
  {
    [self _setSearchStatus:@"Invalid regular expression"];
    return;
  }
  searchParameters = [@{@"Query": [NSString stringWithString:query], @"Mode": @(mode),
                         @"Case": @([matchCase state] == NSControlStateValueOn),
                         @"Expression": expression} retain];

  /* Take a snapshot of unsaved text on the main thread. The worker only
   * reads immutable strings and files, never the project or its editors. */
  NSMutableDictionary *unsaved = [NSMutableDictionary dictionary];
  for (id<CodeEditor> editor in [[project projectEditor] allEditors])
  {
    if ([editor isEdited] && [editor respondsToSelector:@selector(sourceText)] && [editor sourceText])
      [unsaved setObject:[[[editor sourceText] copy] autorelease]
                  forKey:[[editor path] stringByStandardizingPath]];
  }
  NSDictionary *encodings = [[project projectDict] objectForKey:@"XCODE_FILE_ENCODINGS"];
  NSMutableSet *editableFiles = [NSMutableSet set];
  NSArray *files = [[project projectBrowser] projectFilePathsWithEditableFiles:editableFiles];
  NSDictionary *request = @{@"Files": files, @"EditableFiles": editableFiles,
                            @"Unsaved": unsaved, @"Encodings": encodings ?: @{},
                            @"Expression": expression};
  [self _setSearchStatus:@"Searching…"];
  searchThread = [[NSThread alloc] initWithTarget:self selector:@selector(_searchFiles:) object:request];
  [searchThread start];
}

- (void)_searchFiles:(NSDictionary *)request
{
  @autoreleasepool
  {
    NSThread *thread = [NSThread currentThread];
    NSMutableArray *files = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    PCFileManager *fileManager = [[[PCFileManager alloc] init] autorelease];
    NSRegularExpression *expression = [request objectForKey:@"Expression"];
    NSUInteger count = 0;

    for (NSString *path in [request objectForKey:@"Files"])
    {
      if ([thread isCancelled]) return;
      @autoreleasepool
      {
        /* XIBs open in the visual editor, which has no text selection. */
        if ([[[path pathExtension] lowercaseString] isEqual:@"xib"]) continue;
        NSString *text = [[request objectForKey:@"Unsaved"] objectForKey:path];
        if (!text)
        {
          NSDictionary *attributes = [fm attributesOfItemAtPath:[path stringByResolvingSymlinksInPath] error:NULL];
          if (![[attributes fileType] isEqual:NSFileTypeRegular] ||
              ![fileManager isTextFile:path]) continue;
          NSStringEncoding encoding, projectEncoding = [[[request objectForKey:@"Encodings"] objectForKey:path] unsignedIntegerValue];
          BOOL hasBOM;
          text = PCReadSourceText(path, projectEncoding, &encoding, &hasBOM);
        }
        if (!text) continue;
        NSArray *matches = SearchMatches(text, expression, thread);
        if ([matches count])
        {
          BOOL editable = [[request objectForKey:@"EditableFiles"] containsObject:path] &&
                          [fm isWritableFileAtPath:path];
          [files addObject:@{@"File": path, @"Matches": matches, @"Source": text, @"Editable": @(editable)}];
          count += [matches count];
        }
      }
    }
    if (![thread isCancelled])
      [self performSelectorOnMainThread:@selector(_showSearchResults:)
                             withObject:@{@"Thread": thread, @"Files": files, @"Count": @(count)}
                          waitUntilDone:NO];
  }
}

- (void)_showSearchResults:(NSDictionary *)results
{
  if ([results objectForKey:@"Thread"] != searchThread) return;
  [self cancelSearch];
  NSArray *files = [results objectForKey:@"Files"];
  NSUInteger count = [[results objectForKey:@"Count"] unsignedIntegerValue];
  for (NSDictionary *file in files)
  {
    NSString *path = [file objectForKey:@"File"];
    NSArray *matches = [file objectForKey:@"Matches"];
    NSString *title = [NSString stringWithFormat:@"%@ (%lu)", [path lastPathComponent], (unsigned long)[matches count]];
    NSImage *icon = PCFileTypeIcon([path pathExtension]) ?: [[NSWorkspace sharedWorkspace] iconForFile:path];
    NSDictionary *groupInfo = @{@"File": path, @"Source": [file objectForKey:@"Source"],
                                 @"Editable": [file objectForKey:@"Editable"]};
    PCNavigatorItem *group = [PCNavigatorItem itemWithTitle:title icon:icon info:groupInfo];
    group->toolTip = [path copy];
    for (NSDictionary *match in matches)
    {
      NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:match];
      [info setObject:path forKey:@"File"];
      PCNavigatorItem *item = [PCNavigatorItem itemWithTitle:[match objectForKey:@"Title"] icon:nil info:info];
      item->toolTip = [[NSString alloc] initWithFormat:@"%@:%@", path, [match objectForKey:@"Line"]];
      [group->children addObject:item];
    }
    [roots addObject:group];
  }
  NSString *status = count ? [NSString stringWithFormat:@"%lu %@ in %lu %@",
      (unsigned long)count, count == 1 ? @"result" : @"results",
      (unsigned long)[files count], [files count] == 1 ? @"file" : @"files"] : @"No results";
  if (replacementSummary)
    status = [NSString stringWithFormat:@"%@ · %@", replacementSummary, status];
  [self _setSearchStatus:status];
  DESTROY(replacementSummary);
  [self _reloadOutlineExpandingAll];
  [self _updateReplaceButtons];
  if (nextMatch)
  {
    NSString *path = [nextMatch objectForKey:@"File"];
    NSUInteger offset = [[nextMatch objectForKey:@"Offset"] unsignedIntegerValue];
    for (PCNavigatorItem *group in roots)
    {
      if (![[group->info objectForKey:@"File"] isEqual:path]) continue;
      for (PCNavigatorItem *item in group->children)
      {
        if ([[item->info objectForKey:@"Range"] rangeValue].location >= offset)
        {
          NSInteger row = [outline rowForItem:item];
          if (row >= 0)
          {
            [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
            [outline scrollRowToVisible:row];
          }
          break;
        }
      }
      break;
    }
    DESTROY(nextMatch);
  }
}

- (NSUInteger)_replaceMatches:(NSArray *)matches
                      inGroup:(PCNavigatorItem *)group
                        parts:(NSArray *)parts
                      skipped:(NSUInteger *)skipped
                 modifiedPath:(NSString **)modifiedPath
{
  NSString *path = [group->info objectForKey:@"File"];
  NSString *source = [group->info objectForKey:@"Source"];
  NSMutableArray *changes = [NSMutableArray array];

  for (PCNavigatorItem *item in matches)
  {
    NSString *replacement = SearchReplacement(parts, [item->info objectForKey:@"Result"], source);
    if (![replacement isEqual:[item->info objectForKey:@"MatchedText"]])
      [changes addObject:@{@"Range": [item->info objectForKey:@"Range"], @"Replacement": replacement}];
  }
  if (![changes count]) return 0;

  PCProjectBrowser *browser = [project projectBrowser];
  PCProjectEditor *manager = [project projectEditor];
  if (![browser isEditableFileAtPath:path] || ![[NSFileManager defaultManager] isWritableFileAtPath:path])
  {
    *skipped += [changes count];
    return 0;
  }

  id<CodeEditor> editor = [manager editorForFile:path];
  NSString *resolvedPath = [path stringByResolvingSymlinksInPath];
  /* The same file can be referenced by a symlink or another project group.
   * Never create a second edited buffer for a file that is already open. */
  for (id<CodeEditor> candidate in [manager allEditors])
  {
    if (![[[candidate path] stringByResolvingSymlinksInPath] isEqual:resolvedPath]) continue;
    if (editor && editor != candidate)
    {
      *skipped += [changes count];
      return 0;
    }
    editor = candidate;
  }
  if (!editor)
  {
    editor = [manager openEditorForFile:path editable:YES windowed:NO];
    [editor setCategoryPath:[browser categoryPathForFilePath:path]];
  }
  if ([editor respondsToSelector:@selector(reloadFileIfChanged)])
    [editor reloadFileIfChanged];
  NSTextView *textView = (NSTextView *)[editor editorView];

  /* Replace only matches from the searched version of the file. If its
   * text changed in an editor or on disk, refresh the search first. */
  if (![textView isKindOfClass:[NSTextView class]] || ![textView isEditable] ||
      ![[textView string] isEqualToString:source] || !ApplySearchReplacements(textView, changes))
  {
    *skipped += [changes count];
    return 0;
  }
  *modifiedPath = [editor path];
  return [changes count];
}

- (NSDictionary *)_matchFollowing:(PCNavigatorItem *)selected parts:(NSArray *)parts
{
  PCNavigatorItem *group = [outline parentForItem:selected];
  if (!group) return nil;
  NSUInteger index = [group->children indexOfObjectIdenticalTo:selected];
  if (index != NSNotFound && index + 1 < [group->children count])
  {
    NSRange range = [[selected->info objectForKey:@"Range"] rangeValue];
    NSString *replacement = SearchReplacement(parts, [selected->info objectForKey:@"Result"],
                                               [group->info objectForKey:@"Source"]);
    return @{@"File": [group->info objectForKey:@"File"], @"Offset": @(range.location + [replacement length])};
  }
  index = [roots indexOfObjectIdenticalTo:group];
  if (index == NSNotFound) return nil;
  for (NSUInteger i = index + 1; i < [roots count]; i++)
  {
    PCNavigatorItem *following = [roots objectAtIndex:i];
    if ([[following->info objectForKey:@"Editable"] boolValue])
      return @{@"File": [following->info objectForKey:@"File"], @"Offset": @0};
  }
  return nil;
}

- (void)_replaceAllMatches:(BOOL)all
{
  if ([operationMode indexOfSelectedItem] != 1 || ![self _hasCurrentSearchResults])
  {
    [self _updateReplaceButtons];
    [self _setSearchStatus:searchThread ? @"Searching…" : @"Press Return to search"];
    return;
  }
  PCNavigatorItem *selected = all ? nil : [self _selectedMatch];
  if (!all && !selected) return;

  NSString *replacement = [replacementField stringValue];
  NSRegularExpression *expression = [searchParameters objectForKey:@"Expression"];
  NSArray *parts = [[searchParameters objectForKey:@"Mode"] integerValue] == 2
    ? SearchReplacementParts(replacement, [expression numberOfCaptureGroups]) : @[replacement];
  if (!parts)
  {
    [self _setSearchStatus:@"Invalid capture group in replacement"];
    return;
  }

  PCNavigatorItem *selectionGroup = selected ? [outline parentForItem:selected] : nil;
  if (!all && !selectionGroup) return;
  NSArray *groups = all ? [[roots copy] autorelease] : @[selectionGroup];
  NSDictionary *followingMatch = selected ? [self _matchFollowing:selected parts:parts] : nil;
  NSUInteger replaced = 0, skipped = 0, files = 0;
  NSString *firstModifiedPath = nil;
  NSMutableSet *modifiedFiles = [NSMutableSet set];

  for (PCNavigatorItem *group in groups)
  {
    NSArray *matches = all ? group->children : @[selected];
    NSString *resolvedPath = [[group->info objectForKey:@"File"] stringByResolvingSymlinksInPath];
    if ([modifiedFiles containsObject:resolvedPath])
    {
      skipped += [matches count];
      continue;
    }
    NSString *modifiedPath = nil;
    NSUInteger count = [self _replaceMatches:matches inGroup:group parts:parts
                                    skipped:&skipped modifiedPath:&modifiedPath];
    if (count)
    {
      replaced += count;
      files++;
      [modifiedFiles addObject:resolvedPath];
      if (!firstModifiedPath) firstModifiedPath = modifiedPath;
    }
  }

  NSString *summary = replaced ? [NSString stringWithFormat:@"Replaced %lu in %lu %@",
                        (unsigned long)replaced, (unsigned long)files, files == 1 ? @"file" : @"files"]
                               : @"No changes";
  if (skipped)
    summary = [NSString stringWithFormat:@"%@, %lu read-only or changed matches skipped",
               summary, (unsigned long)skipped];
  if (firstModifiedPath)
  {
    [[project projectEditor] orderFrontEditorForFile:firstModifiedPath];
    [[view window] makeFirstResponder:outline];
  }
  if (replaced || skipped)
    [self _searchWithSummary:summary nextMatch:replaced ? followingMatch : nil];
  else [self _setSearchStatus:summary];
}

- (void)replaceSelected:(id)sender
{
  [self _replaceAllMatches:NO];
}

- (void)replaceAll:(id)sender
{
  [self _replaceAllMatches:YES];
}

- (NSView *)outlineView:(NSOutlineView *)v viewForTableColumn:(NSTableColumn *)column item:(id)item
{
  PCNavigatorItem *match = item;
  if (![match->info objectForKey:@"Range"])
    return [super outlineView:v viewForTableColumn:column item:item];

  NSTableCellView *cell = [[[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 22)] autorelease];
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(2, 1, 196, 20)] autorelease];
  [label setEditable:NO];
  [label setSelectable:NO];
  [label setBordered:NO];
  [label setDrawsBackground:NO];
  [label setAutoresizingMask:NSViewWidthSizable];
  [[label cell] setUsesSingleLineMode:YES];
  [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
  NSFont *font = [NSFont systemFontOfSize:11];
  NSMutableAttributedString *title = [[[NSMutableAttributedString alloc] initWithString:match->title
                                            attributes:@{NSFontAttributeName:font}] autorelease];
  NSRange highlight = [[match->info objectForKey:@"Highlight"] rangeValue];
  if (highlight.length)
    [title addAttribute:NSFontAttributeName value:[NSFont boldSystemFontOfSize:11] range:highlight];
  [label setAttributedStringValue:title];
  [cell addSubview:label];
  [cell setTextField:label];
  [cell setToolTip:match->toolTip];
  return cell;
}

- (void)selectionDidChange:(PCNavigatorItem *)item
{
  [self _updateReplaceButtons];
  NSDictionary *match = [item info];
  NSString *path = [match objectForKey:@"File"];
  if (![match objectForKey:@"Range"]) return;
  id<CodeEditor> editor = [[project projectEditor] openEditorForFilePath:path windowed:NO];
  if (!editor) return;

  NSView *editorView = [editor editorView];
  NSRange range = [[match objectForKey:@"Range"] rangeValue];
  if ([editorView isKindOfClass:[NSTextView class]])
  {
    NSTextView *textView = (NSTextView *)editorView;
    NSString *text = [textView string];
    /* A file may have been edited after searching. Only select the saved
     * range if it still contains the original match. */
    if (range.location <= [text length] && range.length <= [text length] - range.location &&
        [[text substringWithRange:range] isEqual:[match objectForKey:@"MatchedText"]])
    {
      [textView setSelectedRange:range];
      [textView scrollRangeToVisible:range];
      [textView centerSelectionInVisibleArea:self];
    }
    else [editor scrollToLineNumber:[[match objectForKey:@"Line"] unsignedIntegerValue]];
  }
  else [editor scrollToLineNumber:[[match objectForKey:@"Line"] unsignedIntegerValue]];
  [[view window] makeFirstResponder:outline];
}

- (NSString *)textForCopyingItems:(NSArray *)items
{
  NSMutableArray *lines = [NSMutableArray array];
  for (PCNavigatorItem *item in items)
  {
    if ([item->info objectForKey:@"Range"])
      [lines addObject:[NSString stringWithFormat:@"%@: %@", item->toolTip, [item->info objectForKey:@"MatchedText"]]];
  }
  return [lines componentsJoinedByString:@"\n"];
}

@end

// ============================================================================
// ==== Breakpoints
// ============================================================================

@implementation PCBreakpointNavigator

- (id)initWithProject:(PCProject *)aProject
{
  if ((self = [super initWithProject:aProject]))
  {
    NSRect bounds = [view bounds];
    NSView *bar = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(bounds), 28)] autorelease];

    [scrollView setFrame:NSMakeRect(0, 28, NSWidth(bounds), NSHeight(bounds) - 28)];
    [bar setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];

    /* Like Xcode's navigator footer: add (with a choice) and remove. */
    addButton = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(4, 2, 44, 24) pullsDown:YES] autorelease];
    [addButton addItemWithTitle:@"+"];
    [addButton addItemWithTitle:@"Add Exception Breakpoint"];
    [addButton addItemWithTitle:@"Add Symbolic Breakpoint…"];
    [[addButton itemAtIndex:1] setTarget:self];
    [[addButton itemAtIndex:1] setAction:@selector(addExceptionBreakpoint:)];
    [[addButton itemAtIndex:2] setTarget:self];
    [[addButton itemAtIndex:2] setAction:@selector(addSymbolicBreakpoint:)];
    [addButton setToolTip:@"Add a breakpoint"];
    [addButton setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [bar addSubview:addButton];

    removeButton = [[[NSButton alloc] initWithFrame:NSMakeRect(52, 2, 30, 24)] autorelease];
    [removeButton setTitle:@"−"];
    [removeButton setToolTip:@"Delete the selected breakpoint"];
    [removeButton setTarget:self];
    [removeButton setAction:@selector(removeSelectedBreakpoint:)];
    [removeButton setEnabled:NO];
    [removeButton setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [bar addSubview:removeButton];
    [view addSubview:bar];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(breakpointsDidChange:)
                                                 name:PCProjectBreakpointNotification object:nil];
    [self reloadItems];
  }
  return self;
}

- (void)breakpointsDidChange:(NSNotification *)notification
{
  [self reloadItems];
}

static NSString *SourceLine(NSString *file, NSUInteger line)
{
  NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
  NSArray *lines = [text componentsSeparatedByString:@"\n"];

  if (line == 0 || line > [lines count])
  {
    return @"";
  }
  return [[lines objectAtIndex:line - 1] stringByTrimmingCharactersInSet:
          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (void)reloadItems
{
  NSMutableDictionary *files = [NSMutableDictionary dictionary];
  NSImage *marker = SmallIcon(@"GSNavigatorBreakpointsTemplate");

  [roots removeAllObjects];
  for (NSDictionary *bp in [project symbolicBreakpoints])
  {
    NSString *symbol = [bp objectForKey:@"Symbol"];
    BOOL exception = [[bp objectForKey:@"Kind"] isEqual:PCBreakpointKindException];
    PCNavigatorItem *item = [PCNavigatorItem itemWithTitle:
                             (exception ? @"Objective-C Exception" : symbol) icon:marker info:bp];
    item->toolTip = [[NSString alloc] initWithFormat:@"Breaks in %@", symbol];
    [roots addObject:item];
  }
  for (NSDictionary *bp in [project breakpoints])
  {
    NSString *file = [project absolutePathForBreakpointFile:[bp objectForKey:@"File"]];
    if ([file isKindOfClass:[NSString class]] && [bp objectForKey:@"Line"])
    {
      NSMutableArray *list = [files objectForKey:file];
      if (!list)
      {
        list = [NSMutableArray array];
        [files setObject:list forKey:file];
      }
      [list addObject:bp];
    }
  }
  for (NSString *file in [[files allKeys] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
  {
    NSImage *fileIcon = [[NSWorkspace sharedWorkspace] iconForFile:file];
    PCNavigatorItem *group = [PCNavigatorItem itemWithTitle:[file lastPathComponent] icon:fileIcon
                                                       info:[NSDictionary dictionaryWithObject:file forKey:@"File"]];
    NSArray *lines = [[files objectForKey:file] sortedArrayUsingComparator:^(id a, id b) {
      return [[a objectForKey:@"Line"] compare:[b objectForKey:@"Line"]];
    }];

    group->toolTip = [file copy];
    for (NSDictionary *bp in lines)
    {
      NSUInteger line = [[bp objectForKey:@"Line"] unsignedIntegerValue];
      NSString *text = SourceLine(file, line);
      NSString *title = [text length]
      ? [NSString stringWithFormat:@"Line %lu  %@", (unsigned long)line, text]
      : [NSString stringWithFormat:@"Line %lu", (unsigned long)line];
      PCNavigatorItem *item = [PCNavigatorItem itemWithTitle:title icon:marker
                                                        info:[NSDictionary dictionaryWithObjectsAndKeys:file, @"File",
                                                              [bp objectForKey:@"Line"], @"Line", nil]];
      [group->children addObject:item];
    }
    [roots addObject:group];
  }
  [self _reloadOutlineExpandingAll];
  [removeButton setEnabled:NO];
}

- (void)selectionDidChange:(PCNavigatorItem *)item
{
  NSString *file = [[item info] objectForKey:@"File"];
  NSNumber *line = [[item info] objectForKey:@"Line"];

  [removeButton setEnabled:(line != nil || [[item info] objectForKey:@"Symbol"] != nil)];
  if (file && line)
  {
    id<CodeEditor> editor = [[project projectEditor] openEditorForFilePath:file windowed:NO];
    [editor scrollToLineNumber:[line unsignedIntegerValue]];
  }
}

- (void)addExceptionBreakpoint:(id)sender
{
  [project setSymbolicBreakpoint:@"objc_exception_throw"
                            kind:PCBreakpointKindException enabled:YES];
}

- (void)addSymbolicBreakpointForSymbol:(NSString *)symbol
{
  [project setSymbolicBreakpoint:symbol kind:PCBreakpointKindSymbol enabled:YES];
}

- (void)addSymbolicBreakpoint:(id)sender
{
  NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 380, 120)
                                              styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(16, 80, 348, 20)] autorelease];
  NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(16, 50, 348, 24)] autorelease];
  NSButton *ok = [[[NSButton alloc] initWithFrame:NSMakeRect(274, 12, 90, 28)] autorelease];
  NSButton *cancel = [[[NSButton alloc] initWithFrame:NSMakeRect(178, 12, 90, 28)] autorelease];

  [panel setTitle:@"Symbolic Breakpoint"];
  [label setStringValue:@"Symbol, e.g. -[NSView setFrame:] or NSLog:"];
  [label setEditable:NO]; [label setSelectable:NO];
  [label setBezeled:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
  [ok setTitle:@"Add"]; [ok setKeyEquivalent:@"\r"];
  [ok setTarget:NSApp]; [ok setAction:@selector(stopModal)];
  [cancel setTitle:@"Cancel"]; [cancel setKeyEquivalent:@"\e"];
  [cancel setTarget:NSApp]; [cancel setAction:@selector(abortModal)];
  [[panel contentView] addSubview:label];
  [[panel contentView] addSubview:field];
  [[panel contentView] addSubview:ok];
  [[panel contentView] addSubview:cancel];
  [panel setInitialFirstResponder:field];
  [panel center];
  if ([NSApp runModalForWindow:panel] == NSModalResponseStop)
  {
    [self addSymbolicBreakpointForSymbol:[field stringValue]];
  }
  [panel orderOut:nil];
  [panel release];
}

- (void)removeSelectedBreakpoint:(id)sender
{
  NSInteger row = [outline selectedRow];
  PCNavigatorItem *item = row >= 0 ? [outline itemAtRow:row] : nil;
  NSDictionary *bp = item ? item->info : nil;

  if ([bp objectForKey:@"Symbol"])
  {
    [project setSymbolicBreakpoint:[bp objectForKey:@"Symbol"]
                              kind:[bp objectForKey:@"Kind"] enabled:NO];
  }
  else if ([bp objectForKey:@"Line"])
  {
    NSString *file = [bp objectForKey:@"File"];
    NSNumber *line = [bp objectForKey:@"Line"];

    [project setBreakpointForFile:file line:[line unsignedIntegerValue] enabled:NO];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:PCProjectBreakpointNotification
     object:[NSDictionary dictionaryWithObjectsAndKeys:
             file, @"File", line, @"Line",
             [NSNumber numberWithBool:NO], @"Enabled", nil]];
  }
}

@end

// ============================================================================
// ==== Debug (call stack)
// ============================================================================

@implementation PCDebugNavigator

- (id)initWithProject:(PCProject *)aProject
{
  if ((self = [super initWithProject:aProject]))
  {
    state = [PCDebuggerStateExited copy];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(debuggerStateDidChange:)
                                                 name:PCDebuggerStateDidChangeNotification object:nil];
    [self reloadItems];
  }
  return self;
}

- (void)dealloc
{
  [frames release];
  [reason release];
  [state release];
  [super dealloc];
}

- (NSArray *)frames { return frames; }

- (NSInteger)selectedFrameIndex
{
  NSInteger row = [outline selectedRow];
  PCNavigatorItem *item = row >= 0 ? [outline itemAtRow:row] : nil;
  NSNumber *index = [[item info] objectForKey:@"Index"];
  return index ? [index integerValue] : -1;
}

- (void)debuggerStateDidChange:(NSNotification *)notification
{
  NSDictionary *info = [notification userInfo];

  /* Only this project's session. */
  if ([notification object] != [[project projectLauncher] debugger])
  {
    return;
  }
  debugger = [notification object];
  ASSIGN(state, [info objectForKey:@"State"]);
  ASSIGN(frames, [info objectForKey:@"Frames"]);
  ASSIGN(reason, [info objectForKey:@"Reason"]);
  [self reloadItems];
  if ([state isEqual:PCDebuggerStateStopped])
  {
    NSUInteger selected = [[info objectForKey:@"SelectedFrame"] unsignedIntegerValue];
    PCNavigatorItem *thread = [roots count] ? [roots objectAtIndex:0] : nil;

    if (thread && selected < [thread->children count])
    {
      NSInteger row = [outline rowForItem:[thread->children objectAtIndex:selected]];
      updatingSelection = YES;
      [outline selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
      [outline scrollRowToVisible:row];
      updatingSelection = NO;
    }
  }
}

- (void)reloadItems
{
  NSImage *threadIcon = SmallIcon(@"GSNavigatorDebugTemplate");

  [roots removeAllObjects];
  if ([state isEqual:PCDebuggerStateStopped])
  {
    PCNavigatorItem *thread = [PCNavigatorItem itemWithTitle:
                               [NSString stringWithFormat:@"Thread 1 — %@", reason ? reason : @"Paused"]
                                                        icon:threadIcon info:nil];
    NSUInteger index = 0;

    for (NSDictionary *frame in frames)
    {
      NSString *file = [frame objectForKey:@"File"];
      NSImage *icon = file ? [[NSWorkspace sharedWorkspace] iconForFile:file]
      : [NSImage imageNamed:@"common_Unknown"];
      PCNavigatorItem *item = [PCNavigatorItem itemWithTitle:
                               [NSString stringWithFormat:@"%@ %@", [frame objectForKey:@"Level"],
                                [frame objectForKey:@"Function"]]
                                                        icon:icon info:[NSDictionary dictionaryWithObject:
                                                                        [NSNumber numberWithUnsignedInteger:index++] forKey:@"Index"]];
      if (file)
      {
        item->toolTip = [[NSString alloc] initWithFormat:@"%@:%@",
                         file, [frame objectForKey:@"Line"]];
      }
      [thread->children addObject:item];
    }
    [roots addObject:thread];
  }
  else
  {
    [roots addObject:[PCNavigatorItem itemWithTitle:
                      ([state isEqual:PCDebuggerStateRunning] ? @"Running" : @"No debug session")
                                               icon:threadIcon info:nil]];
  }
  [self _reloadOutlineExpandingAll];
}

- (void)selectionDidChange:(PCNavigatorItem *)item
{
  NSNumber *index = [[item info] objectForKey:@"Index"];

  if (index && debugger)
  {
    [debugger selectFrameAtIndex:[index unsignedIntegerValue]];
  }
}

@end

// ============================================================================
// ==== Issues
// ============================================================================

/* An issue's message takes up to this many lines; its row grows to fit. */
#define IssueMaxLines 3

static NSFont *IssueFont(void)
{
  return [NSFont systemFontOfSize:12];
}

static BOOL IsIssue(PCNavigatorItem *item)
{
  return [[item info] objectForKey:@"Message"] != nil;
}

/* An issue's cell tells the navigator its width, which the heights of
 * the issue rows depend on. */
@interface PCIssueCellView : NSTableCellView
{
  @public
  PCIssueNavigator *navigator;  // not retained
}
@end

@interface PCIssueNavigator (IssueRows)
- (void)_issueCellWidthChanged:(CGFloat)width;
@end

@implementation PCIssueCellView
- (void)setFrameSize:(NSSize)size
{
  [super setFrameSize:size];
  [navigator _issueCellWidthChanged:size.width];
}
@end

/* Like NavigatorCell, but the label wraps, and the icon stays beside its
 * first line. */
static PCIssueCellView *IssueCell(PCIssueNavigator *navigator)
{
  PCIssueCellView *cell = [[[PCIssueCellView alloc] initWithFrame:NSMakeRect(0,0,230,24)] autorelease];
  NSImageView *image = [[[NSImageView alloc] initWithFrame:NSMakeRect(2,4,16,16)] autorelease];
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSMakeRect(24,4,204,16)] autorelease];
  NSTextFieldCell *labelCell = [label cell];

  cell->navigator = navigator;
  [cell setIdentifier:@"IssueItem"];
  [label setEditable:NO]; [label setSelectable:NO];
  [label setBezeled:NO]; [label setBordered:NO]; [label setDrawsBackground:NO];
  [label setFont:IssueFont()];
  [labelCell setUsesSingleLineMode:NO];
  [labelCell setWraps:YES];
  [labelCell setLineBreakMode:NSLineBreakByWordWrapping];
#ifndef GNUSTEP
  [labelCell setTruncatesLastVisibleLine:YES];
  [label setMaximumNumberOfLines:IssueMaxLines];
#endif
  [cell addSubview:image]; [cell addSubview:label];
  [cell setImageView:image]; [cell setTextField:label];

  /* The row's height decides the label's. */
  [image setTranslatesAutoresizingMaskIntoConstraints:NO];
  [label setTranslatesAutoresizingMaskIntoConstraints:NO];
  [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                  forOrientation:NSLayoutConstraintOrientationVertical];
  [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                  forOrientation:NSLayoutConstraintOrientationHorizontal];
  [label setContentHuggingPriority:NSLayoutPriorityDefaultLow
                    forOrientation:NSLayoutConstraintOrientationVertical];
  [cell addConstraints:@[
    [[image leadingAnchor] constraintEqualToAnchor:[cell leadingAnchor] constant:2],
    [[image topAnchor] constraintEqualToAnchor:[cell topAnchor] constant:4],
    [[image widthAnchor] constraintEqualToConstant:16],
    [[image heightAnchor] constraintEqualToConstant:16],
    [[label leadingAnchor] constraintEqualToAnchor:[image trailingAnchor] constant:6],
    [[label trailingAnchor] constraintEqualToAnchor:[cell trailingAnchor] constant:-2],
    [[label topAnchor] constraintEqualToAnchor:[cell topAnchor] constant:4],
    [[label bottomAnchor] constraintEqualToAnchor:[cell bottomAnchor] constant:-4]
  ]];
  [label bind:NSValueBinding toObject:cell withKeyPath:@"objectValue.title" options:nil];
  [image bind:NSValueBinding toObject:cell withKeyPath:@"objectValue.icon" options:nil];
  return cell;
}

// ============================================================================
// ==== Issue filter
// ============================================================================

/* A filter token: {Kind, Value, Exclude}. Kind is a category (as Xcode's
 * DEPRECATION token), a warning flag or a text; Exclude, ≠, hides the
 * issues that match instead of showing only them. */
static NSString *const PCIssueTokenKind = @"Kind";
static NSString *const PCIssueTokenValue = @"Value";
static NSString *const PCIssueTokenExclude = @"Exclude";
static NSString *const PCIssueTokenCategory = @"Category";
static NSString *const PCIssueTokenFlag = @"Flag";
static NSString *const PCIssueTokenText = @"Text";

static NSDictionary *IssueToken(NSString *kind, NSString *value, BOOL exclude)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:kind, PCIssueTokenKind, value, PCIssueTokenValue,
          [NSNumber numberWithBool:exclude], PCIssueTokenExclude, nil];
}

/* The categories of the filter menu. */
static NSArray *IssueCategories(void)
{
  return [NSArray arrayWithObjects:@"Deprecation", @"Unused", @"Umbrella Header", @"Nullability",
          @"Implicit Conversion", @"Concurrency", nil];
}

/* The warning flag clang writes at the end of a message, as in
 * "[-Wdeprecated-declarations]"; nil without one. */
static NSString *IssueFlag(NSDictionary *issue)
{
  NSString *message = [issue objectForKey:@"Message"];
  NSRange  start = [message rangeOfString:@"[-W" options:NSBackwardsSearch];
  NSRange  end;

  if (start.location == NSNotFound)
  {
    return nil;
  }
  end = [message rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@",]"]
                                 options:0
                                   range:NSMakeRange(start.location, [message length] - start.location)];
  if (end.location == NSNotFound)
  {
    return nil;
  }
  return [message substringWithRange:NSMakeRange(start.location + 1, end.location - start.location - 1)];
}

static BOOL Contains(NSString *text, NSString *part)
{
  return text != nil && [text rangeOfString:part options:NSCaseInsensitiveSearch].location != NSNotFound;
}

/* Whether an issue is in a category, by clang's warning flag or, for
 * Swift and the errors that have none, by its message. */
static BOOL IssueInCategory(NSDictionary *issue, NSString *category)
{
  NSString *message = [issue objectForKey:@"Message"];
  NSString *flag = IssueFlag(issue);

  if ([category isEqualToString:@"Deprecation"])
  {
    return Contains(flag, @"deprecat") || Contains(message, @"deprecated");
  }
  if ([category isEqualToString:@"Unused"])
  {
    return [flag hasPrefix:@"-Wunused"] || [message hasPrefix:@"unused "]
      || Contains(message, @"never used") || Contains(message, @"was never mutated");
  }
  if ([category isEqualToString:@"Umbrella Header"])
  {
    return [flag isEqualToString:@"-Wincomplete-umbrella"] || Contains(message, @"umbrella header");
  }
  if ([category isEqualToString:@"Nullability"])
  {
    return Contains(flag, @"nullab") || Contains(message, @"nullability");
  }
  if ([category isEqualToString:@"Implicit Conversion"])
  {
    return Contains(flag, @"conversion") || [flag isEqualToString:@"-Wshorten-64-to-32"]
      || Contains(message, @"implicit conversion");
  }
  if ([category isEqualToString:@"Concurrency"])
  {
    return Contains(message, @"Sendable") || Contains(message, @"actor-isolated")
      || Contains(message, @"main actor") || Contains(message, @"concurrency")
      || Contains(message, @"data race");
  }
  return NO;
}

static BOOL IssueMatchesToken(NSDictionary *issue, NSDictionary *token)
{
  NSString *kind = [token objectForKey:PCIssueTokenKind];
  NSString *value = [token objectForKey:PCIssueTokenValue];

  if ([kind isEqualToString:PCIssueTokenCategory])
  {
    return IssueInCategory(issue, value);
  }
  if ([kind isEqualToString:PCIssueTokenFlag])
  {
    return [IssueFlag(issue) isEqualToString:value];
  }
  return Contains([issue objectForKey:@"Message"], value)
    || Contains([[issue objectForKey:@"File"] lastPathComponent], value);
}

/* As the token shows it: a category in capitals, as in Xcode, after ≠
 * when it hides what matches. */
static NSString *IssueTokenTitle(NSDictionary *token)
{
  NSString *value = [token objectForKey:PCIssueTokenValue];

  if ([[token objectForKey:PCIssueTokenKind] isEqualToString:PCIssueTokenCategory])
  {
    value = [value uppercaseString];
  }
  return [[token objectForKey:PCIssueTokenExclude] boolValue]
    ? [NSString stringWithFormat:@"≠ %@", value] : value;
}

/* Icons drawn in the current appearance's colours, so they suit both
 * builds and light and dark. */
static NSImage *DrawnIcon(NSSize size, void (^draw)(NSRect bounds))
{
  return [NSImage imageWithSize:size
                        flipped:NO
                 drawingHandler:^BOOL(NSRect bounds)
  {
    draw(bounds);
    return YES;
  }];
}

/* The filter menu's: lines getting shorter in a circle, filled with the
 * accent colour while a filter is on, as in Xcode. Square, as the bar's
 * other icons, so that themes that fit a button's image into a square of
 * their own don't shrink it. */
static NSImage *FilterMenuIcon(BOOL filtering)
{
  return DrawnIcon(NSMakeSize(16, 16), ^(NSRect bounds)
  {
    NSBezierPath *path = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(1.5, 1.5, 13, 13)];
    int          i;

    if (filtering)
    {
      [[NSColor controlAccentColor] setFill];
      [path fill];
      [[NSColor whiteColor] setStroke];
    }
    else
    {
      [[NSColor secondaryLabelColor] setStroke];
      [path setLineWidth:1.2];
      [path stroke];
    }
    for (i = 0; i < 3; i++)
    {
      NSBezierPath *line = [NSBezierPath bezierPath];
      CGFloat      inset = 4 + 1.5 * i;

      [line setLineWidth:1.3];
      [line setLineCapStyle:NSLineCapStyleRound];
      [line moveToPoint:NSMakePoint(1.5 + inset, 11 - 3 * i)];
      [line lineToPoint:NSMakePoint(14.5 - inset, 11 - 3 * i)];
      [line stroke];
    }
  });
}

/* "Show only errors": an exclamation mark in an octagon, filled with the
 * accent colour while on. */
static NSImage *ErrorsOnlyIcon(BOOL on)
{
  return DrawnIcon(NSMakeSize(16, 16), ^(NSRect bounds)
  {
    NSBezierPath *octagon = [NSBezierPath bezierPath];
    NSBezierPath *mark = [NSBezierPath bezierPath];
    NSColor      *color = on ? [NSColor controlAccentColor] : [NSColor secondaryLabelColor];
    int          i;

    for (i = 0; i < 8; i++)
    {
      CGFloat angle = M_PI / 8 + i * M_PI / 4;
      NSPoint point = NSMakePoint(8 + 6.8 * cos(angle), 8 + 6.8 * sin(angle));

      if (i == 0) [octagon moveToPoint:point]; else [octagon lineToPoint:point];
    }
    [octagon closePath];
    [octagon setLineWidth:1.2];
    [octagon setLineJoinStyle:NSLineJoinStyleRound];
    if (on)
    {
      [color setFill];
      [octagon fill];
      color = [NSColor whiteColor];
    }
    else
    {
      [color setStroke];
      [octagon stroke];
    }
    [mark setLineWidth:1.6];
    [mark setLineCapStyle:NSLineCapStyleRound];
    [mark moveToPoint:NSMakePoint(8, 11.2)];
    [mark lineToPoint:NSMakePoint(8, 7.4)];
    [color set];
    [mark stroke];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.1, 3.9, 1.8, 1.8)] fill];
  });
}

/* The build log: a page with lines of text. */
static NSImage *BuildLogIcon(void)
{
  return DrawnIcon(NSMakeSize(16, 16), ^(NSRect bounds)
  {
    NSBezierPath *page = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(3.5, 1.5, 9, 13)
                                                          xRadius:1.5
                                                          yRadius:1.5];
    int          i;

    [[NSColor secondaryLabelColor] set];
    [page setLineWidth:1.2];
    [page stroke];
    for (i = 0; i < 3; i++)
    {
      NSBezierPath *line = [NSBezierPath bezierPath];

      [line setLineWidth:1.2];
      [line setLineCapStyle:NSLineCapStyleRound];
      [line moveToPoint:NSMakePoint(6, 11 - 3 * i)];
      [line lineToPoint:NSMakePoint(i == 2 ? 8.5 : 10, 11 - 3 * i)];
      [line stroke];
    }
  });
}

/* The bar's images: system symbols, as Xcode's, for which a theme can give
 * its own icons, and the drawn icons where there are no system symbols
 * (GNUstep's own, before they were added). */
static NSImage *SymbolImage(NSString *name, NSString *description, NSImage *fallback)
{
  NSImage *image = nil;

#ifdef GNUSTEP
  SEL     symbol = @selector(imageWithSystemSymbolName:accessibilityDescription:);

  if ([NSImage respondsToSelector:symbol])
  {
    image = [NSImage performSelector:symbol withObject:name withObject:description];
    /* The size of the drawn icons. */
    [image setSize:NSMakeSize(16, 16)];
  }
#else
  image = [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
  image = [image imageWithSymbolConfiguration:
           [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular]];
#endif
  return image ?: fallback;
}

/* The filter menu's: filled while a filter is on. */
static NSImage *FilterMenuImage(BOOL filtering)
{
  return SymbolImage(filtering ? @"line.3.horizontal.decrease.circle.fill"
                               : @"line.3.horizontal.decrease.circle",
                     @"Filter", FilterMenuIcon(filtering));
}

/* "Show only errors": filled while on. */
static NSImage *ErrorsOnlyImage(BOOL on)
{
  return SymbolImage(on ? @"exclamationmark.octagon.fill" : @"exclamationmark.octagon",
                     @"Show only errors", ErrorsOnlyIcon(on));
}

/* The build log. */
static NSImage *BuildLogImage(void)
{
  return SymbolImage(@"doc.text", @"Build log", BuildLogIcon());
}

/* A bar button as high as the bar and with room around its image, so a
 * theme that puts a native button in its place (GTK4: 28 points high, its
 * image fitted into a 20 point square, 8 points of padding at either side)
 * still has the image centred on the bar. The images are square, so such a
 * theme scales them evenly. */
static NSButton *IconButton(CGFloat x, CGFloat barHeight, NSImage *image, NSString *toolTip,
                            id target, SEL action)
{
  NSRect   frame = NSMakeRect(x, 0, MAX([image size].width, 20) + 16, barHeight);
  NSButton *button = [[[NSButton alloc] initWithFrame:frame] autorelease];

  [button setBordered:NO];
  [button setImage:image];
  [button setImagePosition:NSImageOnly];
  [button setToolTip:toolTip];
  [button setTarget:target];
  [button setAction:action];
  return button;
}

@implementation PCIssueNavigator

- (id)initWithProject:(PCProject *)aProject
{
  if ((self = [super initWithProject:aProject]))
  {
    NSView  *bar = PCAddNavigatorFilterBar(view, scrollView);
    NSRect  bounds = [bar bounds];
    CGFloat barHeight = NSHeight(bounds);
    CGFloat fieldHeight = 22;
    CGFloat right;

    /* As Xcode's: the filter menu, the filter field, "Show only errors"
     * and, here, the build log, all centred on the bar. */
    filterButton = IconButton(6, barHeight, FilterMenuImage(NO), @"Hide a kind of issue",
                              self, @selector(showFilterMenu:));
    [filterButton setAutoresizingMask:NSViewMaxXMargin | NSViewMaxYMargin];
    [bar addSubview:filterButton];
    /* The full build output, in the bottom area, at the right edge, and
     * "Show only errors" before it. */
    logButton = IconButton(0, barHeight, BuildLogImage(), @"Show the output of the last build",
                           self, @selector(showBuildLog:));
    right = NSWidth(bounds) - 6 - NSWidth([logButton frame]);
    [logButton setFrameOrigin:NSMakePoint(right, 0)];
    errorsOnlyButton = IconButton(0, barHeight, ErrorsOnlyImage(NO), @"Show only errors",
                                  self, @selector(filterChanged:));
    right -= NSWidth([errorsOnlyButton frame]);
    [errorsOnlyButton setFrameOrigin:NSMakePoint(right, 0)];
    /* Typed text filters as it is typed; Return makes it a token, whose
     * menu (the delegate's) chooses whether it shows or hides what
     * matches. */
    filterField = [[[NSTokenField alloc] initWithFrame:
                    NSMakeRect(NSMaxX([filterButton frame]) + 2, floor((barHeight - fieldHeight) / 2),
                               right - 4 - NSMaxX([filterButton frame]) - 2, fieldHeight)] autorelease];
    PCConfigureNavigatorFilterField(filterField);
    [filterField setTokenStyle:NSTokenStyleSquared];
    [filterField setTokenizingCharacterSet:[NSCharacterSet characterSetWithCharactersInString:@""]];
    [filterField setDelegate:(id)self];
#ifndef GNUSTEP
    /* Cocoa draws the tokens of a hovered field as if they all fitted, and
     * since macOS 14 views draw outside their bounds, so those that don't
     * fit would cover the buttons. A view a little larger than the field,
     * so its border stays whole, clips them. */
    if (@available(macOS 14.0, *))
    {
      NSView *clip = [[[NSView alloc] initWithFrame:NSInsetRect([filterField frame], -2, -2)] autorelease];

      [clip setClipsToBounds:YES];
      [clip setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
      [filterField setFrame:NSOffsetRect([filterField bounds], 2, 2)];
      [clip addSubview:filterField];
      [bar addSubview:clip];
    }
    else
#endif
    {
      [bar addSubview:filterField];
    }
    [errorsOnlyButton setButtonType:NSButtonTypeToggle];
    [errorsOnlyButton setAlternateImage:ErrorsOnlyImage(YES)];
    [errorsOnlyButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [bar addSubview:errorsOnlyButton];
    [logButton setAutoresizingMask:NSViewMinXMargin | NSViewMaxYMargin];
    [bar addSubview:logButton];
    [self _loadFilter];
    [outline setAllowsMultipleSelection:YES];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(builderDidChange:)
                                                 name:PCProjectBuilderDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(builderDidChange:)
                                                 name:PCProjectBuilderIssuesDidChangeNotification
                                               object:nil];
    [self reloadItems];
  }
  return self;
}

/* The filter of each project, kept in the user defaults by the project's
 * folder: {ErrorsOnly, Tokens}. */
static NSString *const PCIssueFiltersKey = @"PCIssueFilters";

- (void)_loadFilter
{
  NSDictionary   *filter = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:PCIssueFiltersKey]
                            objectForKey:[project projectPath]];
  NSMutableArray *tokens = [NSMutableArray array];

  for (NSDictionary *token in [filter objectForKey:@"Tokens"])
  {
    if ([token isKindOfClass:[NSDictionary class]] && [[token objectForKey:PCIssueTokenValue] length])
    {
      [tokens addObject:token];
    }
  }
  [filterField setObjectValue:tokens];
  [errorsOnlyButton setState:[[filter objectForKey:@"ErrorsOnly"] boolValue]
                             ? NSControlStateValueOn : NSControlStateValueOff];
}

- (void)filterChanged:(id)sender
{
  NSUserDefaults      *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *filters = [NSMutableDictionary dictionaryWithDictionary:
                                  [defaults dictionaryForKey:PCIssueFiltersKey] ?: @{}];
  BOOL                errorsOnly = [errorsOnlyButton state] == NSControlStateValueOn;
  NSArray             *tokens = [self _filterTokens];

  if ([project projectPath] != nil)
  {
    if (!errorsOnly && [tokens count] == 0)
    {
      [filters removeObjectForKey:[project projectPath]];
    }
    else
    {
      [filters setObject:@{@"ErrorsOnly": @(errorsOnly), @"Tokens": tokens}
                  forKey:[project projectPath]];
    }
    [defaults setObject:filters forKey:PCIssueFiltersKey];
  }
  [self reloadItems];
}

- (BOOL)_isFiltering
{
  return [[self _filterTokens] count] > 0 || [[self _filterText] length] > 0
    || [errorsOnlyButton state] == NSControlStateValueOn;
}

/* Whether the filter shows an issue: an error, if only errors are shown;
 * one that matches every token and the text being typed, and none of the
 * ≠ tokens. */
- (BOOL)_showsIssue:(NSDictionary *)issue
{
  NSString *text = [self _filterText];

  if ([errorsOnlyButton state] == NSControlStateValueOn
      && ![[issue objectForKey:@"Type"] isEqualToString:@"error"])
  {
    return NO;
  }
  if ([text length] && !IssueMatchesToken(issue, IssueToken(PCIssueTokenText, text, NO)))
  {
    return NO;
  }
  for (NSDictionary *token in [self _filterTokens])
  {
    if (IssueMatchesToken(issue, token) == [[token objectForKey:PCIssueTokenExclude] boolValue])
    {
      return NO;
    }
  }
  return YES;
}

/* The categories, and the warning flags of the last build's issues; each
 * adds a ≠ token, or removes the one it added. */
- (void)showFilterMenu:(id)sender
{
  NSMenu       *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  NSMenu       *flagsMenu = [[[NSMenu alloc] initWithTitle:@"Warning Flags"] autorelease];
  NSCountedSet *flags = [[[NSCountedSet alloc] init] autorelease];
  NSMenuItem   *item;

  item = [menu addItemWithTitle:@"Hide" action:NULL keyEquivalent:@""];
  [item setEnabled:NO];
  for (NSString *category in IssueCategories())
  {
    item = [menu addItemWithTitle:category action:@selector(_toggleFilterToken:) keyEquivalent:@""];
    [item setTarget:self];
    [item setRepresentedObject:IssueToken(PCIssueTokenCategory, category, YES)];
  }
  for (NSDictionary *issue in [builder issues])
  {
    if (IssueFlag(issue) != nil)
    {
      [flags addObject:IssueFlag(issue)];
    }
  }
  for (NSString *flag in [[flags allObjects] sortedArrayUsingSelector:@selector(compare:)])
  {
    item = [flagsMenu addItemWithTitle:[NSString stringWithFormat:@"%@ (%lu)", flag,
                                        (unsigned long)[flags countForObject:flag]]
                                action:@selector(_toggleFilterToken:)
                         keyEquivalent:@""];
    [item setTarget:self];
    [item setRepresentedObject:IssueToken(PCIssueTokenFlag, flag, YES)];
  }
  item = [menu addItemWithTitle:@"Warning Flags" action:NULL keyEquivalent:@""];
  [item setSubmenu:flagsMenu];
  [item setEnabled:[flags count] > 0];
  [menu addItem:[NSMenuItem separatorItem]];
  item = [menu addItemWithTitle:@"Clear Filter" action:@selector(_clearFilter:) keyEquivalent:@""];
  [item setTarget:self];
  [item setEnabled:[self _isFiltering]];
  /* A filter that is in use has its check mark. */
  for (NSMenuItem *each in [[menu itemArray] arrayByAddingObjectsFromArray:[flagsMenu itemArray]])
  {
    NSDictionary *token = [each representedObject];

    for (NSDictionary *used in [self _filterTokens])
    {
      if (token && [[used objectForKey:PCIssueTokenKind] isEqual:[token objectForKey:PCIssueTokenKind]]
          && [[used objectForKey:PCIssueTokenValue] isEqual:[token objectForKey:PCIssueTokenValue]])
      {
        [each setState:NSControlStateValueOn];
      }
    }
  }
  /* Below the icon, which is centred in the button. */
  [menu popUpMenuPositioningItem:nil
                      atLocation:NSMakePoint(floor(NSMidX([sender bounds]) - [[sender image] size].width / 2),
                                             NSMidY([sender bounds])
                                             - ([sender isFlipped] ? -1 : 1)
                                             * ([[sender image] size].height / 2 + 2))
                          inView:sender];
}

- (void)_toggleFilterToken:(NSMenuItem *)sender
{
  NSDictionary   *token = [sender representedObject];
  NSMutableArray *tokens = [[[self _filterTokens] mutableCopy] autorelease];
  NSUInteger     i;

  for (i = 0; i < [tokens count]; i++)
  {
    NSDictionary *used = [tokens objectAtIndex:i];

    if ([[used objectForKey:PCIssueTokenKind] isEqual:[token objectForKey:PCIssueTokenKind]]
        && [[used objectForKey:PCIssueTokenValue] isEqual:[token objectForKey:PCIssueTokenValue]])
    {
      [tokens removeObjectAtIndex:i];
      [self _setFilterTokens:tokens];
      return;
    }
  }
  [tokens addObject:token];
  [self _setFilterTokens:tokens];
}

- (void)_clearFilter:(id)sender
{
  [errorsOnlyButton setState:NSControlStateValueOff];
  [self _setFilterTokens:[NSArray array]];
}

/* The tokens of the filter field, and the text typed after them. While
 * the field is edited, both come from the field editor, whose tokens are
 * attachments: the field's value would make the text a token. */
- (void)_readFilterTokens:(NSArray **)tokens text:(NSString **)text
{
  NSText         *editor = [filterField currentEditor];
  NSMutableArray *found = [NSMutableArray array];
  NSMutableString *typed = [NSMutableString string];

  if ([editor isKindOfClass:[NSTextView class]])
  {
    NSTextStorage *storage = [(NSTextView *)editor textStorage];
    NSString      *string = [storage string];
    NSUInteger    i;

    for (i = 0; i < [string length]; i++)
    {
      unichar c = [string characterAtIndex:i];

      if (c == NSAttachmentCharacter)
      {
        NSTextAttachment *attachment = [storage attribute:NSAttachmentAttributeName
                                                  atIndex:i
                                           effectiveRange:NULL];
        id               cell = [attachment attachmentCell];

        if ([cell isKindOfClass:[NSCell class]]
            && [[cell representedObject] isKindOfClass:[NSDictionary class]])
        {
          [found addObject:[cell representedObject]];
        }
      }
      else
      {
        [typed appendFormat:@"%C", c];
      }
    }
  }
  else
  {
    for (id token in [filterField objectValue])
    {
      if ([token isKindOfClass:[NSDictionary class]])
      {
        [found addObject:token];
      }
    }
  }
  if (tokens)
  {
    *tokens = found;
  }
  if (text)
  {
    *text = [typed stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  }
}

- (NSArray *)_filterTokens
{
  NSArray *tokens;

  [self _readFilterTokens:&tokens text:NULL];
  return tokens;
}

- (NSString *)_filterText
{
  NSString *text;

  [self _readFilterTokens:NULL text:&text];
  return text;
}

- (void)_setFilterTokens:(NSArray *)tokens
{
  [filterField setObjectValue:tokens];
  [self filterChanged:filterField];
}

// NSTokenFieldDelegate: the filter field's tokens are IssueToken
// dictionaries.

- (NSString *)tokenField:(NSTokenField *)tokenField displayStringForRepresentedObject:(id)object
{
  return [object isKindOfClass:[NSDictionary class]] ? IssueTokenTitle(object) : [object description];
}

- (NSString *)tokenField:(NSTokenField *)tokenField editingStringForRepresentedObject:(id)object
{
  return [object isKindOfClass:[NSDictionary class]] ? [object objectForKey:PCIssueTokenValue] : object;
}

- (id)tokenField:(NSTokenField *)tokenField representedObjectForEditingString:(NSString *)string
{
  return IssueToken(PCIssueTokenText, string, NO);
}

- (BOOL)tokenField:(NSTokenField *)tokenField hasMenuForRepresentedObject:(id)object
{
  return [object isKindOfClass:[NSDictionary class]];
}

/* Whether the token shows only what matches, or hides it; and Remove. */
- (NSMenu *)tokenField:(NSTokenField *)tokenField menuForRepresentedObject:(id)object
{
  NSMenu     *menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  BOOL       exclude = [[object objectForKey:PCIssueTokenExclude] boolValue];
  NSMenuItem *item;

  item = [menu addItemWithTitle:@"Matching" action:@selector(_setTokenExclude:) keyEquivalent:@""];
  [item setTarget:self];
  [item setTag:0];
  [item setRepresentedObject:object];
  [item setState:exclude ? NSControlStateValueOff : NSControlStateValueOn];
  item = [menu addItemWithTitle:@"Not Matching" action:@selector(_setTokenExclude:) keyEquivalent:@""];
  [item setTarget:self];
  [item setTag:1];
  [item setRepresentedObject:object];
  [item setState:exclude ? NSControlStateValueOn : NSControlStateValueOff];
  [menu addItem:[NSMenuItem separatorItem]];
  item = [menu addItemWithTitle:@"Remove" action:@selector(_removeToken:) keyEquivalent:@""];
  [item setTarget:self];
  [item setRepresentedObject:object];
  return menu;
}

- (NSUInteger)_indexOfToken:(id)token in:(NSArray *)tokens
{
  NSUInteger index = [tokens indexOfObjectIdenticalTo:token];

  return index != NSNotFound ? index : [tokens indexOfObject:token];
}

- (void)_setTokenExclude:(NSMenuItem *)sender
{
  NSMutableArray      *tokens = [[[self _filterTokens] mutableCopy] autorelease];
  NSUInteger          index = [self _indexOfToken:[sender representedObject] in:tokens];
  NSMutableDictionary *token;

  if (index == NSNotFound)
  {
    return;
  }
  token = [[[tokens objectAtIndex:index] mutableCopy] autorelease];
  [token setObject:[NSNumber numberWithBool:[sender tag] == 1] forKey:PCIssueTokenExclude];
  [tokens replaceObjectAtIndex:index withObject:token];
  [self _setFilterTokens:tokens];
}

- (void)_removeToken:(NSMenuItem *)sender
{
  NSMutableArray *tokens = [[[self _filterTokens] mutableCopy] autorelease];
  NSUInteger     index = [self _indexOfToken:[sender representedObject] in:tokens];

  if (index != NSNotFound)
  {
    [tokens removeObjectAtIndex:index];
    [self _setFilterTokens:tokens];
  }
}

/* The text filters as it is typed, and so do the tokens Return makes of
 * it. */
- (void)controlTextDidChange:(NSNotification *)notification
{
  [self filterChanged:filterField];
}

/* Escape clears the text being typed, and keeps the tokens. */
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command
{
  if (command == @selector(cancelOperation:))
  {
    NSTextStorage *storage = [textView textStorage];
    NSString      *string = [storage string];
    NSUInteger    i = [string length];

    while (i-- > 0)
    {
      if ([string characterAtIndex:i] != NSAttachmentCharacter)
      {
        [storage deleteCharactersInRange:NSMakeRange(i, 1)];
      }
    }
    [textView setSelectedRange:NSMakeRange([storage length], 0)];
    [self filterChanged:filterField];
    return YES;
  }
  return NO;
}

- (void)builderDidChange:(NSNotification *)notification
{
  PCProjectBuilder *sender = [notification object];

  /* Subprojects build with the root project's builder. */
  if ([sender project] != project)
  {
    return;
  }
  builder = sender;
  [self reloadItems];
}

- (NSString *)_summary
{
  NSMutableArray *counts = [NSMutableArray array];
  int errors = [builder errorsCount];
  int warnings = [builder warningsCount];

  if (errors > 0)
  {
    [counts addObject:errors == 1 ? @"1 error"
                                  : [NSString stringWithFormat:@"%d errors", errors]];
  }
  if (warnings > 0)
  {
    [counts addObject:warnings == 1 ? @"1 warning"
                                    : [NSString stringWithFormat:@"%d warnings", warnings]];
  }
  if ([counts count] == 0)
  {
    return [builder buildResult];
  }
  return [NSString stringWithFormat:@"%@ — %@", [builder buildResult],
          [counts componentsJoinedByString:@", "]];
}

- (void)reloadItems
{
  NSMutableDictionary *byFile = [NSMutableDictionary dictionary];
  PCNavigatorItem     *summary;
  NSMutableArray      *shown = [NSMutableArray array];
  NSUInteger          hidden = 0;

  [filterButton setImage:FilterMenuImage([self _isFiltering])];
  for (NSDictionary *issue in [builder issues])
  {
    if ([self _showsIssue:issue])
    {
      [shown addObject:issue];
    }
    else
    {
      hidden++;
    }
  }

  [roots removeAllObjects];
  if (builder != nil && ([builder isBuilding] || [builder isCleaning]))
  {
    summary = [PCNavigatorItem itemWithTitle:[builder isCleaning] ? @"Cleaning…" : @"Building…"
                                        icon:SmallIcon(@"GSNavigatorIssuesTemplate")
                                        info:nil];
  }
  else if ([builder buildResult] != nil)
  {
    summary = [PCNavigatorItem itemWithTitle:hidden == 0 ? [self _summary]
                                             : [NSString stringWithFormat:@"%@ (%lu hidden)", [self _summary],
                                                (unsigned long)hidden]
                                        icon:SmallIcon([builder buildSucceeded]
                                                       ? @"GSIssueSucceeded" : @"GSIssueError")
                                        info:nil];
  }
  else
  {
    summary = [PCNavigatorItem itemWithTitle:@"No build results"
                                        icon:SmallIcon(@"GSNavigatorIssuesTemplate")
                                        info:nil];
  }
  [roots addObject:summary];

  /* One group per file, in the order the compiler reported them. */
  for (NSDictionary *issue in shown)
  {
    NSString        *file = [issue objectForKey:@"File"];
    NSString        *type = [issue objectForKey:@"Type"];
    NSNumber        *line = [issue objectForKey:@"Line"];
    PCNavigatorItem *group = [byFile objectForKey:file];
    PCNavigatorItem *item;
    NSString        *icon = @"GSIssueNote";

    if (group == nil)
    {
      group = [PCNavigatorItem itemWithTitle:[file lastPathComponent]
                                        icon:[[NSWorkspace sharedWorkspace] iconForFile:file]
                                        info:[NSDictionary dictionaryWithObject:file forKey:@"File"]];
      group->toolTip = [file copy];
      [byFile setObject:group forKey:file];
      [roots addObject:group];
    }
    if ([type isEqualToString:@"error"])
    {
      icon = @"GSIssueError";
    }
    else if ([type isEqualToString:@"warning"])
    {
      icon = @"GSIssueWarning";
    }
    item = [PCNavigatorItem itemWithTitle:[issue objectForKey:@"Message"]
                                     icon:SmallIcon(icon)
                                     info:issue];
    item->toolTip = [[NSString alloc] initWithFormat:@"%@:%@: %@: %@",
                     [file lastPathComponent], line, type,
                     [issue objectForKey:@"Message"]];
    /* Its notes, collapsed, as in Xcode. */
    for (NSDictionary *note in [issue objectForKey:@"Notes"])
    {
      PCNavigatorItem *child = [PCNavigatorItem itemWithTitle:[note objectForKey:@"Message"]
                                                         icon:SmallIcon(@"GSIssueNote")
                                                         info:note];

      child->toolTip = [[NSString alloc] initWithFormat:@"%@:%@: note: %@",
                        [[note objectForKey:@"File"] lastPathComponent],
                        [note objectForKey:@"Line"], [note objectForKey:@"Message"]];
      [item->children addObject:child];
    }
    [group->children addObject:item];
  }
  [self _reloadOutlineExpandingAll];
}

- (NSView *)outlineView:(NSOutlineView *)v viewForTableColumn:(NSTableColumn *)column item:(id)item
{
  PCIssueCellView *cell;

  if (!IsIssue(item))
  {
    return [super outlineView:v viewForTableColumn:column item:item];
  }
  cell = IssueCell(self);
  [cell setObjectValue:item];
  [cell setToolTip:((PCNavigatorItem *)item)->toolTip];
  return cell;
}

/* The width of an issue's text, before any issue row has been laid out:
 * the column, less the outline's indentation and the icon. */
- (CGFloat)_estimatedIssueTextWidth
{
  NSTableColumn *column = [outline outlineTableColumn];

  return [column width] - 2 * [outline indentationPerLevel] - 26 - 6;
}

/* The message's height in up to IssueMaxLines lines, with the cell's
 * margins; NSTextField's text has 2 points of padding on each side. */
- (CGFloat)outlineView:(NSOutlineView *)v heightOfRowByItem:(id)item
{
  NSDictionary *attributes;
  CGFloat      width, lineHeight, height;
  NSStringDrawingOptions options = NSStringDrawingUsesLineFragmentOrigin;

  if (!IsIssue(item))
  {
    return [outline rowHeight];
  }
  attributes = [NSDictionary dictionaryWithObject:IssueFont() forKey:NSFontAttributeName];
  width = (issueTextWidth > 0 ? issueTextWidth : [self _estimatedIssueTextWidth]) - 4;
  if (width < 20)
  {
    width = 20;
  }
  lineHeight = [@"Xg" boundingRectWithSize:NSMakeSize(1e6, 1e6)
                                   options:options
                                attributes:attributes].size.height;
  height = [((PCNavigatorItem *)item)->title boundingRectWithSize:NSMakeSize(width, 1e6)
                                                          options:options
                                                       attributes:attributes].size.height;
  height = MIN(ceil(height), ceil(lineHeight * IssueMaxLines));
  return MAX([outline rowHeight], height + 8);
}

- (void)_issueCellWidthChanged:(CGFloat)width
{
  width -= 26;                  // the icon and the margins
  if (width <= 0 || fabs(width - issueTextWidth) < 0.5)
  {
    return;
  }
  issueTextWidth = width;
  /* Not while the outline lays out its rows. */
  if (!heightsNeedUpdate)
  {
    heightsNeedUpdate = YES;
    [self performSelector:@selector(_updateRowHeights) withObject:nil afterDelay:0];
  }
}

- (void)_updateRowHeights
{
  NSInteger rows = [outline numberOfRows];

  heightsNeedUpdate = NO;
  if (rows > 0)
  {
    [outline noteHeightOfRowsWithIndexesChanged:
      [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, rows)]];
  }
}

- (void)selectionDidChange:(PCNavigatorItem *)item
{
  if ([[item info] objectForKey:@"File"] != nil)
  {
    [builder showIssue:[item info]];
  }
}

/* As the compiler writes it: file:line:column: type: message. */
static NSString *IssueLine(NSDictionary *issue)
{
  NSMutableString *line = [NSMutableString stringWithString:[issue objectForKey:@"File"] ?: @""];

  if ([[issue objectForKey:@"Line"] intValue] > 0)
  {
    [line appendFormat:@":%@", [issue objectForKey:@"Line"]];
    if ([[issue objectForKey:@"Column"] intValue] > 0)
    {
      [line appendFormat:@":%@", [issue objectForKey:@"Column"]];
    }
  }
  [line appendFormat:@": %@: %@", [issue objectForKey:@"Type"], [issue objectForKey:@"Message"]];
  return line;
}

/* The selected rows, one line each: the summary's text, an issue as the
 * compiler wrote it, and a file's issues for its file row. An issue
 * selected together with its file is copied once. */
- (NSString *)textForCopyingItems:(NSArray *)items
{
  NSMutableArray *lines = [NSMutableArray array];

  for (PCNavigatorItem *item in items)
  {
    NSArray *issues = item->info == nil ? nil
      : [item->info objectForKey:@"Message"] ? [NSArray arrayWithObject:item]
      : item->children;

    if (issues == nil)
    {
      [lines addObject:item->title];
      continue;
    }
    for (PCNavigatorItem *issue in issues)
    {
      NSString *text = IssueLine(issue->info);

      if (![lines containsObject:text])
      {
        [lines addObject:text];
      }
    }
  }
  return [lines count] ? [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] : nil;
}

- (void)showBuildLog:(id)sender
{
  [[project projectWindow] showProjectBuild:self];
}

@end

