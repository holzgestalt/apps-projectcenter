/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import "PCToolchainWindowController.h"
#import "PCToolchain.h"
#import <ProjectCenter/PCCompat.h>

@interface PCToolchainWindowController ()
{
  NSPopUpButton *installations;
  NSTextField *details;
  NSTextField *status;
  NSTextView *logView;
  NSButton *updateButton;
  NSButton *stopButton;
  NSButton *newButton;
  NSTask *task;
  NSPipe *logPipe;
  NSMutableData *logData;
  NSString *jobFolder;
  BOOL reachedEnd;
  BOOL stopped;
}
@end

@implementation PCToolchainWindowController

+ (instancetype)sharedController
{
  static PCToolchainWindowController *controller;
  if (controller == nil) controller = [self new];
  return controller;
}

- (NSButton *)_button:(NSString *)title action:(SEL)action x:(CGFloat)x width:(CGFloat)width
{
  NSButton *button = [[[NSButton alloc] initWithFrame:NSMakeRect(x, 10, width, 28)] autorelease];
  [button setTitle:title];
  [button setBezelStyle:NSBezelStyleRounded];
  [button setTarget:self];
  [button setAction:action];
  [[[self window] contentView] addSubview:button];
  return button;
}

- (void)loadWindow
{
  /* A panel: it never becomes the main window, so GNUstep doesn't give it
   * the main menu. Unlike most panels, it stays when the app isn't active. */
  NSPanel *window = [[[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 660, 430)
      styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO] autorelease];
  [window setHidesOnDeactivate:NO];
  [window setTitle:@"GNUstep Toolchains"];
  [window setReleasedWhenClosed:NO];
  [window setMinSize:NSMakeSize(525, 285)];
  [self setWindow:window];
  [window center];
  NSView *content = [window contentView];
  installations = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(12, 392, 636, 28) pullsDown:NO] autorelease];
  [installations setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [installations setTarget:self];
  [installations setAction:@selector(_selectInstallation:)];
  [content addSubview:installations];

  details = [NSTextField labelWithString:@""];
  [details setFrame:NSMakeRect(16, 368, 628, 20)];
  [details setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [details setSelectable:YES];
  [[details cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
  [content addSubview:details];

  NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12, 68, 636, 290)] autorelease];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [scroll setBorderType:NSBezelBorder];
  [scroll setHasVerticalScroller:YES];
  logView = [[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
  [logView setEditable:NO];
  [logView setRichText:NO];
  [logView setFont:[NSFont userFixedPitchFontOfSize:11]];
  [logView setAutoresizingMask:NSViewWidthSizable];
  [[logView textContainer] setWidthTracksTextView:YES];
  [logView setVerticallyResizable:YES];
  [logView setMaxSize:NSMakeSize(1e7, 1e7)];
  [scroll setDocumentView:logView];
  [content addSubview:scroll];

  status = [NSTextField labelWithString:@""];
  [status setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  [status setFrame:NSMakeRect(16, 44, 628, 18)];
  [content addSubview:status];
  newButton = [self _button:@"New…" action:@selector(_new:) x:12 width:76];
  [self _button:@"Register…" action:@selector(_register:) x:90 width:92];
  updateButton = [self _button:@"Update" action:@selector(_update:) x:184 width:76];
  stopButton = [self _button:@"Stop" action:@selector(_stop:) x:262 width:68];
  [stopButton setEnabled:NO];

  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_installationsChanged:)
                                               name:PCToolchainsDidChangeNotification object:nil];
  [self _refreshSelecting:nil];
}

- (void)showToolchainsAtPath:(NSString *)path
{
  if (installations == nil) [self loadWindow];
  [self showWindow:self];
  [self _refreshSelecting:[[PCToolchain installationAtPath:path] objectForKey:@"Path"]];
  [[self window] makeKeyAndOrderFront:self];
}

- (void)_refreshSelecting:(NSString *)path
{
  if (path == nil) path = [[[installations selectedItem] representedObject] objectForKey:@"Path"];
  [installations removeAllItems];
  for (NSDictionary *installation in [PCToolchain installations])
  {
    NSString *folder = [installation objectForKey:@"Path"];
    [installations addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", [installation objectForKey:@"Name"],
                                     [folder stringByAbbreviatingWithTildeInPath]]];
    [[installations lastItem] setRepresentedObject:installation];
    if ([folder isEqual:path]) [installations selectItem:[installations lastItem]];
  }
  if ([installations numberOfItems] == 0) [installations addItemWithTitle:@"No installed cross toolchains"];
  [self _selectInstallation:self];
}

