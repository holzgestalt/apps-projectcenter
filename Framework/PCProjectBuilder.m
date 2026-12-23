/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2025 Free Software Foundation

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
#import <ProjectCenter/PCButton.h>

#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCLaunchPath.h>

#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCProjectBuilder.h>
#import <ProjectCenter/PCProjectBuilderOptions.h>
#import "PCXcodeProject.h"
#import "PCDeployment.h"
#import "PCToolchain.h"

#import <ProjectCenter/PCProjectEditor.h>
#import <Protocols/CodeEditor.h>
#import <ProjectCenter/PCSaveModified.h>

#import <ProjectCenter/PCLogController.h>
#import <Protocols/Preferences.h>

#import "../Modules/Preferences/Build/PCBuildPrefs.h"

#ifndef NOTIFICATION_CENTER
#define NOTIFICATION_CENTER [NSNotificationCenter defaultCenter]
#endif

NSString *PCProjectBuilderDidChangeNotification = @"PCProjectBuilderDidChangeNotification";
NSString *PCProjectBuilderIssuesDidChangeNotification = @"PCProjectBuilderIssuesDidChangeNotification";

static void SetBuildControl(NSButton *button, NSString *symbol, NSString *fallback, NSString *label) {
	NSImage *image = nil;
#ifdef GNUSTEP
	/* GNUstep's own system symbols, where its libs-gui has them, which a
	 * theme can replace with its icons; the old images otherwise. */
	SEL symbolSelector = @selector(imageWithSystemSymbolName:accessibilityDescription:);

	if ([NSImage respondsToSelector:symbolSelector]) {
		image = [NSImage performSelector:symbolSelector withObject:symbol withObject:label];
		[image setSize:NSMakeSize(16, 16)];
	}
#else
	image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
	image = [image imageWithSymbolConfiguration:
		[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium]];
	[button setAccessibilityLabel:label];
#endif
	if (image == nil) image = [NSImage imageNamed:fallback];
	[button setTitle:label];
	[button setImage:image];
	[button setImagePosition:image ? NSImageOnly : NSNoImage];
	[button setToolTip:label];
}

/* The file a compiler message names: relative to the folder the build runs
 * in, absolute as it is. Symbolic links are resolved, so a header that
 * ProjectCenter's compiler links into build/.../Headers opens as its source. */
static NSString *IssueFile(NSString *path, NSString *folder)
{
  if (![path isAbsolutePath])
  {
    path = [folder stringByAppendingPathComponent:path];
  }
  return [[path stringByStandardizingPath] stringByResolvingSymlinksInPath];
}

@implementation PCProjectBuilder

- (id)initWithProject:(PCProject *)aProject
{
#ifdef DEBUG
  NSLog (@"PCProjectBuilder: initWithProject");
#endif

  NSAssert(aProject, @"No project specified!");

  if ((self = [super init]))
  {
    project = aProject;
    buildStatusTarget = [[NSMutableString alloc] initWithString:@"all"];
    buildTarget = [[NSMutableString alloc] initWithString:@"all"];
    buildArgs = [[NSMutableArray array] retain];
    buildOptions = [[PCProjectBuilderOptions alloc] initWithProject:project
                                                           delegate:self];
    postProcess = NULL;
    makeTask = nil;
    _isBuilding = NO;
    _isCleaning = NO;
    _isCVLoaded = NO;

    if (PCLoadNib(@"Builder", self) == NO)
    {
      PCLogError(self, @"error loading Builder NIB file!");
      return nil;
    }
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(loadPreferences:)
     name:PCPreferencesDidChangeNotification
     object:nil];
    [self loadPreferences:nil];
  }

  return self;
}

- (void)dealloc
{
#ifdef DEBUG
  NSLog (@"PCProjectBuilder: dealloc");
#endif

  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [issueUpdateTimer invalidate];
  RELEASE(issueUpdateTimer);

  if ([componentView superview])
  {
    [componentView removeFromSuperview];
  }

  RELEASE(buildStatusTarget);
  RELEASE(buildTarget);
  RELEASE(buildArgs);
  RELEASE(archiveScript);
  RELEASE(archiveFolder);
  if (buildToolchain) [PCToolchain endBuildAtPath:buildToolchain];
  for (NSString *folder in archiveToolchains) [PCToolchain endBuildAtPath:folder];
  RELEASE(buildToolchain);
  RELEASE(toolchainEnvironment);
  RELEASE(archiveToolchains);
  RELEASE(buildOptions);

  RELEASE(successSound);
  RELEASE(failureSound);
  RELEASE(rootBuildDir);
  RELEASE(buildTool);

  //  NSLog(@"Project Builder--> componentView RC: %i",
  //	[componentView retainCount]);

  RELEASE(componentView);
  RELEASE(errorArray);
  RELEASE(errorString);
  RELEASE(issuesByFile);
  RELEASE(buildIssueSourceDate);
  RELEASE(buildResult);

  //  NSLog(@"Project Builder--> RC: %i", [self retainCount]);

  [super dealloc];
}

- (void)_updateBuildControls {
	if (_isBuilding) {
		SetBuildControl(buildButton, @"stop.fill", NSImageNameStopProgressTemplate,
			_isArchiving ? @"Stop Archive" : @"Stop Build");
	}
	else {
		SetBuildControl(buildButton, @"hammer", @"GSBuildTemplate", @"Build");
	}
	if (_isCleaning) {
		SetBuildControl(cleanButton, @"stop.fill", NSImageNameStopProgressTemplate, @"Stop Clean");
	}
	else {
		SetBuildControl(cleanButton, @"eraser", NSImageNameTrashEmpty, @"Clean");
	}
}

- (void)awakeFromNib
{
  NSScrollView *logScroll;

  if (_isCVLoaded)
  {
    return;
  }

  //  NSLog(@"ProjectBuilder awakeFromNib");

  [componentView retain];
  [componentView removeFromSuperview];

  //  NSLog(@"ProjectBuilder awakeFromNib: componentView RC:%i",
  //	[componentView retainCount]);

	[self _updateBuildControls];
	SetBuildControl(optionsButton, @"slider.horizontal.3", NSImageNameAdvanced, @"Build Options");
	[statusField setStringValue:@"Ready"];

  [errorsCountField setStringValue:@""];
  [self updateTargetField];

  /*
   *  Error output
   */
  errorArray = [[NSMutableArray alloc] initWithCapacity:0];
  errorString = [[NSMutableString alloc] initWithString:@""];

  /* Errors and warnings are listed in the project window's issue
   * navigator; this view shows the build log. */

  /*
   *  Log output
   */
  logScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0,0,480,133)];
  [logScroll setHasHorizontalScroller:NO];
  [logScroll setHasVerticalScroller:YES];
  [logScroll setBorderType:NSNoBorder];
  [logScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];

  logOutput = [[NSTextView alloc]
               initWithFrame:[[logScroll contentView] frame]];
  [logOutput setRichText:NO];
  [logOutput setEditable:NO];
  [logOutput setSelectable:YES];
  [logOutput setBackgroundColor:[NSColor textBackgroundColor]];
  [logOutput setTextColor:[NSColor textColor]];
  [logOutput setFont:[NSFont userFixedPitchFontOfSize:11.0]];
  [logOutput setTextContainerInset:NSMakeSize(14, 4)];
  /* A scrolling text view: as wide as the scroll view, as tall as its
   * text. A container that tracked the view's height would keep the view
   * from growing, and the log would stay at its top. */
  [logOutput setAutoresizingMask:NSViewWidthSizable];
  [[logOutput textContainer] setWidthTracksTextView:YES];
  [[logOutput textContainer] setHeightTracksTextView:NO];
  [logOutput setHorizontallyResizable:NO];
  [logOutput setVerticallyResizable:YES];
  [logOutput setMinSize:NSMakeSize(0, 0)];
  [logOutput setMaxSize:NSMakeSize(1E7, 1E7)];
  [[logOutput textContainer] setContainerSize:
   NSMakeSize ([logOutput frame].size.width, 1e7)];

  [logScroll setDocumentView:logOutput];
  RELEASE(logOutput);

  /*
   * Split view
   */
  [split addSubview:logScroll];
  RELEASE(logScroll);

  //  [split adjustSubviews];
  //  [componentView addSubview:split];
  //  RELEASE (split);

  _isCVLoaded = YES;
}

