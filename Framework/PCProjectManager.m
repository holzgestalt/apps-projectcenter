/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2021 Free Software Foundation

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

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCLogController.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import <ProjectCenter/PCBundleManager.h>
#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCFileCreator.h>
#import <ProjectCenter/PCEditorManager.h>
#import <ProjectCenter/PCProjectManager.h>

#import <ProjectCenter/PCProject.h>
#import "PCXcodeProject.h"
#import <ProjectCenter/PCProjectWindow.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCProjectInspector.h>
#import <ProjectCenter/PCProjectEditor.h>
#import <ProjectCenter/PCProjectBuilderPanel.h>
#import <ProjectCenter/PCProjectLauncherPanel.h>
#import <ProjectCenter/PCProjectLoadedFilesPanel.h>

#import "Protocols/ProjectType.h"
#import "Protocols/CodeEditor.h"

#import "Modules/Preferences/Saving/PCSavingPrefs.h"
#import "Modules/Preferences/Misc/PCMiscPrefs.h"

NSString *PCActiveProjectDidChangeNotification = @"PCActiveProjectDidChange";

static NSString *
PCAbsoluteStandardizedPath(NSString *path)
{
  if (path == nil)
  {
    return nil;
  }

  path = [path stringByExpandingTildeInPath];
  if (![path isAbsolutePath])
  {
    path = [[[NSFileManager defaultManager] currentDirectoryPath]
            stringByAppendingPathComponent:path];
  }

  return [path stringByStandardizingPath];
}

static NSString *
PCProjectRootPathForRecentPath(NSString *path)
{
  path = PCAbsoluteStandardizedPath(path);
  if (path == nil)
  {
    return nil;
  }

  if ([[path lastPathComponent] isEqualToString:@"PC.project"])
  {
    path = [path stringByDeletingLastPathComponent];
  }

  if ([[path pathExtension] isEqualToString:@"pcproj"])
  {
    path = [path stringByDeletingLastPathComponent];
  }

  return path;
}

static void
PCNoteRecentProjectPath(NSString *projectPath)
{
  NSDocumentController *controller;
  NSMutableArray       *recentURLs;
  NSString             *canonicalPath;
  NSEnumerator         *enumerator;
  NSURL                *url;

  canonicalPath = PCProjectRootPathForRecentPath(projectPath);
  if (canonicalPath == nil)
  {
    return;
  }

  controller = [NSDocumentController sharedDocumentController];
  recentURLs = (NSMutableArray *)[controller recentDocumentURLs];
  enumerator = [[NSArray arrayWithArray:recentURLs] objectEnumerator];
  while ((url = [enumerator nextObject]) != nil)
  {
    if ([url isFileURL]
        && [PCProjectRootPathForRecentPath([url path]) isEqualToString:canonicalPath])
    {
      [recentURLs removeObject:url];
    }
  }

  [controller noteNewRecentDocumentURL:[NSURL fileURLWithPath:canonicalPath]];
}

@implementation PCProjectManager

+ (void)initialize
{
  /* One window like Xcode: build and run output open below the editor
   * unless the user chooses separate panels in the preferences. */
  [[NSUserDefaults standardUserDefaults] registerDefaults:
   [NSDictionary dictionaryWithObject:@"NO" forKey:@"UseTearOffWindows"]];
}

// ============================================================================
// ==== Intialization & deallocation
// ============================================================================

- (id)init
{
  if ((self = [super init]))
  {
    buildPanel = nil;
    launchPanel = nil;
    loadedFilesPanel = nil;
    findPanel = nil;

    // Prepare bundles
    bundleManager = [[PCBundleManager alloc] init];
    projectTypes = [self loadProjectTypesInfo];

    loadedProjects = [[NSMutableDictionary alloc] init];

    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(resetSaveTimer:)
     name:PCSavePeriodDidChangeNotification
     object:nil];

    // Files that other applications change are reloaded: at once when the
    // user comes back, and while ProjectCenter is only visible
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(reloadChangedFiles:)
     name:NSApplicationDidBecomeActiveNotification
     object:nil];
    reloadTimer = [NSTimer
                   scheduledTimerWithTimeInterval:1.0
                   target:self
                   selector:@selector(reloadChangedFiles:)
                   userInfo:nil
                   repeats:YES];

    fileManager = [[PCFileManager alloc] initWithProjectManager:self];
  }

  return self;
}

- (BOOL)close
{
  if ([self closeAllProjects] == NO)
  {
    return NO;
  }

  if ((editorManager != nil) && ([editorManager closeAllEditors] == NO))
  {
    return NO;
  }

  return YES;
}

- (void)dealloc
{
#ifdef DEBUG
  NSLog (@"PCProjectManager: dealloc");
#endif

  [[NSNotificationCenter defaultCenter] removeObserver:self];

  if ([saveTimer isValid])
  {
    [saveTimer invalidate];
  }
  [reloadTimer invalidate];

  RELEASE(loadedProjects);
  RELEASE(fileManager);

  RELEASE(bundleManager);
  RELEASE(projectTypes);
  RELEASE(projectTypeAccessaryView);
  RELEASE(fileTypeAccessaryView);

  TEST_RELEASE(editorManager);

  TEST_RELEASE(projectInspector);
  TEST_RELEASE(loadedFilesPanel);
  TEST_RELEASE(buildPanel);
  TEST_RELEASE(launchPanel);

  [super dealloc];
}

- (void)setDelegate:(id)aDelegate
{
  delegate = aDelegate;
}

- (id)delegate
{
  return delegate;
}

- (void)setPrefController:(id)aController
{
  prefController = aController;
}

- (id <PCPreferences>)prefController
{
  return prefController;
}

