/*
 PCNavigators.h

 Search, breakpoint, debug and issue navigators for the project window's sidebar.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import <AppKit/AppKit.h>
#import <Protocols/CodeDebugger.h>

@class PCProject;

/* Describe the layout of a navigator's icon and label. */
void PCAlignNavigatorCell(NSTableCellView *cell);

/* Make a sidebar table or outline a source list. It says so through the standard
 * AppKit API, selectionHighlightStyle (and on Cocoa the table's style), so
 * that a theme can draw the platform's sidebar (GTK's navigation-sidebar,
 * say); on macOS it is the system's source list, over the sidebar material
 * of the navigator area. */
void PCMakeSourceList(NSTableView *table, NSScrollView *scrollView);

/* The shared footer and filter field of the file and issue navigators. */
NSView *PCAddNavigatorFilterBar(NSView *view, NSScrollView *scrollView);
void PCConfigureNavigatorFilterField(NSTextField *field);

/* One row in a navigator outline. */
@interface PCNavigatorItem : NSObject
{
  @public
  NSString       *title;
  NSImage        *icon;
  NSString       *toolTip;
  NSDictionary   *info;
  NSMutableArray *children;
}
+ (PCNavigatorItem *)itemWithTitle:(NSString *)title icon:(NSImage *)icon info:(NSDictionary *)info;
- (NSString *)title;
- (NSImage *)icon;
- (NSDictionary *)info;
- (NSMutableArray *)children;
@end

/* Base: an outline in a scroll view, with an optional bar below it. */
@interface PCNavigator : NSObject
{
  PCProject     *project;        // not retained
  NSView        *view;
  NSScrollView  *scrollView;
  NSOutlineView *outline;
  NSMutableArray *roots;
  BOOL           updatingSelection;
}
- (id)initWithProject:(PCProject *)aProject;
- (NSView *)view;
- (NSOutlineView *)outlineView;
- (NSArray *)rootItems;
- (void)reloadItems;
- (void)selectionDidChange:(PCNavigatorItem *)item;
/* The text that Copy puts on the pasteboard for the selected rows, or nil
 * (the default) when they can't be copied. */
- (NSString *)textForCopyingItems:(NSArray *)items;
- (void)_reloadOutlineExpandingAll;
@end

/* Search the project's source files and show matching locations by file. */
@interface PCSearchNavigator : PCNavigator
{
  NSView        *searchBar;
  NSPopUpButton *operationMode;
  NSSearchField *searchField;
  NSPopUpButton *searchMode;
  NSButton      *matchCase;
  NSTextField   *replacementField;
  NSButton      *replaceButton;
  NSButton      *replaceAllButton;
  NSTextField   *searchStatus;
  NSThread      *searchThread;
  NSDictionary  *searchParameters;
  NSString      *replacementSummary;
  NSDictionary  *nextMatch;
}
- (void)focusSearchField;
- (void)search:(id)sender;
- (void)cancelSearch;
- (void)replaceSelected:(id)sender;
- (void)replaceAll:(id)sender;
@end

/* Exception, symbolic and file breakpoints. */
@interface PCBreakpointNavigator : PCNavigator
{
  NSPopUpButton *addButton;
  NSButton      *removeButton;
}
- (void)addExceptionBreakpoint:(id)sender;
- (void)addSymbolicBreakpoint:(id)sender;
- (void)addSymbolicBreakpointForSymbol:(NSString *)symbol;
- (void)removeSelectedBreakpoint:(id)sender;
@end

/* The stopped thread's call stack. */
@interface PCDebugNavigator : PCNavigator
{
  id<CodeDebugger> debugger;     // not retained
  NSArray          *frames;
  NSString         *reason;
  NSString         *state;
}
- (NSArray *)frames;
- (NSInteger)selectedFrameIndex;
@end

/* Errors and warnings of the last build, by file, like Xcode's issue
 * navigator. */
@interface PCIssueNavigator : PCNavigator
{
  id                 builder;          // not retained
  NSButton           *logButton;
  NSButton           *filterButton;
  NSButton           *errorsOnlyButton;
  NSTokenField       *filterField;      // tokens, then the text being typed
  CGFloat            issueTextWidth;   // of an issue row's text, as laid out
  BOOL               heightsNeedUpdate;
}
- (void)showBuildLog:(id)sender;
- (void)filterChanged:(id)sender;
@end