- (NSView *)componentView
{
  return componentView;
}

- (PCProject *)project
{
  return project;
}

/* On macOS an Xcode project without a GNUstep build script is built by
 * xcodebuild, as Xcode would, unless "My Mac (GNUstep)" is chosen; elsewhere
 * by ProjectCenter's built-in PBX compiler. Explicit legacy scripts still
 * take precedence for projects that configure one. */
- (NSArray *)_xcodebuildArgumentsForAction:(NSString *)action
{
#ifdef GNUSTEP
  return nil;
#else
  NSDictionary *projectDict = [project projectDict];

  if ([PCXcodeProject buildScriptForProject:projectDict] != nil
      || [PCXcodeProject buildsWithGNUstepForProject:projectDict])
  {
    return nil;
  }
  return [PCXcodeProject xcodebuildArgumentsForProject:projectDict
                                                action:action];
#endif
}

// --- Issues

/* The errors and warnings, each with its notes ("Notes"), as Xcode shows
 * them: a note that says where the file was included from comes before
 * its error, the others ("declared here") after it. A note without an
 * error or warning is an issue of its own. */
- (NSArray *)issues
{
  NSMutableArray *issues = [NSMutableArray array];
  NSMutableArray *includes = [NSMutableArray array];
  NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
  NSDictionary   *last = nil;

  for (NSDictionary *item in errorArray)
  {
    NSString *type = [[item objectForKey:@"Type"] stringByTrimmingCharactersInSet:space];
    NSString *message = [item objectForKey:@"Error"];
    NSPoint  position = NSPointFromString([item objectForKey:@"Position"]);
    NSMutableDictionary *issue;

    /* The other items are the file and include headings of the old list. */
    if ([type length] == 0)
    {
      continue;
    }
    if ([type isEqualToString:@"fatal error"])
    {
      type = @"error";
    }
    if ([message isKindOfClass:[NSAttributedString class]])
    {
      message = [(NSAttributedString *)message string];
    }
    message = [message stringByTrimmingCharactersInSet:space];
    issue = [NSMutableDictionary dictionaryWithObjectsAndKeys:
             [item objectForKey:@"File"], @"File",
             [NSNumber numberWithInt:(int)position.x], @"Line",
             [NSNumber numberWithInt:(int)position.y], @"Column",
             type, @"Type",
             message, @"Message",
             nil];
    if ([type isEqualToString:@"note"])
    {
      /* Swift's first include note is at <module-includes>, the module's
       * made-up source, which says nothing. */
      if ([[issue objectForKey:@"File"] hasPrefix:@"<"])
      {
        continue;
      }
      if ([message hasPrefix:@"in file included from "])
      {
        [includes addObject:issue];
      }
      else if (last != nil)
      {
        [[last objectForKey:@"Notes"] addObject:issue];
      }
      else
      {
        [issues addObject:issue];
      }
      continue;
    }
    [issue setObject:[NSMutableArray arrayWithArray:includes] forKey:@"Notes"];
    [includes removeAllObjects];
    [issues addObject:issue];
    last = issue;
  }
  [issues addObjectsFromArray:includes];
  return issues;
}

- (NSArray *)issuesForFile:(NSString *)path
{
  if ([path length] == 0 || [errorArray count] == 0)
  {
    return nil;
  }
  if (issuesByFile == nil)
  {
    NSMutableDictionary *byFile = [NSMutableDictionary dictionary];

    for (NSDictionary *issue in [self issues])
    {
      NSString *file = [issue objectForKey:@"File"];
      NSString *type = [issue objectForKey:@"Type"];
      NSMutableArray *fileIssues;

      if (![file isAbsolutePath] || [[issue objectForKey:@"Line"] integerValue] <= 0
          || !([type isEqual:@"error"] || [type isEqual:@"warning"]))
      {
        continue;
      }
      file = IssueFile(file, nil);
      fileIssues = [byFile objectForKey:file];
      if (fileIssues == nil)
      {
        fileIssues = [NSMutableArray array];
        [byFile setObject:fileIssues forKey:file];
      }
      [fileIssues addObject:issue];
    }
    issuesByFile = [byFile copy];
  }
  return [issuesByFile objectForKey:IssueFile(path, [project projectPath])];
}

- (NSDate *)buildIssueSourceDate
{
  return buildIssueSourceDate;
}

- (int)errorsCount
{
  return errorsCount;
}

- (int)warningsCount
{
  return warningsCount;
}

- (NSString *)buildResult
{
  return buildResult;
}

- (BOOL)buildSucceeded
{
  return buildSucceeded;
}

- (void)showIssue:(NSDictionary *)issue
{
  PCProjectEditor *projectEditor = [project projectEditor];
  NSString        *file = [issue objectForKey:@"File"];
  NSUInteger      line = [[issue objectForKey:@"Line"] unsignedIntegerValue];
  NSInteger       column = [[issue objectForKey:@"Column"] integerValue];
  id<CodeEditor>  editor;

  if ([file length] == 0)
  {
    return;
  }
  editor = [projectEditor openEditorForFile:file
                                   editable:YES
                                   windowed:NO];
  if (editor)
  {
    [projectEditor orderFrontEditorForFile:file];
    if (line > 0)
    {
      if ([editor respondsToSelector:@selector(goToBuildIssueAtLine:column:)])
        [editor goToBuildIssueAtLine:line column:column];
      else
        [editor scrollToLineNumber:line];
    }
  }
}

- (void)loadPreferences:(NSNotification *)aNotification
{
  id <PCPreferences> prefs = [[project projectManager] prefController];

  ASSIGN(successSound, [prefs stringForKey:SuccessSound]);
  ASSIGN(failureSound, [prefs stringForKey:FailureSound]);

  ASSIGN(rootBuildDir, [prefs stringForKey:RootBuildDirectory]);
  ASSIGN(buildTool, PCLaunchPath([prefs stringForKey:BuildTool]));
#ifdef _WIN32
  if (buildTool == nil)
    {
      ASSIGN(buildTool, PCLaunchPath(@"/usr/bin/make"));
    }
#endif
  if ([[project projectDict] objectForKey:@"XCODE_BuildScript"])
    ASSIGN(buildTool, PCLaunchPath(@"/bin/bash"));

  promptOnClean = [prefs boolForKey:PromptOnClean];
}

- (NSString *)_selectedTargetDescription {
	NSDictionary *metadata = [project projectDict];
	NSString *script = [metadata objectForKey:@"XCODE_BuildScript"];
	if (script) return [NSString stringWithFormat:@"Build script (%@)", [script lastPathComponent]];

	NSDictionary *scheme = [[PCXcodeProject buildSelectionForProject:metadata] objectForKey:@"Scheme"];
	NSArray *targets = [scheme objectForKey:@"Targets"];
	if ([targets count]) return [targets componentsJoinedByString:@", "];
	if ([scheme objectForKey:@"Name"]) return [scheme objectForKey:@"Name"];

	return [NSString stringWithFormat:@"%@ (GNUmakefile)", _isCleaning ? @"clean" : buildTarget];
}

