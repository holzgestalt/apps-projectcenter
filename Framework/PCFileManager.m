/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2000-2022 Free Software Foundation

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
#import <ProjectCenter/PCFileManager.h>
#import <ProjectCenter/PCFileCreator.h>
#import <ProjectCenter/PCProjectManager.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectBrowser.h>
#import <ProjectCenter/PCAddFilesPanel.h>

#import <Protocols/Preferences.h>
#import <ProjectCenter/PCLogController.h>

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/* Source files are read in the encoding their project gives them (Xcode's
 * fileEncoding; 0 when there is none), else as UTF-8. A UTF-16 file (with
 * its byte order mark) stays UTF-16, and a UTF-8 byte order mark is kept.
 * A file that doesn't decode is read in the default C string encoding, as
 * before, else as Latin-1. The encoding is returned so that saving keeps
 * it. */
NSString *PCReadSourceText(NSString *path,
                           NSStringEncoding projectEncoding,
                           NSStringEncoding *encoding,
                           BOOL *hasUTF8BOM)
{
  NSData              *data = [NSData dataWithContentsOfFile:path];
  const unsigned char *bytes = [data bytes];
  NSUInteger          length = [data length];
  NSString            *text = nil;

  *encoding = NSUTF8StringEncoding;
  *hasUTF8BOM = NO;
  if (data == nil)
  {
    return nil;
  }
  if (length >= 2 && ((bytes[0] == 0xFF && bytes[1] == 0xFE)
                      || (bytes[0] == 0xFE && bytes[1] == 0xFF)))
  {
    *encoding = NSUnicodeStringEncoding;
  }
  else if (length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
  {
    *hasUTF8BOM = YES;
    data = [data subdataWithRange:NSMakeRange(3, length - 3)];
  }
  if (projectEncoding != 0 && *encoding == NSUTF8StringEncoding
      && (*hasUTF8BOM == NO || projectEncoding == NSUTF8StringEncoding))
  {
    text = [[NSString alloc] initWithData:data encoding:projectEncoding];
    if (text != nil)
    {
      *encoding = projectEncoding;
      return AUTORELEASE(text);
    }
  }
  text = [[NSString alloc] initWithData:data encoding:*encoding];
  if (text == nil && *encoding == NSUTF8StringEncoding && *hasUTF8BOM == NO)
  {
    *encoding = [NSString defaultCStringEncoding];
    text = [[NSString alloc] initWithData:data encoding:*encoding];
    if (text == nil)
    {
      *encoding = NSISOLatin1StringEncoding;
      text = [[NSString alloc] initWithData:data encoding:*encoding];
    }
  }
  return AUTORELEASE(text);
}

@implementation PCFileManager

// ===========================================================================
// ==== Class methods
// ===========================================================================

static PCFileManager *_mgr = nil;

+ (PCFileManager *)defaultManager
{
  if (_mgr == nil)
  {
    _mgr = [[self alloc] init];
  }

  return _mgr;
}

// ===========================================================================
// ==== Init and free
// ===========================================================================

- (id)initWithProjectManager:(PCProjectManager *)aProjectManager
{
  if ((self = [super init]))
  {
    projectManager = aProjectManager;
  }
  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog (@"PCFileManager: dealloc");
#endif

  if (addFilesPanel)
  {
    RELEASE(addFilesPanel);
  }

  [super dealloc];
}

// ===========================================================================
// ==== File handling
// ===========================================================================
- (BOOL)createDirectoriesIfNeededAtPath:(NSString *)path
{
  return [[NSFileManager defaultManager] createDirectoryAtPath:path
                                  withIntermediateDirectories:YES
                                                   attributes:nil error:NULL];
}

- (BOOL)copyFile:(NSString *)file toFile:(NSString *)toFile
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString      *directoryPath = nil;

  if (!file)
  {
    return NO;
  }

  if (![fm fileExistsAtPath:toFile])
  {
    directoryPath = [toFile stringByDeletingLastPathComponent];
    if ([self createDirectoriesIfNeededAtPath:directoryPath] == NO)
    {
      PCRunAlert(@"Copy File",
                      @"Couldn't create directories at path %@",
                      @"Ok",nil,nil, directoryPath);
      return NO;
    }

    if ([fm copyItemAtPath:file toPath:toFile error:NULL] == NO)
    {
      PCRunAlert(@"Copy File",
                      @"Couldn't copy file %@ to %@",
                      @"Ok",nil,nil, file, toFile);
      return NO;
    }
  }

  return YES;
}