- (void)createProjectTypeAccessaryView
{
  NSRect fr = NSMakeRect(20,30,160,20);

  if (projectTypeAccessaryView != nil)
  {
    return;
  }

  // For "Open Project" and "New Project" panels
  projectTypePopup = [[NSPopUpButton alloc] initWithFrame:fr pullsDown:NO];
  [projectTypePopup setRefusesFirstResponder:YES];
  [projectTypePopup setAutoenablesItems:NO];
  [projectTypePopup addItemsWithTitles:
   [[projectTypes allKeys]
    sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]];
  [projectTypePopup sizeToFit];
  [projectTypeAccessaryView sizeToFit];
  [projectTypePopup selectItemAtIndex:0];

  projectTypeAccessaryView = [[NSBox alloc] init];
  [projectTypeAccessaryView setTitle:@"Project Types"];
  [projectTypeAccessaryView setTitlePosition:NSAtTop];
  [projectTypeAccessaryView addSubview:projectTypePopup];
  [projectTypeAccessaryView sizeToFit];
  [projectTypeAccessaryView setAutoresizingMask:NSViewMinXMargin
   | NSViewMaxXMargin];
  RELEASE(projectTypePopup);
}

- (NSMutableDictionary *)loadProjectTypesInfo
{
  NSDictionary *bundlesInfo;
  NSEnumerator *enumerator;
  NSArray      *bundlePaths;
  NSString     *key;
  NSDictionary *infoTable;
  NSString     *projectTypeName;
  NSString     *projectClassName;

  if (projectTypes == nil)
  {
    projectTypes = [[NSMutableDictionary alloc] init];
    bundlesInfo = [bundleManager infoForBundlesType:@"project"];

    bundlePaths = [bundlesInfo allKeys];
    enumerator = [bundlePaths objectEnumerator];

    while ((key = [enumerator nextObject]))
    {
      infoTable = [bundlesInfo objectForKey:key];
      projectTypeName = [infoTable objectForKey:@"Name"];
      projectClassName = [infoTable objectForKey:@"PrincipalClassName"];
      if ([projectTypeName length] == 0 || [projectClassName length] == 0)
      {
        PCLogInfo(self, @"Ignoring invalid project bundle info at %@", key);
        continue;
      }
      [projectTypes setObject:projectClassName forKey:projectTypeName];
    }
  }

  return projectTypes;
}

// ============================================================================
// ==== Timer handling
// ============================================================================

- (BOOL)startSaveTimer
{
  NSTimeInterval interval;

  interval = [[prefController stringForKey:AutoSavePeriod] intValue];

  if (interval > 0 && saveTimer == nil)
  {
    saveTimer = [NSTimer
                 scheduledTimerWithTimeInterval:interval
                 target:self
                 selector:@selector(saveAllProjects)
                 userInfo:nil
                 repeats:YES];
    return YES;
  }
  return NO;
}

- (BOOL)resetSaveTimer:(NSNotification *)notif
{
  [self stopSaveTimer];

  return [self startSaveTimer];
}

- (BOOL)stopSaveTimer
{
  if (saveTimer && [saveTimer isValid])
  {
    [saveTimer invalidate];
    saveTimer = nil;

    return YES;
  }
  return NO;
}

- (void)reloadChangedFiles:(id)sender
{
  [editorManager reloadChangedFiles];
  for (PCProject *project in [loadedProjects allValues])
  {
    [[project projectEditor] reloadChangedFiles];
  }
}

// ============================================================================
// ==== Accessory methods
// ============================================================================

- (PCBundleManager *)bundleManager
{
  return bundleManager;
}

- (PCFileManager *)fileManager
{
  return fileManager;
}

- (PCEditorManager *)editorManager
{
  if (!editorManager)
  {
    // For non project editors
    editorManager = [[PCEditorManager alloc] init];
    [editorManager setProjectManager:self];
  }

  return editorManager;
}

- (PCProjectInspector *)projectInspector
{
  if (!projectInspector)
  {
    projectInspector =
    [[PCProjectInspector alloc] initWithProjectManager:self];
  }

  return projectInspector;
}

- (NSPanel *)inspectorPanel
{
  return [[self projectInspector] panel];
}

- (void)showProjectInspector:(id)sender
{
  [[[self projectInspector] panel] makeKeyAndOrderFront:self];
}

- (NSPanel *)loadedFilesPanel
{
  if (!loadedFilesPanel && [prefController boolForKey:UseTearOffWindows])
  {
    loadedFilesPanel =
    [[PCProjectLoadedFilesPanel alloc] initWithProjectManager:self];
  }

  return loadedFilesPanel;
}

- (void)showProjectLoadedFiles:(id)sender
{
  if ([prefController boolForKey:UseTearOffWindows])
  {
    [[self loadedFilesPanel] orderFront:nil];
  }
}

- (NSPanel *)buildPanel
{
  if (!buildPanel && [prefController boolForKey:UseTearOffWindows])
  {
    buildPanel = [[PCProjectBuilderPanel alloc] initWithProjectManager:self];
  }

  return buildPanel;
}

- (NSPanel *)launchPanel
{
  if (!launchPanel && [prefController boolForKey:UseTearOffWindows])
  {
    launchPanel = [[PCProjectLauncherPanel alloc] initWithProjectManager:self];
  }

  return launchPanel;
}

- (NSPanel *)projectFinderPanel
{
  return findPanel;
}

// ============================================================================
// ==== Project management
// ============================================================================

- (NSMutableDictionary *)loadedProjects
{
  return loadedProjects;
}

- (PCProject *)activeProject
{
  return activeProject;
}

- (PCProject *)rootActiveProject
{
  PCProject *rootProject = nil;

  if (!activeProject)
  {
    return nil;
  }

  rootProject = activeProject;
  while ([rootProject isSubproject] == YES)
  {
    rootProject = [rootProject superProject];
  }

  return rootProject;
}