- (void)_setTargetDescription:(NSString *)description {
	[targetField setStringValue:description];
	[targetField setToolTip:description];
}

- (void)updateTargetField {
	if (!_isBuilding && !_isCleaning && buildResult == nil) {
		[self _setTargetDescription:[self _selectedTargetDescription]];
	}
}

// --- Accessory
- (BOOL)isBuilding
{
  return _isBuilding;
}

- (BOOL)isCleaning
{
  return _isCleaning;
}

- (void)performStartBuild
{
  if (!_isBuilding && !_isCleaning)
  {
    [buildButton performClick:self];
  }
}

- (void)performStartClean
{
  if (!_isCleaning && !_isBuilding)
  {
    [cleanButton performClick:self];
  }
}

- (void)performStopBuild
{
  if (_isBuilding)
  {
    [buildButton performClick:self];
  }
  else if (_isCleaning)
  {
    [cleanButton performClick:self];
  }
}

- (void)performStartArchive
{
  if (!_isBuilding && !_isCleaning)
  {
    [self startArchive:self];
  }
}

- (BOOL)isArchiving
{
  return _isArchiving;
}

- (NSArray *)buildArguments
{
  NSDictionary   *projectDict = [project projectDict];
  NSMutableArray *args = [NSMutableArray new];
  id             argsValue = [projectDict objectForKey:PCBuilderArguments];


  if ([argsValue isKindOfClass:[NSArray class]])
  {
    [args addObjectsFromArray:argsValue];
  }
  else if ([argsValue isKindOfClass:[NSString class]])
  {
    NSMutableArray *items;

    items = [[argsValue componentsSeparatedByString:@" "] mutableCopy];
    [items removeObject:@""];
    [items removeObject:@" "];
    [args addObjectsFromArray:items];
    [items release];
  }

  // --- Get arguments from options
  if ([projectDict objectForKey:PCBuilderParallelism] != nil)
  {
    NSString *cpuStr;
    NSUInteger jobs;
    id parallelismValue;
    NSUInteger cpuCount;
    int parallelism;

    cpuCount = [[NSProcessInfo processInfo] processorCount];
    NSLog(@"Detected %lu CPUs/Cores", (unsigned long)cpuCount);

    parallelismValue = [projectDict objectForKey:PCBuilderParallelism];
    if ([parallelismValue isKindOfClass:[NSNumber class]])
    {
      NSLog(@"got expected NSNumber class");
      parallelism = (unsigned)[parallelismValue unsignedIntValue];
    }
    else
    {
      // From a saved project we get back a String not a Value
      NSLog(@"got unexpected class: %@", [parallelismValue className]);
      parallelism = (unsigned)[parallelismValue intValue];
    }

    jobs = 0;
    switch (parallelism)
    {
      case (Nis1):
        break;
        jobs = 1;
      case (NisCPUminus1):
        jobs = cpuCount - 1;
        break;
      case (NisCPU):
        jobs = cpuCount;
        break;
      case (NisCPUplus1):
        jobs = cpuCount + 1;
        break;
      case (NisCPUdiv2):
        jobs = cpuCount / 2;
        break;
      case (NisCPUdiv4):
        jobs = cpuCount / 4;
        break;
      default:
        NSLog(@"Unexpected CPU parallelism value");
        jobs = 1;
        break;
    }

    // enforce minimum job of 1
    if (jobs == 0)
      jobs = 1;

    NSLog(@"Jobs to : %lu", (unsigned long)jobs);
    if (jobs > 1)
    {
      cpuStr = [NSString stringWithFormat:@"-j%lu", (unsigned long)jobs];
      [args addObject:cpuStr];
    }
  }

  if ([projectDict objectForKey:@"XCODE_PROJECT_PATH"])
  { // An Xcode project's chosen build configuration: Debug builds with
    // debug=yes, as Xcode's Debug configuration has no optimization.
    NSString *configuration = [[PCXcodeProject buildSelectionForProject:projectDict]
                               objectForKey:@"Configuration"];

    [args addObject:([[configuration lowercaseString] hasPrefix:@"debug"]
                     ? @"debug=yes" : @"debug=no")];
  }
  else if ([[projectDict objectForKey:PCBuilderDebug] isEqualToString:@"YES"])
  { // there is no clear default; the default configuration of GNUstep-make
    // uses debug=no (since release 2.2.1, it had debug=yes before), but
    // that default can easily be changed at configuration time with the
    // --enable-debug-by-default configure option.
    [args addObject:@"debug=yes"];
  }
  else
  { // default is 'debug=yes'
    [args addObject:@"debug=no"];
  }

  if ([[projectDict objectForKey:PCBuilderStrip] isEqualToString:@"YES"])
  { // default is 'strip=no'
    [args addObject:@"strip=yes"];
  }

  if ([[projectDict objectForKey:PCBuilderSharedLibs] isEqualToString:@"NO"])
  { // default is 'shared=yes'
    [args addObject:@"shared=no"];
  }

  // Always add 'messages=yes' argument. Build output parsing assumes this.
  [args addObject:@"messages=yes"];
  // "Verbose ouput" option (Build Options panel) just toogle if build shows
  // as with argument 'messages=yes' or not.
  if ([[projectDict objectForKey:PCBuilderVerbose] isEqualToString:@"YES"])
  {
    verboseBuilding = YES;
  }
  else
  {
    verboseBuilding = NO;
  }

  return args;
}

// --- GUI Actions
- (void)startBuild:(id)sender
{
  if ([self stopMake:self] == YES)
  {// We've just stopped build process
    return;
  }

  // Set build arguments
  [buildArgs addObject:buildTarget];
  [buildArgs addObjectsFromArray:[self buildArguments]];

  //  NSLog(@"ProjectBuilder arguments: %@", buildArgs);

  currentEL = ELNone;
  lastEL = ELNone;
  nextEL = ELNone;
  lastIndentString = @"";

  buildStatus = @"Building…";
  [buildStatusTarget setString:@"Build"];
  [cleanButton setEnabled:NO];
  _isBuilding = YES;
  [self build:self];
}

- (void)startClean:(id)sender
{
  if ([self stopMake:self] == YES)
  {// We've just stopped build process
    return;
  }

  if (promptOnClean)
  {
    if (PCRunAlert(@"Project Clean",
                        @"Do you really want to clean project '%@'?",
                        @"Clean", @"Stop", nil, [project projectName])
        != NSAlertFirstButtonReturn)
    {
      [cleanButton setState:NSControlStateValueOff];
      return;
    }
  }

  // Set build arguments
  [buildArgs addObject:@"clean"];
  [buildArgs addObjectsFromArray:[self buildArguments]];

  buildStatus = @"Cleaning…";
  [buildStatusTarget setString:@"Clean"];
  [buildButton setEnabled:NO];
  _isCleaning = YES;
  [self build:self];
}

/* Archive runs one script, build/Deployment/archive.sh, which builds and
 * packages each platform in turn; its output is the build log. */
