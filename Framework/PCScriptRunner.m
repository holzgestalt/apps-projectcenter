/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import "PCScriptRunner.h"
#import <ProjectCenter/PCCompat.h>

@implementation PCScriptRunner

+ (instancetype)runShellArguments:(NSArray *)arguments
                           output:(void (^)(NSString *text))output
                       completion:(void (^)(int status, BOOL stopped))completion
                            error:(NSString **)error
{
  PCScriptRunner *runner = [[self new] autorelease];

  runner->output = [output copy];
  runner->completion = [completion copy];
  runner->task = [NSTask new];
  runner->pipe = [NSPipe new];
  runner->pending = [NSMutableData new];
  [runner->task setLaunchPath:@"/bin/sh"];
  [runner->task setArguments:arguments];
  [runner->task setStandardOutput:runner->pipe];
  [runner->task setStandardError:runner->pipe];
  [[NSNotificationCenter defaultCenter] addObserver:runner selector:@selector(_read:)
       name:NSFileHandleReadCompletionNotification object:[runner->pipe fileHandleForReading]];
  [[NSNotificationCenter defaultCenter] addObserver:runner selector:@selector(_exited:)
       name:NSTaskDidTerminateNotification object:runner->task];
  @try
  {
    [runner->task launch];
  }
  @catch (NSException *exception)
  {
    if (error) *error = [exception reason];
    [runner _clear];
    return nil;
  }
  [[runner->pipe fileHandleForReading] readInBackgroundAndNotify];
  /* Kept until the script has finished. */
  [runner retain];
  return runner;
}

- (BOOL)isRunning
{
  return task != nil;
}

- (void)stop
{
  if (![task isRunning]) return;
  stopped = YES;
  [task terminate];
}

- (void)_read:(NSNotification *)notification
{
  NSData *chunk = [[notification userInfo] objectForKey:NSFileHandleNotificationDataItem];
  NSUInteger length;

  if ([chunk length] > 0) [pending appendData:chunk];
  /* Keep a partial UTF-8 line for the next read. */
  length = [pending length];
  if ([chunk length] > 0)
  {
    const unsigned char *bytes = [pending bytes];
    while (length > 0 && bytes[length - 1] != '\n') length--;
  }
  if (length)
  {
    NSData *lines = [pending subdataWithRange:NSMakeRange(0, length)];
    NSString *text = [[[NSString alloc] initWithData:lines encoding:NSUTF8StringEncoding] autorelease];

    if (text == nil) text = [[[NSString alloc] initWithData:lines encoding:NSISOLatin1StringEncoding] autorelease];
    [pending replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
    if (output && text) output(text);
  }

  if ([chunk length] == 0)
  {
    reachedEnd = YES;
    [self _exited:nil];
  }
  else
  {
    [[pipe fileHandleForReading] readInBackgroundAndNotify];
  }
}

- (void)_exited:(NSNotification *)notification
{
  void (^done)(int, BOOL);
  int status;

  if (!reachedEnd || task == nil || [task isRunning]) return;
  status = [task terminationStatus];
  done = [completion retain];
  [self _clear];
  if (done) done(status, stopped);
  [done release];
  [self release];
}

- (void)_clear
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  DESTROY(task);
  DESTROY(pipe);
  DESTROY(pending);
  [output release];
  output = nil;
  [completion release];
  completion = nil;
}

- (void)dealloc
{
  [self _clear];
  [super dealloc];
}

@end