- (void)_installationsChanged:(NSNotification *)notification
{
  [self _refreshSelecting:nil];
}

- (void)_selectInstallation:(id)sender
{
  NSDictionary *installation = [[installations selectedItem] representedObject];
  NSString *folder = [installation objectForKey:@"Path"];
  NSString *swift = [[installation objectForKey:@"Swift"] boolValue] ? @"Objective-C, C, C++, Swift" : @"Objective-C, C, C++";
  [details setStringValue:folder ? [NSString stringWithFormat:@"%@  ·  %@", swift, folder] : @""];
  [details setToolTip:folder];
  [newButton setEnabled:task == nil && jobFolder == nil];
  [updateButton setEnabled:folder != nil && task == nil && jobFolder == nil
                           && ![PCToolchain isSettingUpAtPath:folder]];
}

- (void)_register:(id)sender
{
  NSOpenPanel *panel = [NSOpenPanel openPanel];
  [panel setCanChooseDirectories:YES];
  [panel setCanChooseFiles:NO];
  [panel setMessage:@"Choose a cross toolchain folder containing GNUstep.sh."];
  if ([panel runModal] != NSModalResponseOK) return;
  NSString *path = [[[panel URLs] firstObject] path];
  if ([PCToolchain registerInstallationAtPath:path])
  {
    [self showToolchainsAtPath:path];
  }
  else
  {
    [status setStringValue:@"That folder does not contain a complete Debian or Fedora cross toolchain."];
  }
}

- (void)_new:(id)sender
{
  NSView *form = [[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 290, 33)] autorelease];
  NSPopUpButton *distribution = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 2, 178, 28) pullsDown:NO] autorelease];
  [distribution addItemsWithTitles:@[@"Debian trixie", @"Fedora 45"]];
  [form addSubview:distribution];
  NSPopUpButton *cpu = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(184, 2, 106, 28) pullsDown:NO] autorelease];
  [cpu addItemsWithTitles:@[@"arm64", @"x86_64"]];
  [form addSubview:cpu];
  NSString *message = [NSString stringWithFormat:@"Choose a distribution and CPU architecture. Installations go in %@.",
                        [[PCToolchain defaultFolder] stringByAbbreviatingWithTildeInPath]];
  if (!PCRunFormPanel(@"New Cross Toolchain", message, form, @"Make Toolchain")) return;

  BOOL fedora = [distribution indexOfSelectedItem] == 1;
  BOOL arm = [cpu indexOfSelectedItem] == 0;
  NSString *system = fedora ? @"fedora" : @"debian";
  NSString *release = fedora ? @"45" : @"trixie";
  NSString *arch = fedora ? (arm ? @"aarch64" : @"x86_64") : (arm ? @"arm64" : @"amd64");
  NSString *folder = [PCToolchain standardPathForDistribution:system release:release architecture:arch];
  [self _startWithArguments:[PCToolchain setupArgumentsForDistribution:system release:release
                                                         architecture:arch folder:folder] folder:folder];
}

- (void)_update:(id)sender
{
  NSDictionary *selected = [[installations selectedItem] representedObject];
  NSString *folder = [selected objectForKey:@"Path"];
  if (folder == nil) return;
  [self _startWithArguments:[PCToolchain setupArgumentsForDistribution:[selected objectForKey:@"Distribution"]
                                                                release:[selected objectForKey:@"Release"]
                                                           architecture:[selected objectForKey:@"Architecture"]
                                                                 folder:folder] folder:folder];
}