- (void)startArchive:(id)sender {
  NSDictionary    *projectDict = [project projectDict];
  NSString        *path = [projectDict objectForKey:@"XCODE_PROJECT_PATH"];
  NSMutableArray  *ready = [NSMutableArray array];
  NSMutableArray  *problems = [NSMutableArray array];
  NSUInteger      enabled = 0;
  PCProjectEditor *projectEditor = [project projectEditor];
  NSString        *folder, *script, *error = nil;

  if (_isBuilding || _isCleaning) return;
  if (path == nil)
  {
    PCRunAlert(@"Archive", @"Archive builds the platforms of an Xcode project's Deployment.",
                    @"OK", nil, nil);
    return;
  }
	NSDictionary *scheme = [[PCXcodeProject buildSelectionForProject:projectDict] objectForKey:@"Scheme"];
	for (PCDeployment *deployment in [PCDeployment deploymentsForProject:projectDict scheme:scheme])
  {
    NSArray *found;

    if (![deployment isEnabled])
    {
      continue;
    }
    enabled++;
    found = [deployment problemsForProject:projectDict];
    if ([found count] == 0)
    {
      [ready addObject:deployment];
    }
    else
    {
      [problems addObject:[NSString stringWithFormat:@"%@: %@",
                           [deployment name],
                           [found componentsJoinedByString:@" "]]];
    }
  }
  if (enabled == 0)
  {
    PCRunAlert(@"Archive",
                    @"The selected scheme has no platforms for Archive. Choose a scheme with a "
                    @"deployment or add platforms in the Deployment tab.", @"OK", nil, nil);
    return;
  }
  if ([problems count] && [ready count] == 0)
  {
    PCRunAlert(@"Archive", @"This computer can't archive the platforms:\n\n%@", @"OK", nil, nil,
                    [problems componentsJoinedByString:@"\n"]);
    return;
  }
  if ([problems count]
      && PCRunAlert(@"Archive", @"This computer can't archive some platforms:\n\n%@\n\nArchive the others?",
                         @"Archive", @"Cancel", nil, [problems componentsJoinedByString:@"\n"])
      != NSAlertFirstButtonReturn)
  {
    return;
  }
  if ([projectEditor hasModifiedFiles]
      && !PCRunSaveModifiedFilesPanel(projectEditor, @"Save and Archive", @"Archive Anyway", @"Cancel"))
  {
    return;
  }

  NSMutableArray *reserved = [NSMutableArray array];
  for (PCDeployment *deployment in ready)
  {
    if (![[deployment buildMethodForProject:projectDict] isEqual:PCBuildMethodToolchain]) continue;
    NSString *toolchain = [[deployment valueForSetting:PCDeploymentSettingToolchain project:projectDict]
                            stringByExpandingTildeInPath];
    if ([reserved containsObject:toolchain]) continue;
    if (![PCToolchain beginBuildAtPath:toolchain])
    {
      for (NSString *used in reserved) [PCToolchain endBuildAtPath:used];
      PCRunAlert(@"Archive", @"%@ is being set up. Start Archive when it is ready.",
                 @"Close", nil, nil, [toolchain lastPathComponent]);
      return;
    }
    [reserved addObject:toolchain];
  }

  folder = [PCDeployment archiveFolderForProject:projectDict];
  script = [PCDeployment writeArchiveScriptsForProject:projectDict deployments:ready folder:folder
                                              makeTool:buildTool error:&error];
  if (script == nil)
  {
    for (NSString *used in reserved) [PCToolchain endBuildAtPath:used];
    PCRunAlert(@"Archive", @"%@", @"OK", nil, nil, error);
    return;
  }
  ASSIGN(archiveScript, script);
  ASSIGN(archiveToolchains, reserved);
  ASSIGN(archiveFolder, folder);
  currentEL = ELNone;
  lastEL = ELNone;
  nextEL = ELNone;
  lastIndentString = @"";
  NSMutableOrderedSet *targets = [NSMutableOrderedSet orderedSet];
  for (PCDeployment *deployment in ready)
  {
    if ([[deployment targetName] length]) [targets addObject:[deployment targetName]];
  }
  [self _setTargetDescription:[[targets array] componentsJoinedByString:@", "]];
  buildStatus = @"Archiving…";
  [buildStatusTarget setString:@"Archive"];
  [buildButton setState:NSControlStateValueOn];
  [cleanButton setEnabled:NO];
  _isBuilding = YES;
  _isArchiving = YES;
  [self build:self];
}

- (BOOL)stopMake:(id)sender
{
  if (makeTask && [makeTask isRunning])
  {
    PCLogStatus(self, @"task will terminate");
    NS_DURING
    {
      [makeTask terminate];
    }
    NS_HANDLER
    {
      return NO;
    }
    NS_ENDHANDLER
    return YES;
  }

  return NO;
}

- (void)showOptionsPanel:(id)sender
{
  [buildOptions show:[[componentView window] frame]];
}

- (void)_postIssueUpdate
{
  DESTROY(issueUpdateTimer);
  [NOTIFICATION_CENTER postNotificationName:PCProjectBuilderIssuesDidChangeNotification
                                     object:self];
}

- (void)cleanupAfterMake:(NSString *)statusString
{
  //  NSString *statusString;

  [issueUpdateTimer invalidate];
  DESTROY(issueUpdateTimer);

  if (_isBuilding || _isCleaning)
  {
    //      statusString =[NSString stringWithFormat:
    //	@"%@ - %@ terminated", [project projectName], buildStatusTarget];
    [statusField setStringValue:statusString];
    [[project projectWindow] updateStatusLineWithText:statusString];
  }

  // Restore buttons state
  if (_isBuilding)
  {
    [buildButton setState:NSControlStateValueOff];
    [cleanButton setEnabled:YES];
    _isBuilding = NO;
  }
  else if (_isCleaning)
  {
    [cleanButton setState:NSControlStateValueOff];
    [buildButton setEnabled:YES];
    _isCleaning = NO;
  }

  _isArchiving = NO;
  if (buildToolchain) [PCToolchain endBuildAtPath:buildToolchain];
  for (NSString *folder in archiveToolchains) [PCToolchain endBuildAtPath:folder];
  DESTROY(buildToolchain);
  DESTROY(toolchainEnvironment);
  DESTROY(archiveToolchains);
	[self _updateBuildControls];
  [buildArgs removeAllObjects];
  [buildStatusTarget setString:@"Default"];

  // Initiated in [self build:]
  // Errors can still arrive after the build.
  DESTROY(currentBuildPath);
  DESTROY(currentBuildFile);

  [NOTIFICATION_CENTER postNotificationName:PCProjectBuilderDidChangeNotification
                                     object:self];
}

