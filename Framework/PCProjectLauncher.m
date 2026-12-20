/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2020 Free Software Foundation

 Authors: Philippe C.D. Robert
 Serg Stoyan
 Riccardo Mottola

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

#import <AppKit/AppKit.h>

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProjectLauncher.h>
#import "PCXcodeProject.h"
#import <ProjectCenter/PCLaunchPath.h>
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCBundleManager.h>
#import <ProjectCenter/PCButton.h>
#import <ProjectCenter/PCLogController.h>
#import <Protocols/Preferences.h>


#import "Modules/Preferences/Misc/PCMiscPrefs.h"
#import "Modules/Preferences/EditorFSC/PCEditorFSCPrefs.h"


#ifndef NOTIFICATION_CENTER
#define NOTIFICATION_CENTER [NSNotificationCenter defaultCenter]
#endif

#ifndef IMAGE
#define IMAGE(X) [NSImage imageNamed: X]
#endif

enum {
  DEBUG_DEFAULT_TARGET = 1,
  DEBUG_DEBUG_TARGET   = 2
};

@protocol Terminal

- (BOOL)terminalRunProgram:(NSString *)path
             withArguments:(NSArray *)args
               inDirectory:(NSString *)directory
                properties:(NSDictionary *)properties;

@end

@implementation PCProjectLauncher (UserInterface)

- (void)_createComponentView
{
  NSScrollView       *scrollView;
  NSString           *string;
  NSAttributedString *attributedString;

  componentView = [[NSView alloc] initWithFrame:NSMakeRect(0,0,464,322)];
  [componentView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];

  /*
   * Top buttons
   */
  runButton = [[PCButton alloc] initWithFrame: NSMakeRect(0,271,43,43)];
  [runButton setTitle: @"Run"];
  [runButton setImage: PCSymbolImage(@"play.fill", @"Run", @"NSTouchBarPlayTemplate")];
  [runButton setTarget: self];
  [runButton setAction: @selector(run:)];
  [runButton setAutoresizingMask: (NSViewMaxXMargin | NSViewMinYMargin)];
  [runButton setButtonType: NSButtonTypeToggle];
  [componentView addSubview: runButton];
  RELEASE (runButton);

  debugButton = [[PCButton alloc] initWithFrame: NSMakeRect(44,271,43,43)];
  [debugButton setTitle: @"Debug"];
  [debugButton setImage: IMAGE(@"Debug")];
  [debugButton setTarget: self];
  [debugButton setAction: @selector(debug:)];
  [debugButton setAutoresizingMask: (NSViewMaxXMargin | NSViewMinYMargin)];
  [debugButton setButtonType: NSButtonTypeToggle];
  [componentView addSubview: debugButton];
  RELEASE (debugButton);

  /*
   *
   */
  scrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect (0,0,464,255)];

  [scrollView setHasHorizontalScroller:NO];
  [scrollView setHasVerticalScroller:YES];
  [scrollView setBorderType:NSNoBorder];
  [scrollView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

  stdOut=[[NSTextView alloc] initWithFrame:[[scrollView contentView] frame]];

  [stdOut setMinSize: NSMakeSize(0, 0)];
  [stdOut setMaxSize: NSMakeSize(1e7, 1e7)];
  [stdOut setRichText:YES];
  [stdOut setEditable:NO];
  [stdOut setSelectable:YES];
  [stdOut setVerticallyResizable: YES];
  [stdOut setHorizontallyResizable: NO];
  [stdOut setAutoresizingMask: NSViewWidthSizable | NSViewHeightSizable];
  [[stdOut textContainer] setWidthTracksTextView:YES];
  [[stdOut textContainer] setContainerSize:
   NSMakeSize([stdOut frame].size.width, 1e7)];

  // Font
  string  = @"=== Launcher ready ===";
  attributedString =
  [[NSAttributedString alloc] initWithString:string
                                  attributes:textAttributes];
  [[stdOut textStorage] setAttributedString:attributedString];

  [scrollView setDocumentView:stdOut];
  RELEASE (stdOut);

  [componentView addSubview: scrollView];
  RELEASE(scrollView);
}

@end

@implementation PCProjectLauncher