- (BOOL)copyFile:(NSString *)file intoDirectory:(NSString *)directory
{
  NSString *path = nil;

  if (!file)
  {
    return NO;
  }

  path = [directory stringByAppendingPathComponent:[file lastPathComponent]];

  if (![self copyFile:file toFile:path])
  { // No need to open aler panel here
    return NO;
  }

  return YES;
}

- (BOOL)copyFile:(NSString *)file
   fromDirectory:(NSString *)fromDir
   intoDirectory:(NSString *)toDir
{
  NSString *path = nil;

  if (!file || !fromDir || !toDir)
  {
    return NO;
  }

  path = [fromDir stringByAppendingPathComponent:[file lastPathComponent]];

  if (![self copyFile:path intoDirectory:toDir])
  {
    return NO;
  }

  return YES;
}

- (BOOL)copyFiles:(NSArray *)files intoDirectory:(NSString *)directory
{
  NSEnumerator *enumerator = nil;
  NSString     *file = nil;

  if (!files)
  {
    return NO;
  }

  enumerator = [files objectEnumerator];
  while ((file = [enumerator nextObject]))
  {
    if ([self copyFile:file intoDirectory:directory] == NO)
    {
      return NO;
    }
  }

  return YES;
}

- (BOOL)removeDirectoriesIfEmptyAtPath:(NSString *)path
{
  NSFileManager *fm = [NSFileManager defaultManager];

  while ([[fm contentsOfDirectoryAtPath:path error:NULL] count] == 0)
  {
    if ([fm removeItemAtPath:path error:NULL] == NO)
    {
      PCRunAlert(@"Remove Directory",
                      @"Couldn't remove empty directory at path %@",
                      @"Ok",nil,nil, path);
      return NO;
    }
    path = [path stringByDeletingLastPathComponent];
  }

  return YES;
}

- (BOOL)removeFile:(NSString *)file
     fromDirectory:(NSString *)directory
 removeDirsIfEmpty:(BOOL)removeDirs
{
  NSString      *path = nil;
  NSFileManager *fm = [NSFileManager defaultManager];

  if (!file)
  {
    return NO;
  }

  path = [directory stringByAppendingPathComponent:file];
  if (![fm removeItemAtPath:path error:NULL])
  {
    PCRunAlert(@"Remove File",
                    @"Couldn't remove file at path %@",
                    @"Ok",nil,nil, path);
    return NO;
  }

  if (removeDirs)
  {
    [self removeDirectoriesIfEmptyAtPath:directory];
  }

  return YES;
}

- (BOOL)removeFileAtPath:(NSString *)file removeDirsIfEmpty:(BOOL)removeDirs
{
  return [self removeFile:[file lastPathComponent]
            fromDirectory:[file stringByDeletingLastPathComponent]
          removeDirsIfEmpty:removeDirs];
}

- (BOOL)removeFiles:(NSArray *)files
      fromDirectory:(NSString *)directory
  removeDirsIfEmpty:(BOOL)removeDirs
{
  NSEnumerator *filesEnum = nil;
  NSString     *file = nil;

  if (!files)
  {
    return NO;
  }

  filesEnum = [files objectEnumerator];
  while ((file = [filesEnum nextObject]))
  {
    if ([self removeFile:file
           fromDirectory:directory
         removeDirsIfEmpty:removeDirs] == NO)
    {
      return NO;
    }
  }

  return YES;
}