// --- Actions
- (BOOL)prebuildCheck
{
  PCFileManager   *pcfm = [PCFileManager defaultManager];
  NSFileManager   *fm = [NSFileManager defaultManager];
  NSString        *buildDir;
  PCProjectEditor *projectEditor;
  NSInteger             ret;

  NSDictionary *metadata = [project projectDict];
  NSDictionary *selection = [PCXcodeProject buildSelectionForProject:metadata];
  if ([[[selection objectForKey:@"Destination"] objectForKey:@"Unavailable"] boolValue]
      || [[[selection objectForKey:@"Scheme"] objectForKey:@"Unavailable"] boolValue])
  {
    PCRunAlert(@"Project Build", @"Choose an available scheme and destination in the toolbar.",
               @"Close", nil, nil);
    return NO;
  }
  NSString *toolchain = [PCXcodeProject crossToolchainForProject:metadata];
  if (toolchain)
  {
    if (![PCToolchain beginBuildAtPath:toolchain])
    {
      PCRunAlert(@"Project Build", @"%@ is being set up. Start the build when it is ready.",
                 @"Close", nil, nil, [toolchain lastPathComponent]);
      return NO;
    }
    ASSIGN(buildToolchain, toolchain);
    ASSIGN(toolchainEnvironment, [PCXcodeProject buildEnvironmentForProject:metadata]);
    if (toolchainEnvironment == nil)
    {
      PCRunAlert(@"Project Build", @"Could not load the GNUstep environment in %@.",
                 @"Close", nil, nil, toolchain);
      return NO;
    }
  }
#ifndef GNUSTEP
  if (buildToolchain == nil && [PCXcodeProject buildsWithGNUstepForProject:metadata] && [PCXcodeProject GNUstepEnvironment] == nil)
  {
    if ([PCXcodeProject GNUstepMakefiles] == nil)
    {
      PCRunAlert(@"GNUstep Build",
                      @"There is no GNUstep.sh in %@, the GNUstep chosen in Preferences → Misc. "
                      @"Choose another installation there, or another destination.",
                      @"OK", nil, nil, [PCXcodeProject chosenGNUstep]);
    }
    else
    {
      PCRunAlert(@"GNUstep Build",
                      @"GNUstep's environment could not be set up from %@/GNUstep.sh. "
                      @"Choose another destination, or check the GNUstep installation.",
                      @"OK", nil, nil, [PCXcodeProject GNUstepMakefiles]);
    }
    return NO;
  }
#endif
  if ([metadata objectForKey:@"XCODE_PROJECT_PATH"] &&
      ![PCXcodeProject buildScriptForProject:metadata] &&
      [self _xcodebuildArgumentsForAction:@"build"] == nil &&
      [PCXcodeProject GNUstepBuildArgumentsForProject:metadata action:@"build"] == nil)
  {
    PCRunAlert(@"GNUstep Build Required",
                    @"ProjectCenter's built-in Xcode build tool is missing. Reinstall ProjectCenter to build this project with GNUstep.", @"OK", nil, nil);
    return NO;
  }

  // Checking for project 'edited' state
  if ([project isProjectChanged])
  {
    ret = PCRunAlert(@"Project Build",
                          @"Project was changed and not saved.\n"
                          @"Do you want to save project before building it?",
                          @"Stop Build", @"Save and Build", nil);
    switch (ret)
    {
      case NSAlertSecondButtonReturn: // Save Project
        [project save];
        break;

      default:
        return NO;
    }
  }
  else
  {
    // Synchronize PC.project and generate files
    [project save];
  }

  // Checking if edited files exist
  projectEditor = [project projectEditor];
  if ([projectEditor hasModifiedFiles])
  {
    if (!PCRunSaveModifiedFilesPanel(projectEditor,
                                     @"Save and Build",
                                     @"Build Anyway",
                                     @"Cancel"))
    {
      return NO;
    }
  }

  // Check build tool path
  if ([PCXcodeProject GNUstepBuildArgumentsForProject:metadata action:@"build"] == nil &&
      (!buildTool || !([fm fileExistsAtPath:buildTool] || [fm fileExistsAtPath:[buildTool stringByAppendingPathExtension: @"exe"]])))
  {
    PCRunAlert(@"Project Build",
                    @"Build tool '%@' not found. Check preferences.\n"
                    @"Build will be terminated.",
                    @"Close", nil, nil, buildTool);
    return NO;
  }

  // Create root build directory if not exist
  if (rootBuildDir && ![rootBuildDir isEqualToString:@""])
  {
    buildDir = [NSString
                stringWithFormat:@"%@.build", [project projectName]];
    buildDir = [rootBuildDir stringByAppendingPathComponent:buildDir];
    if (![fm fileExistsAtPath:rootBuildDir] ||
        ![fm fileExistsAtPath:buildDir])
    {
      [pcfm createDirectoriesIfNeededAtPath:buildDir];
    }
  }

  return YES;
}

- (void)build:(id)sender
{
  // Make runtime vars
  // Released in [self cleanupAfterMake]
  currentBuildPath = [[NSMutableString alloc]
                      initWithString:[project projectPath]];
  currentBuildFile = [[NSMutableString alloc] initWithString:@""];

  // Checking build conditions (Archive checked its platforms)
  if (!_isArchiving && [self prebuildCheck] == NO)
  {
    [self cleanupAfterMake:[NSString stringWithFormat:@"%@ cancelled", buildStatusTarget]];
    return;
  }

	if (!_isArchiving) [self _setTargetDescription:[self _selectedTargetDescription]];

  // Prepearing to building
  stdOutPipe = [[NSPipe alloc] init];
  stdOutHandle = [stdOutPipe fileHandleForReading];

  stdErrorPipe = [[NSPipe alloc] init];
  stdErrorHandle = [stdErrorPipe fileHandleForReading];

  [errorsCountField setStringValue:@""];
  errorsCount = 0;
  warningsCount = 0;

  [statusField setStringValue:buildStatus];
  [[project projectWindow] updateStatusLineWithText:buildStatus];
	[self _updateBuildControls];

  // Run make task
  [logOutput setString:@""];
  [errorArray removeAllObjects];
  DESTROY(issuesByFile);
  ASSIGN(buildIssueSourceDate, [NSDate date]);
  DESTROY(buildResult);
  [NOTIFICATION_CENTER postNotificationName:PCProjectBuilderDidChangeNotification
                                     object:self];

  [NOTIFICATION_CENTER addObserver:self
                          selector:@selector(buildDidTerminate:)
                              name:NSTaskDidTerminateNotification
                            object:nil];

  makeTask = [[NSTask alloc] init];
  NSString *script = [PCXcodeProject buildScriptForProject:[project projectDict]];
  NSArray  *xcodebuildArgs = _isArchiving ? nil : [self _xcodebuildArgumentsForAction:
                              _isCleaning ? @"clean" : @"build"];
  NSArray *nativeArgs = _isArchiving ? nil
    : [PCXcodeProject GNUstepBuildArgumentsForProject:[project projectDict]
        action:_isCleaning ? @"clean" : @"build"];
  _usesXcodebuild = (xcodebuildArgs != nil) && !_isArchiving;
  if (_isArchiving)
  {
    [makeTask setArguments:[NSArray arrayWithObject:archiveScript]];
  }
  else if (_usesXcodebuild)
  {
	NSUInteger index = [xcodebuildArgs indexOfObject:@"-target"];
	if (index != NSNotFound && index + 1 < [xcodebuildArgs count]) {
		[self _setTargetDescription:[xcodebuildArgs objectAtIndex:index + 1]];
	}
    [makeTask setArguments:xcodebuildArgs];
  }
  else if (nativeArgs)
  {
    [makeTask setArguments:nativeArgs];
  }
  else if (script)
  {
    NSMutableArray *arguments = [NSMutableArray arrayWithObject:script];
    [arguments addObjectsFromArray:buildArgs];
    if (buildToolchain)
      [arguments addObject:[@"GNUSTEP_BUILD_DIR=" stringByAppendingString:
                            [PCXcodeProject crossBuildDirectoryForProject:[project projectDict]]]];
    [makeTask setArguments:arguments];
  }
  else [makeTask setArguments:buildArgs];
  /* GNUstep's make needs the environment of GNUstep.sh and the theme;
   * Archive's scripts set up their own. */
  if (!_usesXcodebuild && !_isArchiving)
  {
    [makeTask setEnvironment:toolchainEnvironment ?: [PCXcodeProject buildEnvironmentForProject:[project projectDict]]];
  }
  [makeTask setCurrentDirectoryPath:[project projectPath]];
  [makeTask setLaunchPath:PCLaunchPath(_isArchiving ? @"/bin/sh"
    : _usesXcodebuild ? [PCXcodeProject xcodebuildPath]
    : nativeArgs ? @"/usr/bin/env" : buildTool)];
  [makeTask setStandardOutput:stdOutPipe];
  [makeTask setStandardError:stdErrorPipe];

  [self logBuildString:
   [NSString stringWithFormat:@"=== %@ started ===", buildStatusTarget]
               newLine:YES];

  NS_DURING
  {
    [makeTask launch];

    // now that we know that the task is running start logging
    [stdOutHandle waitForDataInBackgroundAndNotify];
    [NOTIFICATION_CENTER addObserver:self
                            selector:@selector(logStdOut:)
                                name:NSFileHandleDataAvailableNotification
                              object:stdOutHandle];
    _isLogging = YES;

    [stdErrorHandle waitForDataInBackgroundAndNotify];
    [NOTIFICATION_CENTER addObserver:self
                            selector:@selector(logErrOut:)
                                name:NSFileHandleDataAvailableNotification
                              object:stdErrorHandle];
    _isErrorLogging = YES;
  }
  NS_HANDLER
  {
    PCRunAlert(@"Problem Launching Build Tool",
                    [localException reason],
                    @"OK", nil, nil, nil);

    //Clean up after task is terminated
    [NOTIFICATION_CENTER
     postNotificationName:NSTaskDidTerminateNotification
     object:makeTask];
  }
  NS_ENDHANDLER
}