- (id)initWithProject:(PCProject *)aProject
{
  NSAssert (aProject, @"No project specified!");

  if ((self = [super init]))
  {
    id <PCPreferences> prefs;
    NSFont *font;
    NSString *fontName;
    CGFloat  fontSize;

    project = aProject;

    prefs = [[project projectManager] prefController];
    fontName = [prefs stringForKey:ConsoleFixedFont];
    fontSize = [prefs floatForKey:ConsoleFixedFontSize];
    font = [NSFont fontWithName:fontName size:fontSize];
    if (font == nil)
      font = [NSFont userFixedPitchFontOfSize:0];

    textAttributes =
    [NSDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
    [textAttributes retain];
  }

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog (@"PCProjectLauncher: dealloc");
#endif
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  if (launchTask)
  {
    if ([launchTask isRunning]) [launchTask terminate];
    RELEASE(launchTask);
  }
  RELEASE(readHandle);
  RELEASE(errorReadHandle);
  if ([debugger isDebugging])
  {
    [debugger stopDebugging];
  }
  RELEASE (componentView);
  RELEASE (textAttributes);
  RELEASE (debugger);

  [super dealloc];
}

- (NSView *)componentView;
{
  if (!componentView)
  {
    [self _createComponentView];
  }

  return componentView;
}

- (BOOL)isRunning
{
  return launchTask != nil;
}

- (BOOL)isDebugging
{
  return _isDebugging;
}

- (NSString *)applicationPath
{
  NSString *executable = [[project projectDict] objectForKey:@"XCODE_Executable"];
  if (executable) return [executable stringByDeletingLastPathComponent];
  if ([[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"]
      && ![[project projectDict] objectForKey:@"XCODE_BuildScript"])
  {
    NSString *built = [PCXcodeProject builtExecutableForProject:[project projectDict]];
    if (built) return [built stringByDeletingLastPathComponent];
  }
  if ([[project projectTypeName] isEqualToString: @"Application"])
  {
    NSString *appName;

    appName = [[project projectName] stringByAppendingPathExtension: @"app"];
    return [[project projectPath] stringByAppendingPathComponent: appName];
  }

  return nil;
}

- (NSString *)executablePath
{
  NSDictionary *metadata = [project projectDict];
  NSDictionary *scheme = [[PCXcodeProject buildSelectionForProject:metadata] objectForKey:@"Scheme"];
  NSString *configured = [[scheme objectForKey:@"ProjectCenter"] boolValue]
    ? nil : [metadata objectForKey:@"XCODE_Executable"];
  if (configured) return configured;
  if ([[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"]
      && [PCXcodeProject buildsWithGNUstepForProject:[project projectDict]]
      && ![PCXcodeProject buildScriptForProject:metadata])
  {
    return [PCXcodeProject builtExecutableForProject:[project projectDict]];
  }
#ifndef GNUSTEP
  /* Built by xcodebuild (see PCProjectBuilder): where Xcode puts it. */
  if ([[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"]
      && ![PCXcodeProject buildScriptForProject:metadata]
      && ![PCXcodeProject buildsWithGNUstepForProject:[project projectDict]])
  {
    NSString *built = [PCXcodeProject builtExecutableForProject:[project projectDict]];

    if (built)
    {
      return built;
    }
  }
#endif
  NSMutableArray *candidates;
  NSString      *projectPath;
  NSString      *projectName;
  NSString      *prjType;
  NSString      *path;
  NSEnumerator  *enumerator;
  NSFileManager *fm;

  projectPath = [project projectPath];
  projectName = [project projectName];
  prjType = [project projectTypeName];
  candidates = [NSMutableArray array];

  if ([prjType isEqualToString: @"Application"])
  {
    NSString *appPath;

    appPath = [self applicationPath];
    if (appPath)
    {
      [candidates addObject:
       [appPath stringByAppendingPathComponent: projectName]];
    }

    appPath = [[projectPath stringByAppendingPathComponent: @"obj"]
               stringByAppendingPathComponent:
                 [projectName stringByAppendingPathExtension: @"app"]];
    [candidates addObject:
     [appPath stringByAppendingPathComponent: projectName]];
  }
  else if ([prjType isEqualToString: @"Tool"])
  {
    [candidates addObject:
     [[projectPath stringByAppendingPathComponent: @"obj"]
      stringByAppendingPathComponent: projectName]];
    [candidates addObject:
     [projectPath stringByAppendingPathComponent: projectName]];
  }
  else
  {
    NSLog(@"Unknown project type to execute: %@", prjType);
    return nil;
  }

  fm = [NSFileManager defaultManager];
  enumerator = [candidates objectEnumerator];
  while ((path = [enumerator nextObject]))
  {
#ifdef  __MINGW__
    if ([[path pathExtension] length] == 0)
    {
      path = [path stringByAppendingPathExtension: @"exe"];
    }
#endif
    if ([fm isExecutableFileAtPath: path])
    {
      return path;
    }
  }

  return [candidates count] ? [candidates objectAtIndex: 0] : nil;
}

- (void)performRun
{
  if (![self isRunning] && !_isDebugging)
  {
    [runButton performClick:self];
  }
}

- (void)performStop
{
  if (launchTask)
  {
    [launchTask terminate];
  }
  else if (_isDebugging)
  {
    [debugger stopDebugging];
  }
}

- (void)performDebug
{
  if (![self isRunning] && !_isDebugging)
  {
    [self debug:self];
  }
}

- (NSString *)_debuggerPath
{
  NSString *gdbPath = [[[project projectManager] prefController] stringForKey:Debugger];

  return PCLaunchPath(gdbPath ? gdbPath : @"/usr/bin/gdb");
}

- (BOOL)canDebug
{
  return [PCXcodeProject canRunProject:[project projectDict]]
    && [[NSFileManager defaultManager] isExecutableFileAtPath:[self _debuggerPath]];
}

- (id<CodeDebugger>)debugger
{
  return debugger;
}

- (void)debuggerStateDidChange:(NSNotification *)aNotif
{
  if ([aNotif object] != debugger)
  {
    return;
  }
  if ([[[aNotif userInfo] objectForKey:@"State"] isEqual:PCDebuggerStateExited])
  {
    _isDebugging = NO;
    [debugButton setState:NSControlStateValueOff];
    [runButton setEnabled:YES];
  }
}

- (void)debug:(id)sender
{
  if (![PCXcodeProject canRunProject:[project projectDict]])
  {
    [debugButton setState:NSControlStateValueOff];
    return;
  }
  NSString        *executablePath;
  NSString        *gdbPath = nil;
  NSFileManager   *fm = [NSFileManager defaultManager];
  PCBundleManager *bundleManager = [[project projectManager] bundleManager];

  if ([project isExecutable])
  {
    executablePath = [self executablePath];
  }
  else
  {
    PCRunAlert(@"Debug",
                    @"The project is not executable",
                    @"Close", nil, nil, nil);
    [debugButton setState:NSControlStateValueOff];
    return;
  }

  NSLog(@"debug executable launch path: %@", executablePath);
  if ([fm isExecutableFileAtPath:executablePath] == NO)
  {
    PCRunAlert(@"Debug",
                    @"No executable! Please build the project first.",
                    @"Close",nil,nil);
    [debugButton setState:NSControlStateValueOff];
    return;
  }


  // Debugger
  gdbPath = [self _debuggerPath];

  if ([fm isExecutableFileAtPath:gdbPath] == NO)
  {
    PCRunAlert(@"Debug",
                    @"Specified debugger `%@` cannot be executed!",
                    @"Close",nil,nil,gdbPath);
    [debugButton setState:NSControlStateValueOff];
    return;
  }


  // Debugger: one session per run, shown in the project window.
  if (_isDebugging)
  {
    [[project projectWindow] showDebugArea:[debugger debugAreaView]];
    return;
  }
  if (debugger)
  {
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:PCDebuggerStateDidChangeNotification object:debugger];
    DESTROY(debugger);
  }
  debugger = [bundleManager objectForBundleType: @"debugger"
                                       protocol: @protocol(CodeDebugger)
                                       fileName: [executablePath stringByDeletingLastPathComponent]];
  if (nil == debugger)
  {
    NSLog(@"No debugger module found");
    [debugButton setState:NSControlStateValueOff];
    return;
  }
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(debuggerStateDidChange:)
                                               name:PCDebuggerStateDidChangeNotification object:debugger];
  _isDebugging = YES;
  [debugButton setState:NSControlStateValueOn];
  [runButton setEnabled:NO];
  [[project projectWindow] showDebugArea:[debugger debugAreaView]];
  [debugger setProject:project];
  if ([debugger respondsToSelector:@selector(setProgramArguments:)])
  {
    [debugger setProgramArguments:[PCXcodeProject launchArgumentsForProject:[project projectDict]]];
  }
  [debugger runExecutableAtPath:executablePath withDebugger:gdbPath];

  // turn debug button off...
  // [debugButton setState:NSControlStateValueOff];
}

- (void)run:(id)sender
{
  if (![PCXcodeProject canRunProject:[project projectDict]])
  {
    [runButton setState:NSControlStateValueOff];
    return;
  }
  NSMutableArray  *args = [[NSMutableArray alloc] init];
  BOOL            gnustep = [PCXcodeProject buildsWithGNUstepForProject:[project projectDict]];

  /* The project's GNUstep theme (GNUstep/ProjectCenter.plist). */
  if (gnustep)
  {
    [args addObjectsFromArray:[PCXcodeProject launchArgumentsForProject:[project projectDict]]];
  }
  NSPipe          *logPipe;
  NSPipe          *errorPipe;
  NSString        *executablePath;
  NSFileManager   *fm;

  // Check if project type is executable
  if ([project isExecutable])
  {
    executablePath = [self executablePath];
  }
  else
  {
    PCRunAlert(@"Run",
                    @"The project is not executable",
                    @"Close", nil, nil, nil);
    [runButton setState:NSControlStateValueOff];
    return;
  }

  NSLog(@"executable launch path: %@", executablePath);

  /* now check if the executable does exist. Perhaps make failed */
  fm = [NSFileManager defaultManager];
  if (![fm isExecutableFileAtPath:executablePath])
  {
    if ([executablePath length])
      PCRunAlert(@"Run",
                      @"The executable is missing or cannot be run at:\n%@\n\nCheck the Build Log for the current configuration.",
                      @"Close", nil, nil, executablePath);
    else
      PCRunAlert(@"Run",
                      @"ProjectCenter could not find an executable for the selected scheme.",
                      @"Close", nil, nil);
    [runButton setState:NSControlStateValueOff];
    RELEASE(args);
    return;
  }


  // [makeTask isRunning] doesn't work here.
  // "waitpid 7045, result -1, error No child processes" is printed.
  if (launchTask)
  {
    PCLogStatus(self, @"task will terminate");
    [launchTask terminate];
    RELEASE(args);
    return;
  }

  // Setting I/O
  logPipe = [NSPipe pipe];
  if (readHandle)
    [NOTIFICATION_CENTER removeObserver:self
                                  name:NSFileHandleDataAvailableNotification
                                object:readHandle];
  RELEASE(readHandle);
  readHandle = [[logPipe fileHandleForReading] retain];
  [stdOut setString:@""];
  [readHandle waitForDataInBackgroundAndNotify];

  [NOTIFICATION_CENTER addObserver:self
                          selector:@selector(logStdOut:)
                              name:NSFileHandleDataAvailableNotification
                            object:readHandle];

  errorPipe = [NSPipe pipe];
  if (errorReadHandle)
    [NOTIFICATION_CENTER removeObserver:self
                                  name:NSFileHandleDataAvailableNotification
                                object:errorReadHandle];
  RELEASE(errorReadHandle);
  errorReadHandle = [[errorPipe fileHandleForReading] retain];
  [stdOut setString:@""];
  [errorReadHandle waitForDataInBackgroundAndNotify];

  [NOTIFICATION_CENTER addObserver:self
                          selector:@selector(logErrOut:)
                              name:NSFileHandleDataAvailableNotification
                            object:errorReadHandle];

  // Launch task
  RELEASE(launchTask);
  launchTask = [[NSTask alloc] init];

  [NOTIFICATION_CENTER addObserver:self
                          selector:@selector(runDidTerminate:)
                              name:NSTaskDidTerminateNotification
                            object:launchTask];
#ifndef GNUSTEP
  /* "My Mac (Rosetta)": start a universal product as x86_64. */
  NSString *architecture = [PCXcodeProject launchArchitectureForProject:[project projectDict]];
  if (architecture && [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"]
      && ![[project projectDict] objectForKey:@"XCODE_Executable"])
  {
    [args insertObject:[@"-" stringByAppendingString:architecture] atIndex:0];
    [args insertObject:executablePath atIndex:1];
    executablePath = @"/usr/bin/arch";
  }
#endif
#ifndef GNUSTEP
  /* "My Mac (GNUstep)": GNUstep's libraries, as GNUstep.sh finds them. */
  if (gnustep && [PCXcodeProject GNUstepEnvironment])
  {
    [launchTask setEnvironment:[PCXcodeProject GNUstepEnvironment]];
  }
#endif
  [launchTask setArguments:args];
  [launchTask setCurrentDirectoryPath:[project projectPath]];
  [launchTask setLaunchPath:executablePath];
  [launchTask setStandardOutput:logPipe];
  [launchTask setStandardError:errorPipe];
  NSError *launchError = nil;
  if ([launchTask launchAndReturnError:&launchError])
  {
    [debugButton setEnabled:NO];
  }
  else
  {
    [NOTIFICATION_CENTER removeObserver:self name:NSTaskDidTerminateNotification object:launchTask];
    [NOTIFICATION_CENTER removeObserver:self name:NSFileHandleDataAvailableNotification object:readHandle];
    [NOTIFICATION_CENTER removeObserver:self name:NSFileHandleDataAvailableNotification object:errorReadHandle];
    RELEASE(launchTask);
    launchTask = nil;
    RELEASE(readHandle);
    readHandle = nil;
    RELEASE(errorReadHandle);
    errorReadHandle = nil;
    [runButton setState:NSControlStateValueOff];
    PCRunAlert(@"Run", @"Could not launch the executable:\n%@",
                @"Close", nil, nil, [launchError localizedDescription]);
  }

  RELEASE(args);
}

- (void)runDidTerminate:(NSNotification *)aNotif
{
  if ([aNotif object] != launchTask)
  {
    return;
  }

  [NOTIFICATION_CENTER removeObserver: self
                                 name: NSTaskDidTerminateNotification
                               object: launchTask];

  // The pipe notifications drain any remaining output independently of the
  // task lifetime. A subprocess may keep a pipe open after the task exits.
  [runButton setState:NSControlStateValueOff];
  [debugButton setState:NSControlStateValueOff];
  [runButton setEnabled:YES];
  [debugButton setEnabled:YES];
  [componentView display];

  RELEASE(launchTask);
  launchTask = nil;
  _isDebugging = NO;

}

- (void)logStdOut:(NSNotification *)aNotif
{
  NSData *data;

  if ([aNotif object] != readHandle) return;

  if ((data = [readHandle availableData]) && [data length] > 0)
  {
    [self logData:data error:NO];
    [readHandle waitForDataInBackgroundAndNotifyForModes:nil];
  }
  else
  {
    [NOTIFICATION_CENTER removeObserver: self
                                   name: NSFileHandleDataAvailableNotification
                                 object: readHandle];

  }
}

- (void)logErrOut:(NSNotification *)aNotif
{
  NSData *data;

  if ([aNotif object] != errorReadHandle) return;

  if ((data = [errorReadHandle availableData]) && [data length] > 0)
  {
    [self logData:data error:YES];
    [errorReadHandle waitForDataInBackgroundAndNotifyForModes:nil];
  }
  else
  {
    [NOTIFICATION_CENTER removeObserver: self
                                   name: NSFileHandleDataAvailableNotification
                                 object: errorReadHandle];

  }
}

@end

@implementation PCProjectLauncher (BuildLogging)

- (void)logString:(NSString *)str newLine:(BOOL)newLine
{
  [stdOut replaceCharactersInRange:NSMakeRange([[stdOut string] length],0)
                        withString:str];

  if (newLine) {
    [stdOut replaceCharactersInRange:NSMakeRange([[stdOut string] length], 0)
                          withString:@"\n"];
  }
  else {
    [stdOut replaceCharactersInRange:NSMakeRange([[stdOut string] length], 0)
                          withString:@" "];
  }

  [stdOut scrollRangeToVisible:NSMakeRange([[stdOut string] length], 0)];
}

- (void)logData:(NSData *)data error:(BOOL)yn
{
  NSString *s = nil;
  NSAttributedString *as = nil;

  //  [self logString:s newLine:NO];
  s = [[NSString alloc] initWithData:data
                            encoding:[NSString defaultCStringEncoding]];
  as = [[NSAttributedString alloc] initWithString:s
                                       attributes:textAttributes];
  [[stdOut textStorage] appendAttributedString: as];
  [stdOut scrollRangeToVisible:NSMakeRange([[stdOut string] length], 0)];

  [s release];
  [as release];
}

@end