- (void)setActiveProject:(PCProject *)aProject
{
  if (aProject != activeProject)
  {
    activeProject = aProject;

    [[NSNotificationCenter defaultCenter]
     postNotificationName:PCActiveProjectDidChangeNotification
     object:activeProject];
  }
}

- (void)saveAllProjectsIfNeeded
{
  //  PCLogInfo(self, @"saveAllProjectsIfNeeded");

  // If this method was called not by NSTimer, check if we should save projects
  if ([prefController boolForKey:SaveOnQuit])
  {
    [self saveAllProjects];
  }
}

- (BOOL)saveAllProjects
{
  NSEnumerator *enumerator = [loadedProjects keyEnumerator];
  NSString     *key;
  PCProject    *project;

  while ((key = [enumerator nextObject]))
  {
    project = [loadedProjects objectForKey:key];

    if ([project save] == NO)
    {
      return NO;
    }
  }

  return YES;
}

// ============================================================================
// ==== Project actions
// ============================================================================


- (PCProject *)convertLegacyProject:(NSMutableDictionary *)pDict
                             atPath:(NSString *)aPath
{
  NSString               *pPath = nil;
  NSString               *projectClassName = nil;
  NSString               *projectTypeName = nil;
  NSString               *_projectPath = nil;
  NSFileManager          *fm = [NSFileManager defaultManager];
  NSString               *_resPath = nil;
  NSArray                *_fromDirArray = nil;
  NSString               *_fromDirPath = nil;
  NSString               *_file = nil;
  NSString               *_2file = nil;
  NSString               *_resFile = nil;
  unsigned               i = 0;
  PCProject              *project = nil;
  NSMutableArray         *otherResArray = nil;
  NSString               *plistFile = nil;

  projectClassName = [pDict objectForKey:PCProjectBuilderClass];
  if (projectClassName == nil)
  {
    // Project created by 0.4 release or later
    return nil;
  }

  PCLogInfo(self, @"Converting legacy project");

  // Gorm project type doesn't exists anymore
  if ([projectClassName isEqualToString:@"PCGormProj"] ||
      [projectClassName isEqualToString:@"PCAppProj"])
  {
    projectTypeName = @"Application";
    projectClassName = [projectTypes objectForKey:projectTypeName];
  }

  if ([projectClassName length] == 0)
  {
    PCRunAlert(@"Open Project",
                    @"Project type for '%@' is not supported!\n"
                    @"Report the bug, please!",
                    @"OK", nil, nil,
                    [pDict objectForKey:PCProjectName]);
    return nil;
  }

  // Handling directory layout
  _projectPath = [aPath stringByDeletingLastPathComponent];
  _resPath = [_projectPath stringByAppendingPathComponent:@"Resources"];
  [fm createDirectoryAtPath:_resPath withIntermediateDirectories:NO attributes:nil error:NULL];

  // Documents
  _fromDirPath = [_projectPath stringByAppendingPathComponent:@"Documentation"];
  _fromDirArray = [pDict objectForKey:PCDocuFiles];
  for (i = 0; i < [_fromDirArray count]; i++)
  {
    _resFile = [_fromDirArray objectAtIndex:i];
    _file = [_fromDirPath stringByAppendingPathComponent:_resFile];
    _2file = [_resPath stringByAppendingPathComponent:_resFile];
    [fm moveItemAtPath:_file toPath:_2file error:NULL];
  }
  [fm removeItemAtPath:_fromDirPath error:NULL];

  // Images
  _fromDirPath = [_projectPath stringByAppendingPathComponent:@"Images"];
  _fromDirArray = [pDict objectForKey:PCImages];
  for (i = 0; i < [_fromDirArray count]; i++)
  {
    _resFile = [_fromDirArray objectAtIndex:i];
    _file = [_fromDirPath stringByAppendingPathComponent:_resFile];
    _2file = [_resPath stringByAppendingPathComponent:_resFile];
    [fm moveItemAtPath:_file toPath:_2file error:NULL];
  }
  [fm removeItemAtPath:_fromDirPath error:NULL];

  // Interfaces
  _fromDirArray = [pDict objectForKey:PCInterfaces];
  for (i = 0; i < [_fromDirArray count]; i++)
  {
    _resFile = [_fromDirArray objectAtIndex:i];
    _file = [_projectPath stringByAppendingPathComponent:_resFile];
    _2file = [_resPath stringByAppendingPathComponent:_resFile];
    [fm moveItemAtPath:_file toPath:_2file error:NULL];
  }

  // Other resources
  otherResArray = [NSMutableArray
                   arrayWithArray:[pDict objectForKey:PCOtherResources]];
  plistFile = [NSString stringWithFormat:@"%@Info.plist",
               [pDict objectForKey:PCProjectName]];
  for (i = 0; i < [otherResArray count]; i++)
  {
    _resFile = [otherResArray objectAtIndex:i];
    _file = [_projectPath stringByAppendingPathComponent:_resFile];
    if ([_resFile isEqualToString:plistFile])
    {
      _2file =
      [_resPath stringByAppendingPathComponent:@"Info-gnustep.plist"];
      [otherResArray replaceObjectAtIndex:i
                               withObject:@"Info-gnustep.plist"];
      [pDict setObject:otherResArray forKey:PCOtherResources];
    }
    else
    {
      _2file = [_resPath stringByAppendingPathComponent:_resFile];
    }
    [fm moveItemAtPath:_file toPath:_2file error:NULL];
  }

  /* remove non meaningful keys */
  [pDict removeObjectForKey: PCWindows];
  [pDict removeObjectForKey: PCLastEditing];

  // GNUmakefiles will be generated in [PCProject initWithProjectDictionary:]

  // Remove obsolete records from project dictionary and write to PC.project
  pPath = [[aPath stringByDeletingLastPathComponent]
           stringByAppendingPathComponent:@"PC.project"];

  project = [bundleManager objectForClassName:projectClassName
                                   bundleType:@"project"
                                     protocol:@protocol(ProjectType)];

  projectTypeName = [project projectTypeName];
  [pDict setObject:projectTypeName forKey:PCProjectType];
  [pDict removeObjectForKey:PCProjectBuilderClass];
  [pDict removeObjectForKey:PCPrincipalClass];

  if ([pDict writeToFile:pPath atomically:YES] == YES)
  {
    //      [[NSFileManager defaultManager] removeItemAtPath:aPath error:NULL];
  }

  return project;
}

