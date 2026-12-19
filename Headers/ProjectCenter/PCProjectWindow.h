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

#ifndef _PCProjectWindow_h_
#define _PCProjectWindow_h_

#import <AppKit/AppKit.h>
#import <ProjectCenter/PCFileNameField.h>
#import <ProjectCenter/PCFileNameIcon.h>

@class PCProject;
@class PCProjectBrowser;
@class PCProjectLoadedFiles;
@class PCButton;
@class PCFileInspector;
@class PCContainerView;

@interface PCProjectWindow : NSObject <NSSplitViewDelegate>
{
  PCProject   *project;

  NSWindow    *projectWindow;
  NSBox       *toolbarView;
  PCButton    *buildButton;
  PCButton    *launchButton;
  PCButton    *loadedFilesButton;
  PCButton    *findButton;
  PCButton    *inspectorButton;

  NSTextField *statusLine;

  PCFileNameIcon  *fileIcon;
  PCFileNameField *fileIconTitle;

  NSView      *browserView;

  NSSplitView *h_split;
  NSSplitView *v_split;

  PCContainerView *customView;
  NSView      *editorArea;       // the editor tabs above customView
  NSVisualEffectView *navigatorArea; // sidebar: tab selector above the navigators
  NSSegmentedControl *navigatorSelector;
  NSTabView   *navigatorTabs;
  id          searchNavigator;
  id          breakpointNavigator;
  id          debugNavigator;
  id          issueNavigator;
  NSWindowController *schemeEditor;
  PCFileInspector *fileInspector;
  NSView      *fileInspectorArea;
  BOOL         showsFileInspector;
  NSSplitView *contentSplit;   // editor above the collapsible bottom area
  PCContainerView *bottomView; // build or run output
  CGFloat     bottomHeight;
  NSResponder *firstResponder;

  BOOL        _isToolbarVisible;
  BOOL        _hasCustomView;
  BOOL        _hasLoadedFilesView;
  BOOL        _splitViewsRestored;
}

// ============================================================================
// ==== Intialization & deallocation
// ============================================================================

- (id)initWithProject:(PCProject *)owner;
- (void)setTitle;

// ============================================================================
// ==== Accessory methods
// ============================================================================
- (NSView *)customContentView;
- (void)setCustomContentView:(NSView *)subview;
- (void)updateStatusLineWithText:(NSString *)text;

// ============================================================================
// ==== Actions
// ============================================================================
- (void)showProjectLoadedFiles:(id)sender;
- (void)showProjectBuild:(id)sender;
- (void)showProjectLaunch:(id)sender;
- (void)showProjectEditor:(id)sender;
- (void)updateBuildSelection;
- (void)toggleNavigator:(id)sender;
- (void)toggleFileInspector:(id)sender;
- (void)showDebugArea:(NSView *)view;
/* Xcode projects: targets, build settings and phases in the editor area. */
- (void)showProjectOverview;
/* The project editor for a project inside the Xcode project (a framework's
 * or a plug-in's .xcodeproj), or for the project itself (nil). */
- (void)showProjectOverviewOfProjectAtPath:(NSString *)path;
- (id)xcodeProjectEditor;
/* Sidebar tabs: project, search, breakpoints, debug (call stack), issues. */
- (void)selectNavigatorAtIndex:(NSInteger)index;
- (NSInteger)selectedNavigatorIndex;
- (id)searchNavigator;
- (id)breakpointNavigator;
- (id)debugNavigator;
- (id)issueNavigator;
- (void)showSearchNavigator;
- (BOOL)canRevealInProjectNavigator;
- (void)revealInProjectNavigator;
/* Show the navigator with the issue tab, as Xcode does for a build. */
- (void)showIssueNavigator;
- (void)toggleBottomArea:(id)sender;
- (BOOL)isNavigatorVisible;
- (BOOL)isBottomAreaVisible;
- (BOOL)isToolbarVisible;
- (void)toggleToolbar;

// ============================================================================
// ==== Notifications
// ============================================================================
- (void)projectDictDidChange:(NSNotification *)aNotif;
- (void)projectDictDidSave:(NSNotification *)aNotif;

// ============================================================================
// ==== Window delegate
// ============================================================================
- (NSString *)stringWithSavedFrame;
- (NSWindow *)window;
- (void)makeKeyAndOrderFront:(id)sender;
- (void)makeKeyWindow;
- (void)orderFront:(id)sender;
- (void)center;
- (void)close;
- (void)performClose:(id)sender;
- (BOOL)isDocumentEdited;
- (BOOL)isKeyWindow;
- (BOOL)makeFirstResponder:(NSResponder *)aResponder;

- (void)windowDidBecomeKey:(NSNotification *)aNotification;
- (void)windowDidResignKey:(NSNotification *)aNotification;
- (void)windowDidBecomeMain:(NSNotification *)aNotification;
- (void)windowWillClose:(NSNotification *)aNotification;

@end

#endif