- (void)buildDidTerminate:(NSNotification *)aNotif
{
  int      status;
  NSString *logString;
  NSString *statusString;

  if ([aNotif object] != makeTask)
  {
    return;
  }

  //  NSLog(@"task did terminate");

  [NOTIFICATION_CENTER removeObserver:self
                                 name:NSTaskDidTerminateNotification
                               object:nil];

  // If task was not launched catch exception
  NS_DURING
  {
    status = [makeTask terminationStatus];
  }
  NS_HANDLER
  {
    status = 1;
  }
  NS_ENDHANDLER

  // Finish task
  // TODO: Strange behaviour of pipe and file handlers alloc/release. Also
  // they have big retain count here (2 or 3). Why? Notification retains it?
  RELEASE(makeTask);
  makeTask = nil;

  // Wait while logging ends
  while (_isLogging || _isErrorLogging)
  {
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate distantFuture]];
  }

  RELEASE(stdOutPipe);
  RELEASE(stdErrorPipe);

	if (_isArchiving && status == 0) {
		NSURL *archiveURL = [NSURL fileURLWithPath:archiveFolder isDirectory:YES];
		NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:archiveURL
			includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
		if ([files count] == 0) {
			[self logBuildString:@"error: Archive produced no packages." newLine:YES];
			status = 1;
		}
	}

  [self updateErrorsCountField];

	buildSucceeded = (status == 0);
	RELEASE(buildResult);
	buildResult = [[NSString alloc] initWithFormat:@"%@ %@", buildStatusTarget,
		buildSucceeded ? @"succeeded" : @"failed"];
	statusString = buildResult;
	logString = [NSString stringWithFormat:@"=== %@ ===", buildResult];
	[self logBuildString:logString newLine:YES];
	if (_isArchiving) {
		if (buildSucceeded) {
			[[NSWorkspace sharedWorkspace] selectFile:archiveFolder inFileViewerRootedAtPath:@""];
		}
		else {
			[[project projectWindow] showProjectBuild:self];
		}
	}

  // Run post process if configured
  /*  if (status && postProcess)
   {
   [self performSelector:postProcess];
   postProcess = NULL;
   }*/

  [self cleanupAfterMake:statusString];
}

// --- BuilderOptions delegate
- (void)targetDidSet:(NSString *)target
{
  [buildTarget setString:target];
  [self updateTargetField];
}

@end

@implementation PCProjectBuilder (Logging)

- (void)updateErrorsCountField
{
  NSString *string;
  NSString *errorsString = @"";
  NSString *warningsString = @"";

  if (errorsCount > 0)
  {
    if (errorsCount > 1)
    {
      errorsString = [NSString stringWithFormat:@"%i errors",
                      errorsCount];
    }
    else
    {
      errorsString = @"1 error";
    }
  }

  if (warningsCount > 0)
  {
    if (warningsCount > 1)
    {
      warningsString = [NSString stringWithFormat:@"%i warnings",
                        warningsCount];
    }
    else
    {
      warningsString = @"1 warning";
    }
  }

  string = [NSString stringWithFormat:@"%@ %@", errorsString, warningsString];
  [errorsCountField setStringValue:string];
}

// --- Data notifications
// Both methods make call to dipatcher logData:error:
- (void)logStdOut:(NSNotification *)aNotif
{
  NSData *data;

  if ((data = [stdOutHandle availableData]) && [data length] > 0)
  {
    [self logData:data error:NO];
    [stdOutHandle waitForDataInBackgroundAndNotify];
  }
  else
  {
    // stop logging after the task has closed the pipe
    [NOTIFICATION_CENTER removeObserver:self
                                   name:NSFileHandleDataAvailableNotification
                                 object:stdOutHandle];
    _isLogging = NO;
  }
}

- (void)logErrOut:(NSNotification *)aNotif
{
  NSData *data;

  if ((data = [stdErrorHandle availableData]) && [data length] > 0)
  {
    [self logData:data error:YES];
    [stdErrorHandle waitForDataInBackgroundAndNotify];
  }
  else
  {
    // stop logging after the task has closed the pipe
    [NOTIFICATION_CENTER removeObserver:self
                                   name:NSFileHandleDataAvailableNotification
                                 object:stdErrorHandle];
    _isErrorLogging = NO;
  }
}

// --- Dispatching
- (void)logData:(NSData *)data
          error:(BOOL)isError
{
  NSString *dataString;
  NSRange  newLineRange;
  NSRange  lineRange;
  NSString *lineString;

  dataString = [[NSString alloc]
                initWithData:data
                encoding:[NSString defaultCStringEncoding]];

  // Process new data
  lineRange.location = 0;
  newLineRange.location = 0;
  // 'errorString' collects data across logData:error: calls until
  // new line character is appeared.
  [errorString appendString:dataString];
  while (newLineRange.location != NSNotFound)
  {
    newLineRange = [errorString rangeOfString:@"\n"];
    /*      NSLog(@"Line(%i) new line range: %i,%i for string\n<--|%@|-->",
     [errorString length],
     newLineRange.location, newLineRange.length,
     errorString);*/

    if (newLineRange.location < [errorString length])
    {
      //  	  NSLog(@"<------%@------>", errorString);

      lineRange.length = newLineRange.location+1;
      lineString = [errorString substringWithRange:lineRange];
      [errorString deleteCharactersInRange:lineRange];

      // Send it to error view
      // Do not process make errors in other mode but building. Maybe
      // some day...
      /* xcodebuild prints the compiler's messages on standard output. */
      if (_isBuilding && (isError || _usesXcodebuild || _isArchiving))
      {
        [self logErrorString:lineString];
      }
      /* The log shows the compiler's messages as they are; the issue
       * navigator lists them by file. Archive's scripts print what they
       * do, which is shown as it is too. */
      if (isError || _usesXcodebuild || _isArchiving)
      {
        [self appendToLog:lineString];
      }
      else
      {
        [self logBuildString:lineString newLine:NO];
      }
    }
    else
    {
      newLineRange.location = NSNotFound;
      continue;
    }
  }

  RELEASE(dataString);
}

@end

@implementation PCProjectBuilder (BuildLogging)

// --- Parsing utilities
- (BOOL)line:(NSString *)lineString startsWithString:(NSString *)substring
{
  NSInteger position = 0;
  NSRange   range = NSMakeRange(position,1);

  while ([[lineString substringWithRange:range] isEqualToString:@" "])
  {
    range.location = ++position;
  }

  /*  NSLog(@"Line '%@' position: %i substring '%@'",
   lineString, position, substring);*/

  range = [lineString rangeOfString:substring];
  if ((range.location == NSNotFound) ||
      (range.location != position))
  {
    return NO;
  }

  return YES;
}