// aPath is path to a project file PC.project or project bundle *.pcproj.
// Also it can be project directory where one of the above resides.
- (PCProject *)openProjectAt:(NSString *)aPath makeActive: (BOOL)flag
{
  NSString     *projectPath = nil;
  NSString     *projectFileType = nil;
  PCProject    *project = nil;
  NSString     *projectPathToOpen = nil;

  aPath = PCAbsoluteStandardizedPath(aPath);
  if (aPath == nil)
  {
    return nil;
  }

  if ([[aPath lastPathComponent] isEqual:@"project.pbxproj"])
    aPath = [aPath stringByDeletingLastPathComponent];

  // Check project path for invalid characters
  if ([aPath rangeOfString: @" "].location != NSNotFound ||
      [aPath rangeOfString: @"\t"].location != NSNotFound ||
      [aPath rangeOfString: @"\r"].location != NSNotFound ||
      [aPath rangeOfString: @"\n"].location != NSNotFound)
  {
    if (PCRunAlert
        (@"Open Project",
         @"Project path contains whitespaces.\n"
         @"GNUstep's build environment currently "
         @"can't handle that reliably.\n"
         @"Do you want to open a project anyway?\n",
         @"Open", @"Don't open", nil) != NSAlertFirstButtonReturn)
    {
      return nil;
    }
  }

  projectFileType = [[aPath lastPathComponent] pathExtension];
  if ([projectFileType isEqualToString:@"xcodeproj"] ||
      [projectFileType isEqualToString:@"pcproj"] ||
      [projectFileType isEqualToString:@"project"])
  {
    projectPath = [aPath stringByDeletingLastPathComponent];
    if ([projectFileType isEqualToString:@"project"] &&
        [[projectPath pathExtension] isEqualToString:@"pcproj"])
    {
      projectPath = [projectPath stringByDeletingLastPathComponent];
    }
  }
  else
  {
    projectPath = aPath;
  }

  NSString *loadedKey = [projectFileType isEqual:@"xcodeproj"] ? aPath : projectPath;
  if ((project = [loadedProjects objectForKey:loadedKey])== nil)
  {
    NSMutableDictionary *projectFile = nil;
    NSString            *projectTypeName = nil;
    NSString            *projectClassName = nil;
    BOOL                isDir = NO;
    BOOL                exists = NO;
    NSArray             *tempList;

    exists = [[NSFileManager defaultManager] fileExistsAtPath:aPath
                                                  isDirectory:&isDir];
    if (!exists)
    {
      return nil;
    }

    projectPathToOpen = aPath;
    if ([projectFileType isEqual:@"xcodeproj"])
    {
      NSString *error = nil;
      projectFile = [[[PCXcodeProject projectAtPath:aPath error:&error] mutableCopy] autorelease];
      if (!projectFile)
      {
        PCRunAlert(@"Open Xcode Project", @"%@", @"OK", nil, nil, error);
        return nil;
      }
    }
    else if (isDir)
    {
      NSString *pcProject = [aPath stringByAppendingPathComponent:@"PC.project"];
      BOOL     pcProjectIsDir = NO;

      if ([projectFileType isEqualToString:@"pcproj"] == NO
          && !([[NSFileManager defaultManager] fileExistsAtPath:pcProject
                                                    isDirectory:&pcProjectIsDir]
               && !pcProjectIsDir))
      {
        tempList = [fileManager filesWithExtension:@"pcproj"
                                            atPath:aPath
                                       includeDirs:YES];
        if ([tempList count] > 0)
        {
          aPath = [tempList objectAtIndex:0];
          projectFileType = [[aPath lastPathComponent] pathExtension];
        }
      }
      projectPathToOpen = aPath;
      aPath = [aPath stringByAppendingPathComponent:@"PC.project"];
      projectFile = [NSMutableDictionary dictionaryWithContentsOfFile:aPath];
    }
    else if ([projectFileType isEqualToString:@"project"])
    {
      projectPathToOpen = aPath;
      if ([[[aPath stringByDeletingLastPathComponent] pathExtension]
           isEqualToString:@"pcproj"])
      {
        projectPathToOpen = [aPath stringByDeletingLastPathComponent];
      }
      projectFile = [NSMutableDictionary dictionaryWithContentsOfFile:aPath];
    }
    else
    { //TODO: Remove support of 0.3.x projects
      projectPathToOpen = aPath;
      projectFile = [NSMutableDictionary dictionaryWithContentsOfFile:aPath];
      if (projectFile != nil)
      {
        // For compatibility with 0.3.x projects
        project = [self convertLegacyProject:projectFile atPath:aPath];
      }
    }

    if (projectFile == nil)
      return nil;

    if (project)
    {// Project was converted and created PC*Project with alloc&init
      aPath = [[aPath stringByDeletingLastPathComponent]
               stringByAppendingPathComponent:@"PC.project"];
      projectPathToOpen = aPath;
    }
    else
    {// No conversion were taken
      projectTypeName = [projectFile objectForKey:PCProjectType];
      projectClassName = [projectTypes objectForKey:projectTypeName];
      if ([projectTypeName length] == 0)
      {
        PCRunAlert(@"Open Project",
                        @"Project file '%@' has no project type.",
                        @"OK", nil, nil, aPath);
        return nil;
      }
      if ([projectClassName length] == 0)
      {
        PCRunAlert(@"Open Project",
                        @"Project type '%@' is not supported!\n"
                        @"Report the bug, please!",
                        @"OK", nil, nil, projectTypeName);
        return nil;
      }

      project = [bundleManager objectForClassName:projectClassName
                                       bundleType:@"project"
                                         protocol:@protocol(ProjectType)];
    }

    if (!projectPathToOpen)
    {
      projectPathToOpen = aPath;
    }

    if (!project || ![project openWithWrapperAt:projectPathToOpen])
    {
      PCRunAlert(@"Open Project",
                      @"Unable to open project '%@'.\nReport bug, please!",
                      @"OK",nil,nil,projectPathToOpen);
      return nil;
    }

    PCLogStatus(self, @"Project %@ loaded as %@",
                [project projectName], [project projectTypeName]);

    // Started only if there's not save timer yet
    [self startSaveTimer];
    [project validateProjectDict];

    NSString *sourcePath = [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"];
    [loadedProjects setObject:project forKey:(sourcePath ?: [project projectPath])];
    PCNoteRecentProjectPath(sourcePath ?: [project projectPath]);
    PCLogStatus(self, @"Saved opened Document as %@", [project projectPath]);

    if (flag)
    {
      NSDictionary *wap = nil;
      [project setProjectManager:self];

      // Windows and panels
      wap = [projectFile objectForKey:PCWindows];
      if (![wap isKindOfClass:[NSDictionary class]])
      {
        wap = nil;
      }
      if ([[wap allKeys] containsObject:@"ProjectBuild"])
      {
        [[project projectWindow] showProjectBuild:self];
      }
      if ([[wap allKeys] containsObject:@"ProjectLaunch"])
      {
        [[project projectWindow] showProjectLaunch:self];
      }
      if ([[wap allKeys] containsObject:@"LoadedFiles"])
      {
        [[project projectWindow] showProjectLoadedFiles:self];
      }
    }
  }
  else
  {
    PCLogStatus(self, @"Project %@ already Open", [project projectName]);
  }

  if (flag)
  {
    [self setActiveProject: project];
    [[project projectWindow] makeKeyAndOrderFront:self];
  }

  return project;
}

- (void)openProject
{
  NSArray       *files = nil;
  NSString      *filePath = nil;

  files = [fileManager filesOfTypes:@[[UTType typeWithFilenameExtension:@"pcproj"],
                                     [UTType typeWithFilenameExtension:@"project"],
                                     [UTType typeWithFilenameExtension:@"xcodeproj"]]
                          operation:PCOpenProjectOperation
                           multiple:NO
                              title:@"Open Project"
                            accView:nil];

  if ([files count] == 0)
  {
    return;
  }

  filePath = [files objectAtIndex:0];

  NSLog(@"PCPM: openProject: %@", filePath);

  if (filePath != nil)
  {
    [self openProjectAt:filePath makeActive:YES];
  }
}

- (PCProject *)createProjectOfType:(NSString *)projectType
                              path:(NSString *)aPath
{
  NSString               *className = [projectTypes objectForKey:projectType];
  PCProject<ProjectType> *projectCreator;
  PCProject              *project = nil;
  NSString               *subType = nil;

  if ((project = [loadedProjects objectForKey: [aPath stringByDeletingLastPathComponent]]) != nil)
  {
    [[project projectWindow] makeKeyAndOrderFront:self];
    return project;
  }

  if ([projectType isEqualToString:@"Application"])
    subType = PCProjectInterfaceGorm;

  projectCreator = [bundleManager objectForClassName:className
                                          bundleType:@"project"
                                            protocol:@protocol(ProjectType)];
  //  NSLog(@"%@ CLASS: %@", className, projectCreator);
  if (!projectCreator)
  {
    PCRunAlert(@"New Project",
                    @"Could not create project directory %@.\n"
                    @"No project creator. Report the bug, please!",
                    @"OK", nil, nil, aPath);
    return nil;
  }

  // Create project directory
  if (![[PCFileManager defaultManager] createDirectoriesIfNeededAtPath:aPath])
  {
    PCRunAlert(@"New Project",
                    @"Could not create project directory %@.\n"
                    @"Check permissions of the directory where you"
                    @" want to create a project",
                    @"OK", nil, nil, aPath);
    return nil;
  }

  // Create project
  if (!(project = [projectCreator createProjectAt:aPath withOption:subType]))
  {
    PCRunAlert(@"New Project",
                    @"Project %@ could not be created.\nReport bug, please!",
                    @"OK",nil,nil,[project projectName]);
    return nil;
  }

  [project setProjectManager:self];
  [self startSaveTimer];

  return project;
}

- (void)newProject: (id)sender
{
  NSArray   *files;
  NSString  *filePath;
  NSString  *projectType;
  PCProject *project;
  NSString  *projectPath;

  [self createProjectTypeAccessaryView];

  files = [fileManager filesOfTypes:nil
                          operation:PCSaveFileOperation
                           multiple:NO
                              title:@"New Project"
                            accView:projectTypeAccessaryView];
  filePath = [files objectAtIndex:0];

#ifdef WIN32
  filePath = [filePath stringByDeletingPathExtension];
#endif

  if (filePath != nil)
  {
    if ([filePath rangeOfString: @" "].location != NSNotFound ||
        [filePath rangeOfString: @"\t"].location != NSNotFound ||
        [filePath rangeOfString: @"\r"].location != NSNotFound ||
        [filePath rangeOfString: @"\n"].location != NSNotFound)
    {
      if (PCRunAlert
          (@"New Project",
           @"Are you sure you want to create a project with whitespace in it's path?\n"
           @"GNUstep's build environment currently can't handle that reliably.",
           @"OK", @"Cancel", nil) != NSAlertFirstButtonReturn)
      {
        return;
      }
    }

    projectType = [projectTypePopup titleOfSelectedItem];

    if (!(project = [self createProjectOfType:projectType path:filePath]))
    {
      // No need to open alert panel. Alert panel was already opened
      // in createProjectOfType:path: method.
      return;
    }

    projectPath = [project projectPath];
    PCNoteRecentProjectPath(projectPath);
    [loadedProjects setObject:project forKey:projectPath];
    [self setActiveProject:project];
    [[project projectWindow] orderFront:self];
  }
}

- (BOOL)saveProject
{
  PCProject *rootProject = [self rootActiveProject];

  if (!rootProject)
  {
    return NO;
  }

  //  PCLogInfo(self, @"save root project: %@", [rootProject projectName]);

  // Save PC.project and the makefiles!
  if ([rootProject save] == NO)
  {
    PCRunAlert(@"Save Project",
                    @"Couldn't save project %@!",
                    @"OK", nil, nil, [rootProject projectName]);
    return NO;
  }

  return YES;
}

- (BOOL)addProjectFiles
{
  PCProject      *project = [self rootActiveProject];
  NSString       *category = [[project projectBrowser] nameOfSelectedCategory];
  NSString       *categoryKey = [activeProject keyForCategory:category];
  NSMutableArray *files = nil;
  NSString       *file = nil;
  NSString       *projectFile = nil;

  files = [fileManager filesOfTypes:nil
                          operation:PCAddFileOperation
                           multiple:NO
                              title:nil
                            accView:nil];

  /*  PCLogInfo(self, @"[addProjectFiles] %@ to category: %@ of project %@",
   files, categoryKey, [activeProject projectName]);*/

  // Category may be changed
  category = [[project projectBrowser] nameOfSelectedCategory];
  categoryKey = [activeProject keyForCategory:category];

  // No files was selected
  if (!files)
  {
    return NO;
  }

  file = [[files objectAtIndex:0] lastPathComponent];
  projectFile = [activeProject projectFileFromFile:[files objectAtIndex:0]
                                            forKey:categoryKey];

  if (![projectFile isEqualToString:file])
  {
    [activeProject addFiles:files forKey:categoryKey notify:YES];
  }
  else
  {
    // Copy and add files
    [activeProject addAndCopyFiles:files forKey:categoryKey];
  }

  return YES;
}

- (BOOL)saveProjectFiles
{
  return [[activeProject projectEditor] saveAllFiles];
}

- (BOOL)removeProjectFiles
{
  PCProject      *project = [self rootActiveProject];
  NSArray        *files = [[project projectBrowser] selectedFiles];
  NSString       *category = [[project projectBrowser] nameOfSelectedCategory];
  NSString       *categoryKey = [project keyForCategory:category];
  NSString       *directory = [activeProject dirForCategoryKey:categoryKey];
  NSString       *removeString = nil;
  NSMutableArray *subprojs = [NSMutableArray array];
  unsigned       i;

  NSLog(@"Root active project '%@' category '%@'",
        [project projectName], category);

  // Determining target project
  if ([categoryKey isEqualToString:PCSubprojects])
  {
    if ([activeProject isSubproject])
    {
      project = [activeProject superProject];
      [self setActiveProject:project];
    }
    removeString = @"Remove subprojects...";
    directory = [project dirForCategoryKey:categoryKey];
  }
  else
  {
    removeString = @"Remove files...";
    project = activeProject;
  }

  /*  PCLogInfo(self, @"%@: %@ from %@", removeString, files, directory);
   PCLogInfo(self, @"[removeProjectFiles]:%@ KEY:%@",
   [activeProject projectName], categoryKey);*/

  if (files)
  {
    NSInteger ret;

    BOOL removingLibraries = [categoryKey isEqualToString:PCLibraries];
    if (removingLibraries)
    {
      ret = PCRunAlert(@"Remove File",
                            @"Remove libraries from Project?",
                            @"Remove",
                            @"Cancel",
                            nil);
    }
    else
    {
      ret = PCRunAlert(@"Remove File",
                            @"%@",
                            @"...from Project and Disk",
                            @"...from Project only",
                            @"Cancel", removeString);
    }

    if (ret == NSAlertFirstButtonReturn
        || (!removingLibraries && ret == NSAlertSecondButtonReturn))
    {
      BOOL flag = (ret == NSAlertFirstButtonReturn) ? YES : NO;

      // Remove from projectDict
      // If files localizable make them not localizable
      ret = [project removeFiles:files forKey:categoryKey notify:YES];

      // Remove files from disk
      if (flag && ret && !removingLibraries)
      {
        if ([categoryKey isEqualToString:PCSubprojects])
        {
          for (i = 0; i < [files count]; i++)
          {
            [subprojs addObject:
             [[files objectAtIndex:i]
              stringByAppendingPathExtension:@"subproj"]];
          }
          files = subprojs;
        }
        ret = [fileManager removeFiles:files
                         fromDirectory:directory
                     removeDirsIfEmpty:YES];
      }

      if (!ret)
      {
        PCRunAlert(@"Remove File",
                        @"Error removing files from project %@!",
                        @"OK", nil, nil, [activeProject projectName]);
        return NO;
      }
      else if (flag)
      {
        // Save project because we've removed file(s) from disk
        // TODO: Maybe fix it later? (add pending removal of files)
        [activeProject save];
      }
    }
    else
    {
      return NO;
    }
  } // files

  return YES;
}

- (void)closeProject:(PCProject *)aProject
{
  PCProject *currentProject = nil;

  NSString *sourcePath = [[aProject projectDict] objectForKey:@"XCODE_PROJECT_PATH"];
  currentProject = [loadedProjects objectForKey:(sourcePath ?: [aProject projectPath])];
  if (!currentProject)
  {
    return;
  }

  // Remove it from the loaded projects!
  [loadedProjects removeObjectForKey:(sourcePath ?: [aProject projectPath])];

  if ([loadedProjects count] == 0)
  {
    if (projectInspector)
    {
      [projectInspector close];
    }
    if (loadedFilesPanel && [loadedFilesPanel isVisible])
    {
      [loadedFilesPanel close];
    }
    if (buildPanel && [buildPanel isVisible])
    {
      [buildPanel close];
    }
    if (launchPanel && [launchPanel isVisible])
    {
      [launchPanel close];
    }
    [self setActiveProject:nil];
    [self stopSaveTimer];
  }
  else if (currentProject == [self activeProject])
  {
    [self setActiveProject:[[loadedProjects allValues] lastObject]];
  }

  RELEASE(currentProject);
}

- (void)closeProject
{
  if ([prefController boolForKey:SaveOnQuit])
  {
    [activeProject save];
  }

  [activeProject close:self];
}

- (BOOL)closeAllProjects
{
  PCProject      *project = nil;
  NSEnumerator   *enumerator = [[loadedProjects allValues] objectEnumerator];

  //  PCLogInfo(self, @"loaded %i projects", [loadedProjects count]);

  while ((project = [enumerator nextObject]) != nil)
  {
    if ([prefController boolForKey:SaveOnQuit])
    {
      [project save];
    }
    if ([project close:self] == NO)
    {
      return NO;
    }
  }

  return YES;
}

// ============================================================================
// ==== File actions
// ============================================================================

- (void)openFileAtPath:(NSString *)filePath
              windowed:(BOOL)windowed
{
  /* File Open, recent files and callers must share the project routing used
   * by the application file-open handler. A pbxproj is project metadata,
   * not an ordinary source file to send to the text editor. */
  NSString *extension = [filePath pathExtension];
  if ([extension isEqual:@"xcodeproj"] || [extension isEqual:@"pcproj"] ||
      [[filePath lastPathComponent] isEqual:@"PC.project"] ||
      ([[filePath lastPathComponent] isEqual:@"project.pbxproj"] &&
       [[[filePath stringByDeletingLastPathComponent] pathExtension] isEqual:@"xcodeproj"]))
  {
    [self openProjectAt:filePath makeActive:YES];
    return;
  }
  editorManager = [self editorManager];

  if (filePath != nil)
  {
    [editorManager openEditorForFile:filePath
                            editable:YES
                            windowed:windowed];
    [editorManager orderFrontEditorForFile:filePath];
  }
}

- (void)openFileAtPath:(NSString *)filePath
{
  [self openFileAtPath: filePath windowed: YES];
}


- (void)openFile
{
  NSArray  *files = nil;
  NSString *filePath = nil;

  files = [fileManager filesOfTypes:nil
                          operation:PCOpenFileOperation
                           multiple:NO
                              title:@"Open File"
                            accView:nil];
  filePath = [files objectAtIndex:0];
  if (filePath)
  {
    [self openFileAtPath:filePath];
  }
}

- (void)newFile
{
  [[PCFileCreator sharedCreator] newFileInProject:activeProject];
}

- (BOOL)saveFile
{
  if (activeProject)
  {
    return [[[activeProject projectEditor] activeEditor] saveFile];
  }
  else if (editorManager)
  {
    return [[editorManager activeEditor] saveFile];
  }

  return NO;
}

- (BOOL)saveFileAs
{
  NSArray  *files = nil;
  NSString *filePath = nil;

  files = [fileManager filesOfTypes:nil
                          operation:PCSaveFileOperation
                           multiple:NO
                              title:@"Save File As..."
                            accView:nil];
  filePath = [files objectAtIndex:0];

  if (filePath != nil && ![[activeProject projectEditor] saveFileAs:filePath])
  {
    PCRunAlert(@"Save File As",
                    @"Unable to save file as\n%@!",
                    @"OK", nil, nil, filePath);
    return NO;
  }
  else
  {
    // TODO: implement 'Save File As' functionality wrt project and
    // non-project files
    /*      PCProject *project = [projectManager activeProject];
     NSString  *categoryPath =  nil;

     categoryPath = [NSString stringWithString:@"/"];
     categoryPath = [categoryPath stringByAppendingPathComponent:
     [[project rootEntries] objectForKey:PCNonProject]];

     [projectManager closeFile];
     [project addFiles:[NSArray arrayWithObject:newFilePath]
     forKey:PCNonProject
     notify:YES];
     [[activeProject projectEditor] openEditorForFile:newFilePath
     categoryPath:categoryPath
     editable:YES
     windowed:NO];*/
  }

  return YES;
}

- (BOOL)saveFileTo
{
  NSArray  *files = nil;
  NSString *filePath = nil;

  files = [fileManager filesOfTypes:nil
                          operation:PCSaveFileOperation
                           multiple:NO
                              title:@"Save File To..."
                            accView:nil];
  filePath = [files objectAtIndex:0];

  if (filePath != nil && ![[activeProject projectEditor] saveFileTo:filePath])
  {
    PCRunAlert(@"Save File To",
                    @"Unable to save file to\n%@!",
                    @"OK", nil, nil, filePath);
    return NO;
  }

  return YES;
}

- (BOOL)revertFileToSaved
{
  return [[activeProject projectEditor] revertFileToSaved];
}

- (BOOL)renameFile
{
  [self showProjectInspector:self];
  [projectInspector selectSectionWithTitle:@"File Attributes"];
  [projectInspector beginFileRename];

  return YES;
}

- (void)closeFile
{
  return [[activeProject projectEditor] closeActiveEditor:self];
}

@end

@implementation PCProjectManager (Subprojects)

- (BOOL)openNewSubprojectPanel
{
  //  PCLogInfo(self, @"newSubproject");

  if (!nsPanel)
  {
    if (PCLoadNib(@"NewSubproject", self) == NO)
    {
      PCRunAlert(@"New Subproject",
                      @"Internal error!"
                      @" Install ProjectCenter again, please.",
                      @"OK", nil, nil);
      return NO;
    }

    [nsPanel setFrameAutosaveName:@"NewSubproject"];
    if (![nsPanel setFrameUsingName: @"NewSubproject"])
    {
      [nsPanel center];
    }

    [nsImage setImage:[NSApp applicationIconImage]];
    [nsTypePB removeAllItems];
    [nsTypePB addItemsWithTitles:
     [[activeProject allowableSubprojectTypes]
      sortedArrayUsingSelector:@selector(caseInsensitiveCompare:)]];
    [nsTypePB setRefusesFirstResponder:YES];
    [nsTypePB selectItemAtIndex:0];
    [nsCancelButton setRefusesFirstResponder:YES];
    [nsCreateButton setRefusesFirstResponder:YES];
  }
  [projectNameField setStringValue:[activeProject projectName]];
  [nsPanel makeKeyAndOrderFront:nil];
  [nsNameField setStringValue:@""];
  [nsPanel makeFirstResponder:nsNameField];

  [nsPanel setLevel:NSModalPanelWindowLevel];
  [NSApp runModalForWindow:nsPanel];

  return YES;
}

- (void)closeNewSubprojectPanel:(id)sender
{
  [nsPanel orderOut:self];
  [NSApp stopModal];
}

- (void)createSubproject:(id)sender
{
  PCProject *subproject = nil;
  NSString  *spName = [nsNameField stringValue];
  NSString  *spPath = nil;
  NSString  *spType = [nsTypePB titleOfSelectedItem];

  // Check if subproject with entered name already exists.
  if (![activeProject doesAcceptFile:spName forKey:PCSubprojects])
  {
    PCRunAlert(@"New Subproject",
                    @"Subproject with name %@ already exists in project %@",
                    @"OK", nil, nil, spName, [activeProject projectName]);
    return;
  }

  [self closeNewSubprojectPanel:self];

  if (![[spName pathExtension] isEqualToString:@"subproj"])
  {
    spName = [[nsNameField stringValue]
              stringByAppendingPathExtension:@"subproj"];
  }

  spPath = [[activeProject projectPath] stringByAppendingPathComponent:spName];

  PCLogStatus(self, @"creating subproject with type %@ at path %@",
              spType, spPath);

  // Create subproject
  subproject = [self createSubprojectOfType:spType path:spPath];

  //  PCLogInfo(self, @"{createSubproject} add to %@", [activeProject projectName]);
  [activeProject addSubproject:subproject];

  return;
}

- (PCProject *)createSubprojectOfType:(NSString *)projectType
                                 path:(NSString *)aPath
{
  NSString               *className = [projectTypes objectForKey:projectType];
  PCProject<ProjectType> *projectCreator;
  PCProject              *subproject = nil;
  NSString               *subType = nil;

  if ([projectType isEqualToString:@"Application"])
    subType = PCProjectInterfaceGorm;

  projectCreator = [bundleManager objectForClassName:className
                                          bundleType:@"project"
                                            protocol:@protocol(ProjectType)];
  if (!(subproject = [projectCreator createProjectAt:aPath withOption:subType]))
  {
    PCRunAlert(@"New Subproject",
                    @"Internal error!"
                    @" Install ProjectCenter again, please.",
                    @"OK", nil, nil);
    return nil;
  }
  [subproject setIsSubproject:YES];
  [subproject setSuperProject:activeProject];
  [subproject setProjectManager:self];

  return subproject;
}

- (void)controlTextDidChange:(NSNotification *)aNotif
{
  NSString *tfString = nil;
  NSArray  *subprojectList = nil;

  if ([aNotif object] != nsNameField)
  {
    return;
  }

  // Check for valid subproject names
  tfString = [nsNameField stringValue];
  subprojectList = [[activeProject projectDict] objectForKey:PCSubprojects];
  if (![subprojectList containsObject:tfString])
  {
    [nsCreateButton setEnabled:YES];
  }
  else
  {
    [nsCreateButton setEnabled:NO];
  }
}

- (BOOL)addSubproject
{
  NSFileManager  *fm = [NSFileManager defaultManager];
  NSMutableArray *files = nil;
  NSString       *pcProject = nil;
  NSString       *spDir = nil;
  NSDictionary   *spDict = nil;
  NSString       *spName = nil;
  unsigned       i;

  files = [fileManager filesOfTypes:@[[UTType typeWithFilenameExtension:@"subproj"]]
                          operation:PCAddFileOperation
                           multiple:NO
                              title:@"Add Subproject"
                            accView:nil];

  // Validate if it real projects
  for (i = 0; i < [files count]; i++)
  {
    spDir = [files objectAtIndex:i];
    pcProject = [spDir stringByAppendingPathComponent:@"PC.project"];
    if (![[spDir pathExtension] isEqualToString:@"subproj"]
        || ![fm fileExistsAtPath:pcProject])
    {
      [files removeObjectAtIndex:i];
    }
  }

  //  PCLogInfo(self, @"{addSubproject} %@", files);

  if (![fileManager copyFiles:files
                intoDirectory:[activeProject projectPath]])
  {
    return NO;
  }

  for (i = 0; i < [files count]; i++)
  {
    spDir = [files objectAtIndex:i];
    pcProject = [spDir stringByAppendingPathComponent:@"PC.project"];
    spDict = [NSDictionary dictionaryWithContentsOfFile:pcProject];
    spName = [spDict objectForKey:PCProjectName];

    //      PCLogInfo(self, @"{addSubproject} dir: %@ file: %@", spDir, pcProject);

    [activeProject addSubprojectWithName:spName];
  }

  return YES;
}

@end
