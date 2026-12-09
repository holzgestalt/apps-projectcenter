// 
// GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html
//
// Copyright (C) 2001-2015 Free Software Foundation
//
// Authors: Sergii Stoian
//          Riccardo Mottola
//
// Description: 
//
// This file is part of GNUstep.
//
// This application is free software; you can redistribute it and/or
// modify it under the terms of the GNU General Public
// License as published by the Free Software Foundation; either
// version 2 of the License, or (at your option) any later version.
//
// This application is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
// Library General Public License for more details.
//
// You should have received a copy of the GNU General Public
// License along with this library; if not, write to the Free
// Software Foundation, Inc., 31 Milk Street #960789 Boston, MA 02196 USA.

#import <AppKit/AppKit.h>
#import <Protocols/Preferences.h>

#define EditorTextFont          @"EditorTextFont"
#define EditorTextFontSize      @"EditorTextFontSize"
#define ConsoleFixedFont        @"ConsoleFixedFont"
#define ConsoleFixedFontSize    @"ConsoleFixedFontSize"

#define EditorLines             @"EditorLines"
#define EditorColumns           @"EditorColumns"
#define EditorShowSideRuler     @"EditorShowSideRuler"
#define EditorShowInvisibles    @"EditorShowInvisibles"

#define EditorForegroundColor   @"EditorForegroundColor"
#define EditorBackgroundColor   @"EditorBackgroundColor"
#define EditorSelectionColor    @"EditorSelectionColor"

/* The code editor's color for one of the keys above: the one chosen in
 * Preferences, else the system's, which follows the appearance (dark mode)
 * or the theme. ProjectCenter used to store its defaults (black on white,
 * a dark gray selection) as if chosen: those count as not chosen and are
 * removed. */
static inline NSColor *PCEditorFSCColor(id <PCPreferences> prefs, NSString *key)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString       *stored = [defaults stringForKey:key];
  NSArray        *legacy;

  if ([key isEqualToString:EditorForegroundColor])
  {
    legacy = [NSArray arrayWithObjects:@"RGB 0.0 0.0 0.0", @"White 0.0", nil];
  }
  else if ([key isEqualToString:EditorBackgroundColor])
  {
    legacy = [NSArray arrayWithObjects:@"RGB 1.0 1.0 1.0", @"White 1.0", nil];
  }
  else
  {
    legacy = [NSArray arrayWithObjects:@"RGB 0.3 0.3 0.3", @"White 0.3",
              @"RGB 0.0 0.0 0.0", @"White 0.0", nil];
  }
  if (stored != nil && ![legacy containsObject:stored])
  {
    return [prefs colorForKey:key];
  }
  if (stored != nil)
  {
    [defaults removeObjectForKey:key];
  }
  if ([key isEqualToString:EditorForegroundColor])
  {
    return [NSColor textColor];
  }
  if ([key isEqualToString:EditorBackgroundColor])
  {
    return [NSColor textBackgroundColor];
  }
  return [NSColor selectedTextBackgroundColor];
}


@interface PCEditorFSCPrefs : NSObject <PCPrefsSection>
{
  id <PCPreferences>   prefs;
  
  IBOutlet NSBox       *editorFSCView;
  
  IBOutlet NSButton    *editorFontButton;
  IBOutlet NSTextField *editorFontField;
  IBOutlet NSButton    *consoleFixedFontButton;
  IBOutlet NSTextField *consoleFixedFontField;
  
  IBOutlet NSTextField *editorLinesField;
  IBOutlet NSTextField *editorColumnsField;
  
  IBOutlet NSColorWell *foregroundColorWell;
  IBOutlet NSColorWell *backgroundColorWell;
  IBOutlet NSColorWell *selectionColorWell;
  
  NSButton             *showInvisiblesButton;
  NSButton             *showSideRulerButton;
  
  NSFont               *currentEditorFont;
  NSFont               *currentConsoleFixedFont;
  NSColor              *currentBackgroundColor;
  NSColor              *currentForegroundColor;
  NSColor              *currentSelectionColor;
}

- (void)setEditorTextFont:(id)sender;
- (void)setConsoleFixedFont:(id)sender;

- (void)setEditorSize:(id)sender;
- (void)setEditorColor:(id)sender;
- (void)setRulerVisibility:(id)sender;
- (void)setShowInvisibles:(id)sender;

@end
