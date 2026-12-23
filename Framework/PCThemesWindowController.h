/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import <AppKit/AppKit.h>

/* The Themes window: the themes that cross toolchains and ProjectCenter's
 * container image are built with (GTK4Native, libs-gui's Default and
 * Classic, and the GNUstepThemes user default, which it edits), which of
 * them a toolchain has, and building them into one that is there. */
@interface PCThemesWindowController : NSWindowController
+ (instancetype)sharedController;
- (void)showThemesForToolchainAtPath:(NSString *)path;
@end