- (BOOL)moveFile:(NSString *)file intoDirectory:(NSString *)directory
{
  if ([self copyFile:file intoDirectory:directory] == YES)
  {
    [self removeFileAtPath:file removeDirsIfEmpty:YES];
  }
  else
  {
    PCRunAlert(@"Move File",
                    @"Couldn't move file %@ to %@",
                    @"Ok",nil,nil, file, directory);
    return NO;
  }

  return YES;
}

// ===========================================================================
// ==== Find Executable
// Tries to find the first matching executable tool fromt he given, nil-terminated
// list. Returns the full path for it.
// ===========================================================================
- (NSString*) findExecutableToolFrom: (NSArray*)candidates
{
  NSFileManager	*manager;
  NSEnumerator	*pathEnumerator;
  NSString	*directory;

  manager = [NSFileManager defaultManager];
  pathEnumerator = [NSSearchPathForDirectoriesInDomains(NSDeveloperDirectory, NSAllDomainsMask, YES) objectEnumerator];

  while (nil != (directory = [pathEnumerator nextObject]))
  {
    NSEnumerator *candidateEnumerator = [candidates objectEnumerator];
    NSString     *candidate;

    while (nil != (candidate = [candidateEnumerator nextObject]))
    {
      NSString *path = [directory stringByAppendingPathComponent: candidate];

      if ([manager isExecutableFileAtPath: path])
      {
        return path;
      }
    }
  }

  /* Cocoa's developer directories don't include the file system root, where
   * the candidates (usr/bin/make) are. */
  pathEnumerator = [candidates objectEnumerator];
  while (nil != (directory = [pathEnumerator nextObject]))
  {
    NSString *path = [@"/" stringByAppendingPathComponent: directory];

    if ([manager isExecutableFileAtPath: path])
    {
      return path;
    }
  }
  return nil;
}


@end

@implementation PCFileManager (UInterface)

// ===========================================================================
// ==== Panels
// ===========================================================================

- (id)_panelForOperation:(int)op
                   title:(NSString *)title
                 accView:(NSView *)accessoryView
{
  id <PCPreferences> prefs = [projectManager prefController];
  NSString           *lastOpenDir;
  id                 panel;

  operation = op;

  switch (op)
  {
    case PCOpenFileOperation:
      panel = [NSOpenPanel openPanel];
      [panel setCanChooseFiles:YES];
      [panel setCanChooseDirectories:NO];
      lastOpenDir = [prefs stringForKey:@"FileOpenLastDirectory"];
      break;
    case PCSaveFileOperation:
      panel = [NSSavePanel savePanel];
      lastOpenDir = [prefs stringForKey:@"FileSaveLastDirectory"];
      break;
    case PCOpenProjectOperation:
      panel = [NSOpenPanel openPanel];
      [panel setAllowsMultipleSelection:NO];
      /* Xcode and ProjectCenter wrappers are directories. A folder-only
       * chooser also works with the native platform file chooser. Validate
       * the selected wrapper after it returns, rather than installing an
       * otherwise unnecessary delegate that forces the AppKit fallback. */
      [panel setCanChooseFiles:NO];
      [panel setCanChooseDirectories:YES];
      [panel setTreatsFilePackagesAsDirectories:YES];
      lastOpenDir = [prefs stringForKey:@"ProjectOpenLastDirectory"];
      break;
    case PCOpenDirectoryOperation:
      panel = [NSOpenPanel openPanel];
      [panel setCanChooseFiles:NO];
      [panel setCanChooseDirectories:YES];
      lastOpenDir = [prefs stringForKey:@"FileOpenLastDirectory"];
      break;
    case PCAddFileOperation:
      if (addFilesPanel == nil)
      {
        addFilesPanel = [PCAddFilesPanel addFilesPanel];
        [addFilesPanel setTreatsFilePackagesAsDirectories: YES];
      }
      panel = addFilesPanel;
      lastOpenDir = [prefs stringForKey:@"FileAddLastDirectory"];
      if (lastOpenDir == nil)
      {
        PCProject *pr = [projectManager activeProject];
        NSString *prPathRoot = [pr projectPath];
        lastOpenDir = prPathRoot;
      }
      break;
    default:
      return nil;
      break;
  }

  if (!lastOpenDir)
  {
    lastOpenDir = NSHomeDirectory();
  }
  [panel setDirectoryURL:[NSURL fileURLWithPath:lastOpenDir isDirectory:YES]];
  [panel setDelegate:(op == PCAddFileOperation ? self : nil)];

  if (title != nil)
  {
    [panel setTitle:title];
  }
  [panel setAccessoryView:accessoryView];


  return panel;
}