// Clean leading spaces and return cleaned array of components
- (NSArray *)componentsOfLine:(NSString *)lineString
{
  NSArray        *lineComponents;
  NSMutableArray *tempComponents;

  lineComponents = [lineString componentsSeparatedByString:@" "];
  tempComponents = [NSMutableArray arrayWithArray:lineComponents];

  while ([[tempComponents objectAtIndex:0] isEqualToString:@""])
  {
    [tempComponents removeObjectAtIndex:0];
  }

  return tempComponents;
}

// Line starts with 'gmake' or 'make'.
// Changes 'currentBuildPath' if line starts with
// "Entering directory" or "Leaving directory".
// For example:
// gmake[1]: Entering directory '/Users/me/Project/Subproject.subproj'
- (void)parseMakeLine:(NSString *)lineString
{
  NSMutableArray *makeLineComponents;
  NSString       *makeLine;
  NSString       *pathComponent;
  NSString       *path;

  //  NSLog(@"parseMakeLine: %@", lineString);

  makeLineComponents = [NSMutableArray
                        arrayWithArray:[lineString componentsSeparatedByString:@" "]];

  // Don't check for item at index 0 contents (it's 'gmake[1]:' or 'make[1]:')
  // just remove it.
  [makeLineComponents removeObjectAtIndex:0];
  makeLine = [makeLineComponents componentsJoinedByString:@" "];

  if ([self line:makeLine startsWithString:@"Entering directory"])
  {
    pathComponent = [makeLineComponents objectAtIndex:2];
    path = [pathComponent
            substringWithRange:NSMakeRange(1,[pathComponent length]-3)];
    //      NSLog(@"Go down to %@", path);
    [currentBuildPath setString:path];
  }
  else if ([self line:makeLine startsWithString:@"Leaving directory"])
  {
    //      NSLog(@"Go up from %@", [makeLineComponents objectAtIndex:2]);
    [currentBuildPath
     setString:[currentBuildPath stringByDeletingLastPathComponent]];
  }
  //  NSLog(@"Current build path: %@", currentBuildPath);
}

// Should return:
// 'Compiling ...'
// 'Linking ...'
// Also updates currentBuildFile
- (NSString *)parseCompilerLine:(NSString *)lineString
{
  NSArray  *lineComponents = [self componentsOfLine:lineString];
  NSString *outputString = nil;

  if ([lineComponents containsObject:@"-c"])
  {
    [currentBuildFile setString:[lineComponents objectAtIndex:1]];
    outputString = [NSString
                    stringWithFormat:@" Compiling %@...\n", currentBuildFile];
  }
  else if ([lineComponents containsObject:@"-rdynamic"])
  {
    outputString = [NSString
                    stringWithFormat:@" Linking %@...\n",
                    [lineComponents objectAtIndex:[lineComponents indexOfObject:@"-o"]+1]];
  }

  return outputString;
}
// --- Parsing utilities end

// Log output
- (void)logBuildString:(NSString *)string
               newLine:(BOOL)newLine
{
  NSString *logString = [self parseBuildLine:string];

  if (!logString)
  {
    return;
  }

  [self appendToLog:newLine ? [logString stringByAppendingString:@"\n"]
                             : logString];
}

/* Follows the output while its end is in view, as Xcode does; a log
 * scrolled up to read stays where it is. */
- (void)appendToLog:(NSString *)string
{
  NSRect visible = [[logOutput enclosingScrollView] documentVisibleRect];
  BOOL   atEnd = NSMaxY(visible) >= NSHeight([logOutput frame]) - 16;

  [logOutput replaceCharactersInRange:
   NSMakeRange([[logOutput string] length], 0) withString:string];
  if (atEnd)
  {
    [logOutput scrollRangeToVisible:NSMakeRange([[logOutput string] length], 0)];
  }
  [logOutput setNeedsDisplay:YES];
}

// Standard out is parsed for detection of directory, file, etc.
// Gets complete line (ended with '\n') as argument
- (NSString *)parseBuildLine:(NSString *)string
{
  NSArray  *components = [self componentsOfLine:string];
  NSString *parsedString = nil;

  if (!components)
  {
    return nil;
  }

  if ([self line:string startsWithString:@"gmake"] ||
      [self line:string startsWithString:@"make"])
  {// Do current path detection
    [self parseMakeLine:string];
  }
  else if ([self line:string startsWithString:@"gcc"] ||
           [self line:string startsWithString:@"egcc"] ||
           [self line:string startsWithString:@"clang"])
  {// Parse compiler output
    parsedString = [self parseCompilerLine:string];
  }
  else if ([self line:string startsWithString:@"Making"] ||
           [self line:string startsWithString:@"==="])
  {// It's a gnustep-make and self output
    parsedString = string;
  }

  if (parsedString && ![self line:parsedString startsWithString:@"==="])
  {
    [[project projectWindow] updateStatusLineWithText:parsedString];
  }

  if (verboseBuilding)
  {
    return string;
  }
  else
  {
    return parsedString;
  }
}

@end

@implementation PCProjectBuilder (ErrorLogging)

// Entry point for error logging
- (void)logErrorString:(NSString *)string
{
  NSArray *items;

  items = [self parseErrorLine:string];
  if (items)
  {
    [errorArray addObjectsFromArray:items];
    DESTROY(issuesByFile);
    if (issueUpdateTimer == nil)
    {
      // The timer is invalidated on teardown. Under manual reference counting
      // this capture lets the project release its builder while an update is pending.
      __block PCProjectBuilder *builder = self;
      issueUpdateTimer = [[NSTimer scheduledTimerWithTimeInterval:0.2 repeats:NO block:^(NSTimer *timer) {
        [builder _postIssueUpdate];
      }] retain];
    }
  }
}

// Used for warning or error message retrieval
- (NSString *)lineTail:(NSString*)line afterString:(NSString*)string
{
  NSRange substrRange;

  substrRange = [line rangeOfString:string];
  /*  NSLog(@"In function ':%i:%i",
   substrRange.location, substrRange.length);*/
  substrRange.location += substrRange.length;
  substrRange.length = [line length] - (substrRange.location);
  /*  NSLog(@"In function ':%i:%i",
   substrRange.location, substrRange.length);*/

  return [line substringWithRange:substrRange];
}

