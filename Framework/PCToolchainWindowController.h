/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import <AppKit/AppKit.h>

/* Appends a script's output to a log view, following it while the view
 * shows the end. */
void PCAppendLog(NSTextView *logView, NSString *text);

@interface PCToolchainWindowController : NSWindowController
+ (instancetype)sharedController;
- (void)showToolchainsAtPath:(NSString *)path;
@end