- (void)_saveLastDirectoryForPanel:(id)panel
{
  id <PCPreferences> prefs = [projectManager prefController];
  NSString           *key = nil;

  switch (operation)
  {
    case PCOpenFileOperation:
      key = @"FileOpenLastDirectory";
      break;
    case PCSaveFileOperation:
      key = @"FileSaveLastDirectory";
      break;
    case PCOpenProjectOperation:
      key = @"ProjectOpenLastDirectory";
      break;
    case PCAddFileOperation:
      key = @"FileAddLastDirectory";
      break;
    default:
      break;
  }

  if (key != nil)
  {
    [prefs setString:[[panel directoryURL] path] forKey:key notify:NO];
  }
}

- (NSMutableArray *)filesOfTypes:(NSArray<UTType *> *)types
                       operation:(int)op
                        multiple:(BOOL)yn
                           title:(NSString *)title
                         accView:(NSView *)accessoryView
{
  NSSavePanel *panel = [self _panelForOperation:op title:title accView:accessoryView];
  if (panel == nil)
  {
    return nil;
  }

  panel.allowedContentTypes = types ?: @[];
  if (op == PCAddFileOperation)
  {
    PCProject *project = [projectManager activeProject];
    [addFilesPanel setCategories:[project rootCategories]];
    [addFilesPanel selectCategory:[[project projectBrowser] nameOfSelectedCategory]];
  }
  if ([panel isKindOfClass:[NSOpenPanel class]])
  {
    [(NSOpenPanel *)panel setAllowsMultipleSelection:yn && op != PCOpenProjectOperation];
  }
  if ([panel runModal] != NSModalResponseOK)
  {
    return nil;
  }

  NSArray *urls;
  if (op == PCSaveFileOperation)
  {
    NSURL *url = [panel URL];
    urls = url ? @[url] : @[];
  }
  else
  {
    urls = [(NSOpenPanel *)panel URLs];
  }
  NSMutableArray *fileList = [NSMutableArray arrayWithCapacity:[urls count]];
  for (NSURL *url in urls)
  {
    [fileList addObject:[url path]];
  }

  if (op == PCOpenProjectOperation)
  {
    NSString *path = [fileList firstObject];
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL valid = ([[path pathExtension] isEqual:@"xcodeproj"] &&
                  [fm isReadableFileAtPath:[path stringByAppendingPathComponent:@"project.pbxproj"]]) ||
                  (path && [fm isReadableFileAtPath:[path stringByAppendingPathComponent:@"PC.project"]]);
    if (!valid)
    {
      PCRunAlert(@"Open Project", @"Choose an .xcodeproj or .pcproj folder, or a folder containing PC.project.",
                 @"OK", nil, nil);
      return nil;
    }
  }

  [self _saveLastDirectoryForPanel:panel];
  return fileList;
}

// ============================================================================
// ==== PCAddFilesPanel delegate
// ============================================================================

- (void)categoryChangedTo:(NSString *)category
{
  PCProject        *project = [projectManager activeProject];
  PCProjectBrowser *browser = [project projectBrowser];
  NSString         *path = [browser path];

  [addFilesPanel setTitle:[NSString stringWithFormat:@"Add %@",category]];

  NSArray *extensions = [project fileTypesForCategoryKey:[project keyForCategory:category]];
  NSMutableArray<UTType *> *types = [NSMutableArray arrayWithCapacity:[extensions count]];
  for (NSString *extension in extensions)
  {
    UTType *type = [UTType typeWithFilenameExtension:extension];
    if (type != nil)
    {
      [types addObject:type];
    }
  }
  addFilesPanel.allowedContentTypes = types;
  [addFilesPanel refreshFileList];

  // Set project browser path
  path = [path stringByDeletingLastPathComponent];
  path = [path stringByAppendingPathComponent:category];
  [browser setPath:path];
}