- (void)_startWithArguments:(NSArray *)arguments folder:(NSString *)folder
{
  if (task || jobFolder) return;
  if (arguments == nil)
  {
    [status setStringValue:@"ProjectCenter's toolchain setup script is missing."];
    return;
  }
  jobFolder = [folder copy];
  if (![PCToolchain beginSetupAtPath:folder])
  {
    [jobFolder release];
    jobFolder = nil;
    [status setStringValue:@"This toolchain is already building or being updated."];
    return;
  }

  task = [NSTask new];
  logPipe = [NSPipe new];
  logData = [NSMutableData new];
  reachedEnd = NO;
  stopped = NO;
  [task setLaunchPath:@"/bin/sh"];
  [task setArguments:arguments];
  [task setStandardOutput:logPipe];
  [task setStandardError:logPipe];
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_readLog:)
       name:NSFileHandleReadCompletionNotification object:[logPipe fileHandleForReading]];
  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_taskExited:)
       name:NSTaskDidTerminateNotification object:task];
  [logView setString:@""];
  [status setStringValue:[NSString stringWithFormat:@"Setting up %@…", [folder lastPathComponent]]];
  [self _selectInstallation:self];
  [stopButton setEnabled:YES];

  @try
  {
    [task launch];
    [[logPipe fileHandleForReading] readInBackgroundAndNotify];
  }
  @catch (NSException *exception)
  {
    [self _finish:[exception reason] success:NO];
  }
}

- (void)_readLog:(NSNotification *)notification
{
  NSData *chunk = [[notification userInfo] objectForKey:NSFileHandleNotificationDataItem];
  if ([chunk length] > 0) [logData appendData:chunk];

  /* Keep a partial UTF-8 line for the next read. */
  NSUInteger length = [logData length];
  if ([chunk length] > 0)
  {
    const unsigned char *bytes = [logData bytes];
    while (length > 0 && bytes[length - 1] != '\n') length--;
  }
  if (length)
  {
    NSData *lines = [logData subdataWithRange:NSMakeRange(0, length)];
    NSString *text = [[[NSString alloc] initWithData:lines encoding:NSUTF8StringEncoding] autorelease];
    if (text == nil) text = [[[NSString alloc] initWithData:lines encoding:NSISOLatin1StringEncoding] autorelease];
    NSTextStorage *storage = [logView textStorage];
    NSUInteger end = [storage length];
    BOOL atEnd = NSMaxY([logView visibleRect]) >= NSHeight([logView frame]) - 20;
    [storage replaceCharactersInRange:NSMakeRange(end, 0) withString:text ?: @""];
    if (atEnd) [logView scrollRangeToVisible:NSMakeRange([storage length], 0)];
    [logData replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
  }

  if ([chunk length] == 0)
  {
    reachedEnd = YES;
    [self _taskExited:nil];
  }
  else
  {
    [[logPipe fileHandleForReading] readInBackgroundAndNotify];
  }
}

- (void)_taskExited:(NSNotification *)notification
{
  if (!reachedEnd || [task isRunning]) return;
  int result = [task terminationStatus];
  NSString *message = stopped ? @"Toolchain setup stopped." : result == 0
    ? @"Toolchain is ready." : [NSString stringWithFormat:@"Toolchain setup failed (exit %d). See the log.", result];
  [self _finish:message success:!stopped && result == 0];
}

- (void)_finish:(NSString *)message success:(BOOL)success
{
  NSString *folder = [jobFolder autorelease];
  jobFolder = nil;

  [[NSNotificationCenter defaultCenter] removeObserver:self name:NSTaskDidTerminateNotification object:task];
  [[NSNotificationCenter defaultCenter] removeObserver:self name:NSFileHandleReadCompletionNotification
                                               object:[logPipe fileHandleForReading]];
  DESTROY(task);
  DESTROY(logPipe);
  DESTROY(logData);
  [PCToolchain endSetupAtPath:folder];
  if (success && ![PCToolchain registerInstallationAtPath:folder])
    message = @"Setup finished, but the toolchain does not have the files needed to build.";
  [status setStringValue:message ?: @"Toolchain setup could not start."];
  [stopButton setEnabled:NO];
  [self _refreshSelecting:folder];
}

- (void)_stop:(id)sender
{
  if (![task isRunning]) return;
  stopped = YES;
  [stopButton setEnabled:NO];
  [status setStringValue:@"Stopping toolchain setup…"];
  [task terminate];
}
@end
