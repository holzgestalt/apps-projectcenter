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

#ifndef _PCProjectBrowser_h_
#define _PCProjectBrowser_h_

#import <AppKit/AppKit.h>

extern NSString *PCBrowserDidSetPathNotification;

@class PCProject;

@interface PCProjectBrowser : NSObject
{
  PCProject *project;
  NSView *sourceView;
  NSOutlineView *outline;
  NSScrollView *sourceScroll;
  NSSearchField *filterField;
  NSMutableArray *sourceRoots;
  NSMutableDictionary *sourceItems;
  NSString *filterText;
  NSDictionary *filteredChildren;
  NSArray *expandedPathsBeforeFiltering;
  NSString *sourcePath;
  BOOL updatingSelection;
}

// ============================================================================
// ==== Intialization & deallocation
// ============================================================================

- (id)initWithProject:(PCProject *)aProject;
- (void)dealloc;

// ============================================================================
// ==== Accessory methods
// ============================================================================
- (NSView *)view;

// Returns nil if multiple files selected
- (NSString *)nameOfSelectedFile;
- (NSString *)projectFileForCategoryPath:(NSString *)categoryPath;
- (NSString *)categoryPathForFilePath:(NSString *)filePath;
/* The navigator rows from the project down to the file, as dictionaries
 * {Title, Path, Icon}; nil when the file is not in the navigator. */
- (NSArray *)navigatorItemsForFilePath:(NSString *)filePath;
/* The rows inside the navigator row at path (the top rows for nil), as
 * dictionaries {Title, Path, Icon, File (absolute, for a file), Group (YES
 * for a row with rows inside)}; nil when there is no row at path. */
- (NSArray *)navigatorChildrenOfPath:(NSString *)path;
/* Absolute paths of the project's files, including its subprojects, in
 * navigator order and independent of the file-name filter. */
- (NSArray *)projectFilePaths;
/* Collect editable file paths along with the same project file list. */
- (NSArray *)projectFilePathsWithEditableFiles:(NSMutableSet *)editableFiles;
/* Whether a file is editable in its own project and category. */
- (BOOL)isEditableFileAtPath:(NSString *)filePath;
- (NSString *)pathToSelectedFile;
- (NSString *)selectedAbsoluteFilePath;
/* Absolute paths of the selected file rows, in navigator order; rows that
 * are not files are left out. */
- (NSArray *)selectedAbsoluteFilePaths;
- (NSString *)xcodeProjectPathForFilePath:(NSString *)filePath;
- (NSString *)categoryPathForXcodeProjectAtPath:(NSString *)path;
- (void)selectXcodeProjectAtPath:(NSString *)path;

// Returns nil if multiple categories selected
- (NSString *)nameOfSelectedCategory;
- (NSString *)pathToSelectedCategory;
- (NSString *)pathFromSelectedCategory;

- (NSString *)nameOfSelectedRootCategory;

// Returns nil if multiple category selected
- (NSArray *)selectedFiles;

- (NSString *)path;
- (BOOL)setPath:(NSString *)path;
/* Explicitly reveal and focus a row, clearing a filename filter if needed. */
- (BOOL)revealPath:(NSString *)path;
- (void)reloadLastColumnAndNotify:(BOOL)yn;
- (void)reloadLastColumnAndSelectFile:(NSString *)file;

// ============================================================================
// ==== Actions
// ============================================================================
- (void)click:(id)sender;
- (void)doubleClick:(id)sender;

// ============================================================================
// ==== Notifications
// ============================================================================
- (void)projectDictDidChange:(NSNotification *)aNotif;

@end

#endif