// ============================================================================
// ==== NSOpenPanel and NSSavePanel delegate
// ============================================================================

// If file name already in project -- don't show it!
- (BOOL)panel:(id)sender shouldShowFilename:(NSString *)filename
{
  NSFileManager *fileManager = [NSFileManager defaultManager];
  BOOL          isDir = NO;
  PCProject     *project = nil;
  NSArray       *fileTypes = nil;
  NSString      *category = nil;
  NSString      *categoryKey = nil;

  [fileManager fileExistsAtPath:filename isDirectory:&isDir];

  if ([[filename pathExtension] isEqualToString:@"gorm"])
  {
    isDir = NO;
  }

  if (sender == addFilesPanel && !isDir)
  {
    project = [projectManager activeProject];
    category = [addFilesPanel selectedCategory];
    categoryKey = [project keyForCategory:category];
    fileTypes = [project fileTypesForCategoryKey:categoryKey];
    // Wrong file extension
    if (fileTypes
        && ![fileTypes containsObject:[filename pathExtension]])
    {
      return NO;
    }
    // File is already in project
    if (![project doesAcceptFile:filename forKey:categoryKey])
    {
      return NO;
    }
  }

  return YES;
}

@end

@implementation PCFileManager (Misc)

/**
 * Returns YES if the file identified by `filename' is a text file,
 * otherwise returns NO.
 *
 * The test is one by reading the first 512 bytes of the file
 * and checking whether at least 90% of the data are printable
 * ASCII characters.
 *
 * Author Saso Kiselkov
 */
- (BOOL)isTextFile:(NSString *)filename
{
  NSFileHandle *fh;
  NSData       *data;
  NSUInteger i, printable = 0;
  NSString *content;
  NSCharacterSet *alpha = [NSCharacterSet alphanumericCharacterSet];
  NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
  NSCharacterSet *marks = [NSCharacterSet punctuationCharacterSet];

  fh = [NSFileHandle fileHandleForReadingAtPath:filename];
  if (fh == nil)
  {
    return NO;
  }

  data = [fh readDataOfLength:512];
  if ([data length] == 0)
  {
    return YES;
  }

  NSStringEncoding encoding;
  content = [NSString stringWithContentsOfFile:filename usedEncoding:&encoding error:NULL];
  for (i = 0; i < [content length]; i++)
  {
    if ([alpha characterIsMember: [content characterAtIndex: i]] ||
        [spaces characterIsMember: [content characterAtIndex: i]] ||
        [marks characterIsMember: [content characterAtIndex: i]])
    {
      printable++;
    }
  }

  return (((double) printable / i) > 0.9);
}

- (NSArray *)filesWithExtension:(NSString *)extension
                         atPath:(NSString *)dirPath
                    includeDirs:(BOOL)incDirs
{
  NSFileManager  *fm = [NSFileManager defaultManager];
  NSMutableArray *filesList = [[NSMutableArray alloc] init];
  NSEnumerator   *e = nil;
  NSString       *temp = nil;
  BOOL           isDir;

  e = [[fm contentsOfDirectoryAtPath:dirPath error:NULL] objectEnumerator];
  while ((temp = [e nextObject]) != nil)
  {
    if ([fm fileExistsAtPath:temp isDirectory:&isDir] && isDir && !incDirs)
    {
      continue;
    }

    if ([[temp pathExtension] isEqual:extension])
    {
      [filesList addObject:[dirPath stringByAppendingPathComponent:temp]];
    }
  }

  return [filesList autorelease];
}

@end
