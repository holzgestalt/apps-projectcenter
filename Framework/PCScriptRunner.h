/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import <Foundation/Foundation.h>

/* Runs /bin/sh with arguments, as the Toolchains and Themes windows do with
 * make-toolchain.sh: its output, standard error included, goes to the output
 * block in whole lines as it comes, and the completion block gets the exit
 * status once the output has ended and the script has exited. */
@interface PCScriptRunner : NSObject
{
  NSTask *task;
  NSPipe *pipe;
  NSMutableData *pending;
  void (^output)(NSString *text);
  void (^completion)(int status, BOOL stopped);
  BOOL reachedEnd;
  BOOL stopped;
}

/* Returns nil with a reason in *error when the script cannot start. */
+ (instancetype)runShellArguments:(NSArray *)arguments
                           output:(void (^)(NSString *text))output
                       completion:(void (^)(int status, BOOL stopped))completion
                            error:(NSString **)error;
- (BOOL)isRunning;
- (void)stop;
@end