- (NSArray *)parseErrorLine:(NSString *)string
{
  NSArray             *components = [string componentsSeparatedByString:@":"];
  NSString            *file = @"";
  NSString            *includedFile = @"";
  NSString            *position = @"{x=0; y=0}";
  NSString            *type = @"";
  NSString            *message = @"";
  NSMutableArray      *items = [NSMutableArray arrayWithCapacity:1];
  NSMutableDictionary *errorItem;
  NSString            *indentString = @"\t";
  NSString            *lastFile = @"";
  NSString            *lastIncludedFile = @"";

  NSAttributedString  *attributedString;
  NSMutableDictionary *attributes = [NSMutableDictionary new];
  NSFont              *font = [NSFont boldSystemFontOfSize:12.0];

  /* A compiler or linker diagnostic can begin with a Windows drive path. */
  if ([components count] > 1 && [[components objectAtIndex:0] length] == 1
      && [[NSCharacterSet letterCharacterSet] characterIsMember:[[components objectAtIndex:0] characterAtIndex:0]]
      && ([[components objectAtIndex:1] hasPrefix:@"/"] || [[components objectAtIndex:1] hasPrefix:@"\\"]))
  {
    NSMutableArray *driveComponents = [NSMutableArray arrayWithObject:
      [NSString stringWithFormat:@"%@:%@", [components objectAtIndex:0], [components objectAtIndex:1]]];
    [driveComponents addObjectsFromArray:[components subarrayWithRange:NSMakeRange(2, [components count] - 2)]];
    components = driveComponents;
  }

  [attributes setObject:font forKey:NSFontAttributeName];
  [attributes setObject:[NSNumber numberWithInt:NSUnderlineStyleSingle]
                 forKey:NSUnderlineStyleAttributeName];

  lastEL = currentEL;
  //  NSLog(@"error string: %@", string);
  /*  if (lastEL == ELFile) NSLog(@"+++ELFile");
   if (lastEL == ELFunction) NSLog(@"+++ELFunction");
   if (lastEL == ELIncluded) NSLog(@"+++ELIncluded");
   if (lastEL == ELError) NSLog(@"+++ELError");
   if (lastEL == ELNone) NSLog(@"+++ELNone");*/
  //NSLog(@"components: %lu, %@", (unsigned long)[components count], components);
  if ([errorArray count] > 0)
  {
    lastFile = [[errorArray lastObject] objectForKey:@"File"];
    lastIncludedFile = [[errorArray lastObject] objectForKey:@"IncludedFile"];
  }

  if ([string rangeOfString:@"In file included from "].location != NSNotFound)
  {
    currentEL = ELIncluded;
    return nil;
  }
  else if ([string rangeOfString:@"In function '"].location != NSNotFound)
  {
    currentEL = ELFunction;
    return nil;
  }
  else if ([string rangeOfString:@" At top level:"].location != NSNotFound)
  {
    currentEL = ELFile;
    return nil;
  }
  else if ([components count] > 3)
  {
    NSUInteger typeIndex;
    NSString   *substr;

    // file and includedFile
    file = currentBuildPath == nil ? @"" : [currentBuildPath
            stringByAppendingPathComponent:currentBuildFile];
    {
      /* The compiler names the file at the start of the message; use it
       * when it exists, as with builds that don't print "Compiling file". */
      NSString *name = [components objectAtIndex:0];
      NSString *reported = IssueFile(name, currentBuildPath);

      if ([[NSFileManager defaultManager] fileExistsAtPath:reported])
      {
        file = reported;
      }
      else if ([name hasPrefix:@"<"] && [name hasSuffix:@">"])
      {
        /* A compiler's made-up source, such as <module-includes> or
         * <command line>, isn't the file being compiled. */
        file = name;
      }
    }
    if (lastEL == ELIncluded
        || [[components objectAtIndex:0] isEqualToString:lastIncludedFile])
    {// first message after "In file included from"
     //	  NSLog(@"Inlcuded File: %@", file);
      includedFile = [components objectAtIndex:0];
      file = IssueFile(includedFile, currentBuildPath);
      currentEL = ELIncludedError;
    }
    else
    {
      currentEL = ELError;
    }

    // type
    typeIndex = NSNotFound;
    if ((typeIndex = [components indexOfObject:@" warning"]) != NSNotFound)
    {
      type = [components objectAtIndex:typeIndex];
      warningsCount++;
    }
    else if ((typeIndex = [components indexOfObject:@" note"]) != NSNotFound) // generated by clang
    {
      type = [components objectAtIndex:typeIndex];
    }
    else if ((typeIndex = [components indexOfObject:@" error"]) != NSNotFound)
    {
      type = [components objectAtIndex:typeIndex];
      errorsCount++;
    }
    else if ((typeIndex = [components indexOfObject:@" fatal error"]) != NSNotFound)
    {
      type = [components objectAtIndex:typeIndex];
      errorsCount++;
    }

    //     NSLog(@"typeIndex: %u", (unsigned int)typeIndex);
    // position
    if (typeIndex == 2) // :line:
    {
      int      lInt = [[components objectAtIndex:1] intValue];
      NSNumber *lNumber = [NSNumber numberWithInt:lInt];

      //          NSLog(@"type 2, parsed l: %i", lInt);
      position = [NSString stringWithFormat:@"{x=%i; y=0}",
                  [lNumber intValue]];
    }
    else if (typeIndex == 3) // :line:column:
    {
      int      lInt = [[components objectAtIndex:1] intValue];
      int      cInt = [[components objectAtIndex:2] intValue];
      NSNumber *lNumber = [NSNumber numberWithInt:lInt];
      NSNumber *cNumber = [NSNumber numberWithInt:cInt];

      //          NSLog(@"type 3, parsed l,c: %i, %i", lInt, cInt);
      position = [NSString stringWithFormat:@"{x=%i; y=%i}",
                  [lNumber intValue], [cNumber intValue]];
    }
    // message
    substr = [NSString stringWithFormat:@"%@:", type];
    message = [self lineTail:string afterString:substr];
  }
  else
  {
    return nil;
  }

  // Insert indentation
  if (currentEL == ELError)
  {
    if (lastEL == ELFunction)
    {
      indentString = @"\t\t";
    }
    else if (lastEL == ELError)
    {
      indentString = [NSString stringWithString:lastIndentString];
    }
  }
  else if (currentEL == ELIncluded)
  {
    indentString = @"";
  }
  /*  else if (currentEL == ELIncludedError)
   {
   indentString = @"\t\t";
   }*/

  message = [NSString stringWithFormat:@"%@%@", indentString, message];
  lastIndentString = [indentString copy];

  // Create array items
  if ((lastEL == ELNone || ![file isEqualToString:lastFile])
      && [includedFile isEqualToString:@""])
  {
    //      NSLog(@"lastEL == ELNone (%@)", includedFile);
    //      NSLog(@"File: %@ != %@", file, lastFile);
    errorItem = [NSMutableDictionary dictionaryWithCapacity:1];
    [errorItem setObject:@"" forKey:@"ErrorImage"];
    [errorItem setObject:[file copy] forKey:@"File"];
    [errorItem setObject:[includedFile copy] forKey:@"IncludedFile"];
    [errorItem setObject:@"" forKey:@"Position"];
    [errorItem setObject:@"" forKey:@"Type"];

    attributedString = [[NSAttributedString alloc]
                        initWithString:[file lastPathComponent]
                        attributes:attributes];
    [errorItem setObject:[attributedString copy] forKey:@"Error"];
    [attributedString release];

    [items addObject:errorItem];
  }

  if ((lastEL == ELIncluded || currentEL == ELIncludedError)
      && ![includedFile isEqualToString:lastIncludedFile])
  {
    NSString *incMessage = [NSString stringWithFormat:@"%@", includedFile];

    //      NSLog(@"Included: %@ != %@", includedFile, lastIncludedFile);
    errorItem = [NSMutableDictionary dictionaryWithCapacity:1];
    [errorItem setObject:@"" forKey:@"ErrorImage"];
    [errorItem setObject:[file copy] forKey:@"File"];
    [errorItem setObject:[includedFile copy] forKey:@"IncludedFile"];
    [errorItem setObject:@"" forKey:@"Position"];
    [errorItem setObject:@"" forKey:@"Type"];

    attributedString = [[NSAttributedString alloc] initWithString:incMessage
                                                       attributes:attributes];
    [errorItem setObject:[attributedString copy] forKey:@"Error"];
    [attributedString release];

    [items addObject:errorItem];
  }

  errorItem = [NSMutableDictionary dictionaryWithCapacity:1];
  [errorItem setObject:@"" forKey:@"ErrorImage"];
  [errorItem setObject:[file copy] forKey:@"File"];
  [errorItem setObject:[includedFile copy] forKey:@"IncludedFile"];
  [errorItem setObject:[position copy] forKey:@"Position"];
  [errorItem setObject:[type copy] forKey:@"Type"];
  [errorItem setObject:[message copy] forKey:@"Error"];

  //  NSLog(@"Parsed message:%@ (%@)", message, includedFile);

  [items addObject:errorItem];

  return items;
}

@end
