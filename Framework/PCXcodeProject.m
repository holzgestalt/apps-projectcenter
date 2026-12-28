#import "PCXcodeProject.h"
#import "PCDeployment.h"
#import "PCPackageKind.h"
#import "PCToolchain.h"
#import "PCXcodeTarget.h"
#import <ProjectCenter/PCLaunchPath.h>
#include <stdint.h>

#ifdef __APPLE__
#include <sys/sysctl.h>
#endif

static NSData *RunTool(NSString *tool, NSArray *arguments);

static NSString * const PCXcodeProjectMarker = @"XCODE_PROJECT_PATH";
NSString *const PCConditionalCompilationSettingsDidChangeNotification = @"PCConditionalCompilationSettingsDidChangeNotification";

// --- Build settings, with the xcconfig files they are based on

/* A setting's value as text, as Xcode reads a list in a setting. */
static NSString *SettingText(id value)
{
  if ([value isKindOfClass:[NSArray class]]) return [value componentsJoinedByString:@" "];
  return [value isKindOfClass:[NSString class]] ? value : @"";
}

/* The value with $(inherited) replaced by the value below it. A list stays a
 * list. */
static id InheritedValue(id value, id inherited)
{
  if ([value isKindOfClass:[NSArray class]])
  {
    NSMutableArray *result = [NSMutableArray array];
    for (id item in value)
    {
      if ([item isEqual:@"$(inherited)"] || [item isEqual:@"${inherited}"])
      {
        if ([inherited isKindOfClass:[NSArray class]]) [result addObjectsFromArray:inherited];
        else if ([SettingText(inherited) length]) [result addObject:SettingText(inherited)];
      }
      else [result addObject:item];
    }
    return result;
  }
  if (![value isKindOfClass:[NSString class]]) return value;
  if ([value rangeOfString:@"inherited"].location == NSNotFound) return value;
  value = [value stringByReplacingOccurrencesOfString:@"$(inherited)" withString:SettingText(inherited)];
  value = [value stringByReplacingOccurrencesOfString:@"${inherited}" withString:SettingText(inherited)];
  return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

/* Puts the settings of a level over those below it. */
static void ApplySettings(NSMutableDictionary *settings, NSDictionary *level)
{
  if (![level isKindOfClass:[NSDictionary class]]) return;
  for (NSString *key in level)
    [settings setObject:InheritedValue([level objectForKey:key], [settings objectForKey:key]) forKey:key];
}

/* Reads an xcconfig file into settings, as its text would be read with each
 * #include in its place. $(inherited) and += with no value before them in the
 * file are kept for the level below. *complete becomes NO for a file that
 * can't be read. */
static void ReadXCConfig(NSString *path, NSMutableDictionary *settings, NSMutableSet *active, BOOL *complete)
{
  static NSRegularExpression *include = nil, *assignment = nil;
  NSString *text;

  if (include == nil)
  {
    include = [[NSRegularExpression alloc] initWithPattern:@"^#include(\\?)?\\s*[\"<](.*?)[\">]" options:0 error:NULL];
    assignment = [[NSRegularExpression alloc] initWithPattern:@"^([A-Za-z_][A-Za-z0-9_]*(?:\\[[^\\]]*\\])*)\\s*(\\+?=)\\s*(.*?)\\s*;?$"
                                                      options:0 error:NULL];
  }
  path = [path stringByStandardizingPath];
  text = [active containsObject:path] ? nil : [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
  if (text == nil)
  {
    if (complete) *complete = NO;
    return;
  }
  [active addObject:path];
  text = [text stringByReplacingOccurrencesOfString:@"\\\n" withString:@""];
  for (NSString *line in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]])
  {
    NSRange comment = [line rangeOfString:@"//"];
    NSTextCheckingResult *match;

    if (comment.location != NSNotFound) line = [line substringToIndex:comment.location];
    line = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ((match = [include firstMatchInString:line options:0 range:NSMakeRange(0, [line length])]))
    {
      NSString *name = [line substringWithRange:[match rangeAtIndex:2]];
      NSString *child = [name isAbsolutePath] ? name
        : [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
      BOOL optional = [match rangeAtIndex:1].location != NSNotFound;

      if (optional && ![[NSFileManager defaultManager] fileExistsAtPath:child]) continue;
      ReadXCConfig(child, settings, active, complete);
    }
    else if ((match = [assignment firstMatchInString:line options:0 range:NSMakeRange(0, [line length])]))
    {
      NSString *key = [line substringWithRange:[match rangeAtIndex:1]];
      NSString *value = [line substringWithRange:[match rangeAtIndex:3]];
      id previous = [settings objectForKey:key];

      if ([[line substringWithRange:[match rangeAtIndex:2]] isEqual:@"+="])
        value = [NSString stringWithFormat:@"%@ %@", previous ? SettingText(previous) : @"$(inherited)", value];
      else if (previous)
        value = InheritedValue(value, previous);
      [settings setObject:value forKey:key];
    }
  }
  [active removeObject:path];
}

/* The path of a file reference of the project in root, such as a
 * configuration's xcconfig file, or nil. */
static NSString *FileReferencePath(NSDictionary *objects, NSString *identifier, NSString *root, NSDictionary *parents)
{
  NSDictionary *object = [objects objectForKey:identifier];
  NSString *tree, *component, *base;

  if (![object isKindOfClass:[NSDictionary class]]) return nil;
  tree = [object objectForKey:@"sourceTree"];
  component = [object objectForKey:@"path"];
  if (component && (![component isKindOfClass:[NSString class]] || [component rangeOfString:@"$"].location != NSNotFound))
    return nil;
  if ([tree isEqual:@"<absolute>"]) return [component stringByStandardizingPath];
  if ([tree isEqual:@"SOURCE_ROOT"] || [tree isEqual:@"PROJECT_DIR"]) base = root;
  else if (tree == nil || [tree isEqual:@"<group>"])
  {
    NSString *parent = [parents objectForKey:identifier];
    base = parent ? FileReferencePath(objects, parent, root, parents) : root;
  }
  else return nil;
  if (base == nil) return nil;
  return [(component ? [base stringByAppendingPathComponent:component] : base) stringByStandardizingPath];
}

/* The settings a configuration's xcconfig file sets, or nil without one. */
static NSDictionary *XCConfigOfConfiguration(NSDictionary *objects, NSDictionary *configuration, NSString *root,
                                             BOOL *complete)
{
  NSString *reference = [configuration objectForKey:@"baseConfigurationReference"];
  NSMutableDictionary *parents, *settings;
  NSString *path;

  if (![reference isKindOfClass:[NSString class]]) return nil;
  parents = [NSMutableDictionary dictionary];
  for (NSString *identifier in objects)
  {
    id children = [[objects objectForKey:identifier] objectForKey:@"children"];
    if ([children isKindOfClass:[NSArray class]])
      for (NSString *child in children) [parents setObject:identifier forKey:child];
  }
  path = FileReferencePath(objects, reference, root, parents);
  settings = [NSMutableDictionary dictionary];
  if (path) ReadXCConfig(path, settings, [NSMutableSet set], complete);
  else if (complete) *complete = NO;
  return settings;
}

static NSDictionary *ConfigurationNamed(NSDictionary *objects, NSDictionary *list, NSString *name)
{
  for (NSString *identifier in [list objectForKey:@"buildConfigurations"])
  {
    NSDictionary *configuration = [objects objectForKey:identifier];
    if ([configuration isKindOfClass:[NSDictionary class]] && [[configuration objectForKey:@"name"] isEqual:name])
      return configuration;
  }
  return nil;
}

/* The build settings of a configuration as Xcode resolves them: the
 * project's xcconfig file, the project's settings, the target's xcconfig file
 * and the target's settings, each over the one before, with $(inherited) put
 * in. Without target, the project's. root is the folder of the .xcodeproj.
 * *complete becomes NO when an xcconfig file can't be read. *inherited gets
 * what the levels below the last one's own settings make of them. */
static NSDictionary *ResolvedSettings(NSDictionary *objects, NSDictionary *project, NSDictionary *target,
                                      NSString *name, NSString *root, BOOL *complete, NSDictionary **inherited)
{
  NSMutableDictionary *settings = [NSMutableDictionary dictionary];
  NSDictionary *levels[2] = {
    ConfigurationNamed(objects, [objects objectForKey:[project objectForKey:@"buildConfigurationList"]], name),
    target ? ConfigurationNamed(objects, [objects objectForKey:[target objectForKey:@"buildConfigurationList"]], name) : nil
  };

  if (complete) *complete = YES;
  for (int i = 0; i < 2; i++)
  {
    if (levels[i] == nil) continue;
    ApplySettings(settings, XCConfigOfConfiguration(objects, levels[i], root, complete));
    if (inherited && (i == 1 || target == nil))
    {
      NSMutableDictionary *below = [[settings mutableCopy] autorelease];
      for (NSString *key in [below allKeys])
        [below setObject:InheritedValue([below objectForKey:key], nil) forKey:key];
      *inherited = below;
    }
    ApplySettings(settings, [levels[i] objectForKey:@"buildSettings"]);
  }
  /* What nothing below defines is empty. */
  for (NSString *key in [settings allKeys])
    [settings setObject:InheritedValue([settings objectForKey:key], nil) forKey:key];
  return settings;
}

/* Each of a target's configurations, resolved (see ResolvedSettings). */
static NSArray *ResolvedSettingsOfTarget(NSDictionary *objects, NSDictionary *project, NSDictionary *target,
                                         NSString *root)
{
  NSMutableArray *result = [NSMutableArray array];
  NSDictionary *list = [objects objectForKey:[target objectForKey:@"buildConfigurationList"]];

  for (NSString *identifier in [list objectForKey:@"buildConfigurations"])
  {
    NSString *name = [[objects objectForKey:identifier] objectForKey:@"name"];
    if ([name isKindOfClass:[NSString class]])
      [result addObject:ResolvedSettings(objects, project, target, name, root, NULL, NULL)];
  }
  return result;
}

/* How a target of project.pbxproj is built (see -[PCXcodeTarget SDK]). */
static PCTargetSDK SDKOfRawTarget(NSDictionary *target, NSDictionary *objects, NSDictionary *project, NSString *root)
{
  return PCTargetSDKOfBuildSettings(ResolvedSettingsOfTarget(objects, project, target, root));
}

static BOOL SupportsGNUstep(NSDictionary *target, NSDictionary *objects, NSDictionary *project, NSString *root)
{
  return [SDKOfRawTarget(target, objects, project, root) isEqual:PCTargetSDKGNUstep];
}

/* Whether a target builds for a desktop system, so it can be cross compiled
 * for GNUstep too: any target but one only for Apple's mobile systems, in
 * any configuration. */
static BOOL DesktopTarget(NSDictionary *target, NSDictionary *objects, NSDictionary *project, NSString *root)
{
  NSArray *mobile = @[@"iphone", @"appletv", @"watch", @"xr"];
  NSArray *desktop = @[@"macosx", @"gnustep", @"linux"];

  if (target == nil) return NO;
  for (NSDictionary *settings in ResolvedSettingsOfTarget(objects, project, target, root))
  {
    NSString *platforms = SettingText([settings objectForKey:@"SUPPORTED_PLATFORMS"]);
    BOOL listsDesktop = NO, listsMobile = NO;
    for (NSString *platform in [[platforms lowercaseString] componentsSeparatedByString:@" "])
    {
      if ([desktop containsObject:platform]) listsDesktop = YES;
      for (NSString *prefix in mobile)
        if ([platform hasPrefix:prefix]) listsMobile = YES;
    }
    if (listsDesktop) return YES;
    if (listsMobile) continue;

    NSString *sdk = [[SettingText([settings objectForKey:@"SDKROOT"]) lastPathComponent] lowercaseString];
    BOOL mobileSDK = NO;
    for (NSString *prefix in mobile)
      if ([sdk hasPrefix:prefix]) mobileSDK = YES;
    if (!mobileSDK) return YES;
  }
  return NO;
}

static NSMutableDictionary *Group(NSString *name)
{
  return [NSMutableDictionary dictionaryWithObjectsAndKeys:
          (name ? name : @""), @"Name", [NSMutableArray array], @"Children", nil];
}

static NSDictionary *Leaf(NSString *name, NSString *path, NSString *root)
{
  NSString *prefix = [root stringByAppendingString:@"/"];
  /* SDK and build-product references are not editable project sources. */
  if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return nil;
  if ([path hasPrefix:prefix]) path = [path substringFromIndex:[prefix length]];
  return [NSDictionary dictionaryWithObjectsAndKeys:name, @"Name", path, @"File", nil];
}

static NSComparisonResult CompareNodes(id a, id b, void *context)
{
  return [[a objectForKey:@"Name"] localizedCaseInsensitiveCompare:[b objectForKey:@"Name"]];
}

static void SortGroup(NSMutableDictionary *group)
{
  NSMutableArray *children = [group objectForKey:@"Children"];
  [children sortUsingFunction:CompareNodes context:NULL];
  for (NSMutableDictionary *child in children)
    if ([child objectForKey:@"Children"]) SortGroup(child);
}

static NSDictionary *ReadNestedProject(NSString *path, NSString *name, NSString *display,
                                       NSMutableDictionary *paths, NSMutableDictionary *encodings,
                                       NSMutableDictionary *indentations, NSMutableSet *projects);

static NSDictionary *ReadIndentation(NSDictionary *object, NSDictionary *inherited)
{
  NSMutableDictionary *indentation = nil;
  for (NSString *key in @[@"usesTabs", @"indentWidth", @"tabWidth"])
  {
    id value = [object objectForKey:key];
    NSNumber *setting = nil;
    if ([key isEqual:@"usesTabs"])
    {
      if ([value respondsToSelector:@selector(boolValue)])
        setting = [NSNumber numberWithBool:[value boolValue]];
    }
    else if ([value respondsToSelector:@selector(integerValue)] && [value integerValue] > 0)
      setting = [NSNumber numberWithInteger:[value integerValue]];
    if (setting)
    {
      if (!indentation)
        indentation = inherited ? [[inherited mutableCopy] autorelease] : [NSMutableDictionary dictionary];
      [indentation setObject:setting forKey:key];
    }
  }
  return indentation ?: inherited;
}

/* Returns the navigator node for a reference: a group {Name, Children} or a
 * file {Name, File}, or nil when nothing below it exists locally. File paths
 * are relative to display, the folder of the project that is open; root is
 * the folder of the project the reference is in. The flat identifier-to-path
 * map still feeds ProjectCenter's file categories, and encodings gets the
 * text encoding Xcode keeps for a file (fileEncoding, an NSStringEncoding) by
 * its path. When requested, indentations also records file and inherited group
 * settings by path. With projects, the paths of the projects being read, a project
 * inside this one is read as a group of its own groups; without, it is a
 * file. */
static NSDictionary *ReadGroup(NSString *identifier, NSString *parent, NSString *root,
                               NSString *display, NSDictionary *objects, NSMutableDictionary *paths,
                               NSMutableDictionary *encodings, NSMutableDictionary *indentations,
                               NSDictionary *inheritedIndentation, NSMutableSet *visited,
                               NSMutableSet *projects)
{
  if (![identifier isKindOfClass:[NSString class]] || [visited containsObject:identifier]) return nil;
  [visited addObject:identifier];
  NSDictionary *object = [objects objectForKey:identifier];
  if (![object isKindOfClass:[NSDictionary class]]) return nil;
  NSString *tree = [object objectForKey:@"sourceTree"];
  NSString *component = [object objectForKey:@"path"];
  if (tree && ![@[@"<group>", @"SOURCE_ROOT", @"<absolute>"] containsObject:tree]) return nil;
  if (component && ![component isKindOfClass:[NSString class]]) return nil;
  if (component && ([component rangeOfString:@"$("].location != NSNotFound ||
                    [component rangeOfString:@"${"].location != NSNotFound)) return nil;
  NSString *base = [tree isEqual:@"SOURCE_ROOT"] ? root : parent;
  NSString *path = component ? ([component isAbsolutePath] ? component : [base stringByAppendingPathComponent:component]) : base;
  path = [path stringByStandardizingPath];
  NSString *name = [object objectForKey:@"name"];
  if (![name isKindOfClass:[NSString class]] || ![name length]) name = [component lastPathComponent];
  NSDictionary *indentation = indentations ? ReadIndentation(object, inheritedIndentation) : nil;
  /* Xcode 16+ can store folders rather than an explicit reference per file. */
  if ([[object objectForKey:@"isa"] isEqual:@"PBXFileSystemSynchronizedRootGroup"])
  {
    NSMutableDictionary *group = Group(name);
    NSDirectoryEnumerator *enumerator = [[NSFileManager defaultManager] enumeratorAtPath:path];
    NSString *entry;
    while ((entry = [enumerator nextObject]))
    {
      NSString *fullPath = [path stringByAppendingPathComponent:entry];
      NSString *type = [[enumerator fileAttributes] objectForKey:NSFileType];
      NSString *extension = [[entry pathExtension] lowercaseString];
      BOOL package = [@[@"xcassets", @"xib", @"nib", @"gorm", @"storyboard", @"bundle", @"framework", @"xcodeproj"] containsObject:extension];
      if ([[entry lastPathComponent] hasPrefix:@"."] || [type isEqual:NSFileTypeSymbolicLink])
      { [enumerator skipDescendents]; continue; }
      if (package) [enumerator skipDescendents];
      if ([type isEqual:NSFileTypeDirectory] && !package) continue;
      [paths setObject:fullPath forKey:[identifier stringByAppendingPathComponent:entry]];
      if (indentation) [indentations setObject:indentation forKey:fullPath];
      NSArray *parts = [entry pathComponents];
      NSMutableDictionary *container = group;
      for (NSUInteger i = 0; i + 1 < [parts count]; i++)
      {
        NSMutableDictionary *folder = nil;
        for (NSMutableDictionary *child in [container objectForKey:@"Children"])
          if ([child objectForKey:@"Children"] && [[child objectForKey:@"Name"] isEqual:[parts objectAtIndex:i]])
          { folder = child; break; }
        if (!folder)
        {
          folder = Group([parts objectAtIndex:i]);
          [[container objectForKey:@"Children"] addObject:folder];
        }
        container = folder;
      }
      NSDictionary *leaf = Leaf([parts lastObject], fullPath, display);
      if (leaf) [[container objectForKey:@"Children"] addObject:leaf];
    }
    SortGroup(group);
    return [[group objectForKey:@"Children"] count] ? group : nil;
  }
  if ([[object objectForKey:@"isa"] isEqual:@"PBXFileReference"])
  {
    id encoding = [object objectForKey:@"fileEncoding"];

    if (projects && [[[path pathExtension] lowercaseString] isEqual:@"xcodeproj"])
    {
      NSDictionary *nested = ReadNestedProject(path, name, display, paths, encodings, indentations, projects);

      if (nested) return nested;
    }
    [paths setObject:path forKey:identifier];
    if ([encoding respondsToSelector:@selector(integerValue)] && [encoding integerValue] > 0)
      [encodings setObject:[NSNumber numberWithInteger:[encoding integerValue]] forKey:path];
    if (indentation) [indentations setObject:indentation forKey:path];
    return Leaf((name ? name : [path lastPathComponent]), path, display);
  }
  NSMutableDictionary *group = Group(name);
  id children = [object objectForKey:@"children"];
  if ([children isKindOfClass:[NSArray class]])
    for (NSString *child in children)
    {
      NSDictionary *node = ReadGroup(child, path, root, display, objects, paths, encodings,
                                     indentations, indentation, visited, projects);
      if (node) [[group objectForKey:@"Children"] addObject:node];
    }
  return [[group objectForKey:@"Children"] count] ? group : nil;
}

/* A project inside this one, such as a framework's or a plug-in's: a group
 * named after it with its own groups, as Xcode's navigator shows it, and its
 * path as Project (the navigator shows its project editor). Its
 * files join the open project's (their identifiers, which are the nested
 * project's own, after its path). Nil if it can't be read, or is one of the
 * projects being read. */
static NSDictionary *ReadNestedProject(NSString *path, NSString *name, NSString *display,
                                       NSMutableDictionary *paths, NSMutableDictionary *encodings,
                                       NSMutableDictionary *indentations, NSMutableSet *projects)
{
  NSDictionary *plist, *objects, *project, *main;
  NSMutableDictionary *nestedPaths, *group;
  NSString *root;

  if ([projects containsObject:path]) return nil;
  plist = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"project.pbxproj"]];
  objects = [plist objectForKey:@"objects"];
  if (![objects isKindOfClass:[NSDictionary class]]) return nil;
  project = [objects objectForKey:[plist objectForKey:@"rootObject"]];
  if (![project isKindOfClass:[NSDictionary class]] || ![[project objectForKey:@"isa"] isEqual:@"PBXProject"]) return nil;
  root = [path stringByDeletingLastPathComponent];
  nestedPaths = [NSMutableDictionary dictionary];
  [projects addObject:path];
  main = ReadGroup([project objectForKey:@"mainGroup"], root, root, display, objects, nestedPaths, encodings,
                   indentations, nil, [NSMutableSet set], projects);
  [projects removeObject:path];
  if (![[main objectForKey:@"Children"] count]) return nil;
  for (NSString *identifier in nestedPaths)
    [paths setObject:[nestedPaths objectForKey:identifier]
              forKey:[NSString stringWithFormat:@"%@:%@", path, identifier]];
  group = Group([(name ? name : [path lastPathComponent]) stringByDeletingPathExtension]);
  [group setObject:path forKey:@"Project"];
  [[group objectForKey:@"Children"] addObjectsFromArray:[main objectForKey:@"Children"]];
  return group;
}

static NSString *ObjectName(NSDictionary *objects, NSString *identifier)
{
  NSDictionary *object = [objects objectForKey:identifier];
  NSString *name;

  if (![object isKindOfClass:[NSDictionary class]]) return nil;
  name = [object objectForKey:@"name"];
  if (![name isKindOfClass:[NSString class]] || ![name length])
    name = [[object objectForKey:@"path"] lastPathComponent];
  if (![name isKindOfClass:[NSString class]] || ![name length])
    name = [object objectForKey:@"productName"];
  return [name isKindOfClass:[NSString class]] ? name : nil;
}

static NSArray *Configurations(NSDictionary *objects, NSString *listIdentifier)
{
  NSMutableArray *result = [NSMutableArray array];
  NSDictionary *list = [objects objectForKey:listIdentifier];

  for (NSString *identifier in [list objectForKey:@"buildConfigurations"])
  {
    NSDictionary *configuration = [objects objectForKey:identifier];
    NSDictionary *settings = [configuration objectForKey:@"buildSettings"];
    NSString *base = ObjectName(objects, [configuration objectForKey:@"baseConfigurationReference"]);
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];

    if (![configuration isKindOfClass:[NSDictionary class]]) continue;
    [entry setObject:([configuration objectForKey:@"name"] ? [configuration objectForKey:@"name"] : @"") forKey:@"Name"];
    [entry setObject:identifier forKey:@"Identifier"];
    [entry setObject:([settings isKindOfClass:[NSDictionary class]] ? settings : [NSDictionary dictionary]) forKey:@"Settings"];
    if (base) [entry setObject:base forKey:@"Base"];
    [result addObject:entry];
  }
  return result;
}

/* Configurations() with each one's ResolvedSettings (see ResolvedSettings)
 * and InheritedSettings, what the settings below its own are (the project's
 * and the xcconfig files'), and, when an xcconfig file it is based on can't be
 * read, ResolvedIncomplete. Without target, the project's. */
static NSArray *ResolvedConfigurations(NSDictionary *objects, NSDictionary *project, NSDictionary *target,
                                       NSString *root)
{
  NSDictionary *owner = target ?: project;
  NSArray *configurations = Configurations(objects, [owner objectForKey:@"buildConfigurationList"]);

  for (NSMutableDictionary *entry in configurations)
  {
    BOOL complete = YES;
    NSDictionary *inherited = nil;
    [entry setObject:ResolvedSettings(objects, project, target, [entry objectForKey:@"Name"], root, &complete, &inherited)
              forKey:@"ResolvedSettings"];
    if (inherited) [entry setObject:inherited forKey:@"InheritedSettings"];
    if (!complete) [entry setObject:@YES forKey:@"ResolvedIncomplete"];
  }
  return configurations;
}

static NSString *PhaseKind(NSString *isa)
{
  static NSDictionary *names = nil;

  if (names == nil)
    names = [[NSDictionary alloc] initWithObjectsAndKeys:
             @"Compile Sources", @"PBXSourcesBuildPhase",
             @"Link Binary With Libraries", @"PBXFrameworksBuildPhase",
             @"Copy Bundle Resources", @"PBXResourcesBuildPhase",
             @"Headers", @"PBXHeadersBuildPhase",
             @"Copy Files", @"PBXCopyFilesBuildPhase",
             @"Run Script", @"PBXShellScriptBuildPhase", nil];
  return isa ? names[isa] ?: isa : @"";
}

static NSDictionary *Phase(NSDictionary *objects, NSString *identifier, NSDictionary *paths)
{
  NSDictionary *phase = [objects objectForKey:identifier];
  NSString *kind = PhaseKind([phase objectForKey:@"isa"]);
  NSMutableArray *files = [NSMutableArray array];
  NSMutableArray *filePaths = [NSMutableArray array];
  NSMutableDictionary *entry = [NSMutableDictionary dictionary];
  NSString *name = [phase objectForKey:@"name"];

  if (![phase isKindOfClass:[NSDictionary class]]) return nil;
  for (NSString *buildFile in [phase objectForKey:@"files"])
  {
    NSDictionary *file = [objects objectForKey:buildFile];
    NSString *fileName = ObjectName(objects, [file objectForKey:@"fileRef"]);
    if (!fileName) fileName = ObjectName(objects, [file objectForKey:@"productRef"]);
    if (fileName) [files addObject:fileName];
    if ([paths objectForKey:[file objectForKey:@"fileRef"]])
      [filePaths addObject:[paths objectForKey:[file objectForKey:@"fileRef"]]];
  }
  if (![name isKindOfClass:[NSString class]] || ![name length])
    name = kind;
  [entry setObject:name forKey:@"Name"];
  [entry setObject:kind forKey:@"Kind"];
  [entry setObject:files forKey:@"Files"];
  [entry setObject:filePaths forKey:@"Paths"];
  if ([[phase objectForKey:@"shellScript"] isKindOfClass:[NSString class]])
    [entry setObject:[phase objectForKey:@"shellScript"] forKey:@"Script"];
  return entry;
}

@implementation PCXcodeProject
static NSDictionary *SavedSelection(NSString *path);

/* The application target that a project opens with, of several: the run
 * target of the scheme chosen last in the toolbar, else the first for this
 * computer (a Linux target on GNUstep, a Mac target on macOS), else the
 * first. The others stay available through their schemes. */
static NSDictionary *PreferredApplicationTarget(NSArray *targets, NSDictionary *objects,
                                                NSDictionary *project, NSString *root,
                                                NSArray *schemes, NSString *savedScheme)
{
  NSString *runTarget = nil;
#ifdef GNUSTEP
  PCTargetSDK sdk = PCTargetSDKGNUstep;
#else
  PCTargetSDK sdk = PCTargetSDKMacOS;
#endif

  for (NSDictionary *scheme in schemes)
  {
    if ([[scheme objectForKey:@"Name"] isEqual:savedScheme])
    {
      runTarget = [scheme objectForKey:@"RunTarget"];
      break;
    }
  }
  for (NSDictionary *target in targets)
  {
    if (runTarget && [[target objectForKey:@"name"] isEqual:runTarget])
    {
      return target;
    }
  }
  for (NSDictionary *target in targets)
  {
    if ([SDKOfRawTarget(target, objects, project, root) isEqual:sdk])
    {
      return target;
    }
  }
  return [targets objectAtIndex:0];
}

static BOOL IsTestTarget(NSDictionary *target)
{
  NSString *type = [target objectForKey:@"productType"];

  return [type isKindOfClass:[NSString class]]
    && ([type hasPrefix:@"com.apple.product-type.bundle.unit-test"]
        || [type hasPrefix:@"com.apple.product-type.bundle.ui-testing"]);
}

/* For a project without an application target (a framework with its
 * command-line tool, say): the run target of the scheme chosen last, else
 * its first target, else the first tool, framework, library, else any
 * target that isn't a test bundle. */
static NSDictionary *PreferredOtherTarget(NSArray *targets, NSArray *schemes, NSString *savedScheme)
{
  NSArray *ranked = @[@"com.apple.product-type.tool", @"com.apple.product-type.framework",
                      @"com.apple.product-type.library.static", @"com.apple.product-type.library.dynamic"];

  for (NSDictionary *scheme in schemes)
  {
    if (![[scheme objectForKey:@"Name"] isEqual:savedScheme]) continue;
    for (NSString *name in [@[[scheme objectForKey:@"RunTarget"] ?: @""]
                            arrayByAddingObjectsFromArray:[scheme objectForKey:@"Targets"] ?: @[]])
    {
      for (NSDictionary *target in targets)
      {
        if ([[target objectForKey:@"name"] isEqual:name]) return target;
      }
    }
  }
  for (NSString *type in ranked)
  {
    for (NSDictionary *target in targets)
    {
      if ([[target objectForKey:@"productType"] isEqual:type]) return target;
    }
  }
  return [targets firstObject];
}

+ (NSDictionary *)projectAtPath:(NSString *)path error:(NSString **)error
{
  if (error) *error = nil;
  @try
  {
    path = [path stringByExpandingTildeInPath];
    if (![path isAbsolutePath]) path = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:path];
    path = [path stringByStandardizingPath];
    if ([[path lastPathComponent] isEqual:@"project.pbxproj"])
      path = [path stringByDeletingLastPathComponent];
    NSString *root = [path stringByDeletingLastPathComponent];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"project.pbxproj"]];
    NSDictionary *objects = [plist objectForKey:@"objects"];
    NSDictionary *project = [objects objectForKey:[plist objectForKey:@"rootObject"]];
    if (![objects isKindOfClass:[NSDictionary class]] || ![[project objectForKey:@"isa"] isEqual:@"PBXProject"])
      [NSException raise:@"XcodeImport" format:@"Not a readable Xcode project: %@", path];
    NSString *settingsPath = [root stringByAppendingPathComponent:@"GNUstep/ProjectCenter.plist"];
    NSDictionary *settings = [NSDictionary dictionary];
    if ([[NSFileManager defaultManager] fileExistsAtPath:settingsPath])
    {
      settings = [NSDictionary dictionaryWithContentsOfFile:settingsPath];
      if (!settings) [NSException raise:@"XcodeImport" format:@"Invalid %@", settingsPath];
    }
    for (NSString *key in @[@"TargetName", @"BuildScript", @"Executable"])
      if ([settings objectForKey:key] && ![[settings objectForKey:key] isKindOfClass:[NSString class]])
        [NSException raise:@"XcodeImport" format:@"%@ must be a string in %@", key, settingsPath];
    NSMutableArray *targets = [NSMutableArray array];
    for (NSString *identifier in [project objectForKey:@"targets"])
    {
      NSDictionary *target = [objects objectForKey:identifier];
      if ([[target objectForKey:@"isa"] isEqual:@"PBXNativeTarget"] &&
          [[target objectForKey:@"productType"] isEqual:@"com.apple.product-type.application"] &&
          (![settings objectForKey:@"TargetName"] || [[target objectForKey:@"name"] isEqual:[settings objectForKey:@"TargetName"]]))
        [targets addObject:target];
    }
    NSDictionary *target = nil;
    if ([targets count] == 0)
    {
      /* No application: a framework, library or tool project opens with
       * one of those; Run follows the scheme. */
      NSMutableArray *others = [NSMutableArray array];
      for (NSString *identifier in [project objectForKey:@"targets"])
      {
        NSDictionary *other = [objects objectForKey:identifier];
        if (![other isKindOfClass:[NSDictionary class]] || IsTestTarget(other)) continue;
        if ([settings objectForKey:@"TargetName"]
            && ![[other objectForKey:@"name"] isEqual:[settings objectForKey:@"TargetName"]]) continue;
        [others addObject:other];
      }
      if ([others count] == 0)
      {
        if ([settings objectForKey:@"TargetName"])
          [NSException raise:@"XcodeImport" format:@"The project has no target named %@ (TargetName in %@).",
                       [settings objectForKey:@"TargetName"], settingsPath];
        [NSException raise:@"XcodeImport" format:@"The project has no target to build, only tests."];
      }
      target = PreferredOtherTarget(others, [self schemesOfProjectAtPath:path],
                                    [SavedSelection(path) objectForKey:@"Scheme"]);
    }
    else
    {
      target = [targets count] == 1 ? [targets objectAtIndex:0]
        : PreferredApplicationTarget(targets, objects, project, root, [self schemesOfProjectAtPath:path],
                                     [SavedSelection(path) objectForKey:@"Scheme"]);
    }
    /* BuildScript and Executable may be build settings of the Linux target
     * by now. */
    settings = [self GNUstepSettingsOfProjectAtPath:path];
    if (![[target objectForKey:@"name"] isKindOfClass:[NSString class]] || ![[target objectForKey:@"name"] length])
      [NSException raise:@"XcodeImport" format:@"The target has no name."];
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    NSMutableDictionary *encodings = [NSMutableDictionary dictionary];
    NSMutableDictionary *indentations = [NSMutableDictionary dictionary];
    NSDictionary *mainGroup = ReadGroup([project objectForKey:@"mainGroup"], root, root, root, objects, paths,
                                        encodings, indentations, nil, [NSMutableSet set], [NSMutableSet setWithObject:path]);
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithObjectsAndKeys:
                                   path, PCXcodeProjectMarker, @"Application", @"PROJECT_TYPE",
                                   (SupportsGNUstep(target, objects, project, root) ? [target objectForKey:@"productName"] ?: [target objectForKey:@"name"] : [target objectForKey:@"name"]), @"PROJECT_NAME",
                                   [target objectForKey:@"name"], @"XCODE_TARGET", nil];
    /* The navigator shows Xcode's own group hierarchy. */
    NSArray *groups = [mainGroup objectForKey:@"Children"];
    [result setObject:(groups ? groups : [NSArray array]) forKey:@"XCODE_GROUPS"];
    /* The code editor reads and saves a file in the encoding Xcode keeps for it. */
    [result setObject:encodings forKey:@"XCODE_FILE_ENCODINGS"];
    [result setObject:indentations forKey:@"XCODE_FILE_INDENTATION"];
    for (NSString *key in @[@"CLASS_FILES", @"HEADER_FILES", @"OTHER_SOURCES", @"INTERFACES", @"IMAGES", @"OTHER_RESOURCES", @"SUPPORTING_FILES"])
      [result setObject:[NSMutableArray array] forKey:key];
    NSString *prefix = [root stringByAppendingString:@"/"];
    for (NSString *identifier in [[paths allKeys] sortedArrayUsingSelector:@selector(compare:)])
    {
      NSString *file = [paths objectForKey:identifier];
      /* SDK and build-product references are not editable project sources. */
      if (![[NSFileManager defaultManager] fileExistsAtPath:file]) continue;
      if ([file hasPrefix:prefix]) file = [file substringFromIndex:[prefix length]];
      NSString *extension = [[file pathExtension] lowercaseString];
      NSString *key = @"OTHER_RESOURCES";
      if ([@[@"m", @"mm"] containsObject:extension]) key = @"CLASS_FILES";
      else if ([@[@"h", @"hpp"] containsObject:extension]) key = @"HEADER_FILES";
      else if ([@[@"c", @"cc", @"cpp", @"swift"] containsObject:extension]) key = @"OTHER_SOURCES";
      else if ([@[@"xib", @"nib", @"gorm", @"storyboard"] containsObject:extension]) key = @"INTERFACES";
      else if ([@[@"png", @"tiff", @"jpg", @"pdf", @"xcassets"] containsObject:extension]) key = @"IMAGES";
      if (![[result objectForKey:key] containsObject:file]) [[result objectForKey:key] addObject:file];
    }
    [[result objectForKey:@"SUPPORTING_FILES"] addObject:[[path lastPathComponent] stringByAppendingPathComponent:@"project.pbxproj"]];
    for (NSString *file in @[@"GNUmakefile", @"GNUstep/ProjectCenter.plist"])
      if ([[NSFileManager defaultManager] fileExistsAtPath:[root stringByAppendingPathComponent:file]])
        [[result objectForKey:@"SUPPORTING_FILES"] addObject:file];
    for (NSString *key in @[@"BuildScript", @"Executable"])
    {
      NSString *value = [settings objectForKey:key];
      if ([value length])
        [result setObject:([value isAbsolutePath] ? value : [[root stringByAppendingPathComponent:value] stringByStandardizingPath])
                   forKey:[@"XCODE_" stringByAppendingString:key]];
    }
    return result;
  }
  @catch (NSException *exception)
  {
    if (error) *error = [exception reason];
    return nil;
  }
}

+ (NSDictionary *)overviewOfProjectAtPath:(NSString *)path error:(NSString **)error
{
  NSDictionary *plist, *objects, *project;
  NSMutableArray *targets = [NSMutableArray array];
  NSMutableDictionary *overview = [NSMutableDictionary dictionary];
  NSMutableDictionary *paths = [NSMutableDictionary dictionary];

  if (error) *error = nil;
  path = [[path stringByExpandingTildeInPath] stringByStandardizingPath];
  if ([[path lastPathComponent] isEqual:@"project.pbxproj"])
    path = [path stringByDeletingLastPathComponent];
  plist = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"project.pbxproj"]];
  objects = [plist objectForKey:@"objects"];
  project = [objects objectForKey:[plist objectForKey:@"rootObject"]];
  if (![objects isKindOfClass:[NSDictionary class]] || ![[project objectForKey:@"isa"] isEqual:@"PBXProject"])
  {
    if (error) *error = [NSString stringWithFormat:@"Not a readable Xcode project: %@", path];
    return nil;
  }
  [overview setObject:[[path lastPathComponent] stringByDeletingPathExtension] forKey:@"Name"];
  [overview setObject:[plist objectForKey:@"rootObject"] forKey:@"Identifier"];
  ReadGroup([project objectForKey:@"mainGroup"], [path stringByDeletingLastPathComponent],
            [path stringByDeletingLastPathComponent], [path stringByDeletingLastPathComponent], objects,
            paths, nil, nil, nil, [NSMutableSet set], nil);
  if ([plist objectForKey:@"objectVersion"])
    [overview setObject:[plist objectForKey:@"objectVersion"] forKey:@"Format"];
  if ([project objectForKey:@"developmentRegion"])
    [overview setObject:[project objectForKey:@"developmentRegion"] forKey:@"DevelopmentRegion"];
  if ([[project objectForKey:@"knownRegions"] isKindOfClass:[NSArray class]])
    [overview setObject:[project objectForKey:@"knownRegions"] forKey:@"KnownRegions"];
  [overview setObject:ResolvedConfigurations(objects, project, nil, [path stringByDeletingLastPathComponent])
              forKey:@"Configurations"];

  for (NSString *identifier in [project objectForKey:@"targets"])
  {
    NSDictionary *target = [objects objectForKey:identifier];
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    NSMutableArray *phases = [NSMutableArray array];
    NSMutableArray *dependencies = [NSMutableArray array];
    NSString *isa = [target objectForKey:@"isa"];

    if (![target isKindOfClass:[NSDictionary class]]) continue;
    [entry setObject:(ObjectName(objects, identifier) ? ObjectName(objects, identifier) : identifier) forKey:@"Name"];
    [entry setObject:identifier forKey:@"Identifier"];
    [entry setObject:([isa isEqual:@"PBXNativeTarget"] ? @"Native"
                      : [isa isEqual:@"PBXAggregateTarget"] ? @"Aggregate"
                      : [isa isEqual:@"PBXLegacyTarget"] ? @"External" : (isa ? isa : @""))
              forKey:@"Kind"];
    if ([target objectForKey:@"productType"])
      [entry setObject:[target objectForKey:@"productType"] forKey:@"ProductType"];
    if ([target objectForKey:@"productName"])
      [entry setObject:[target objectForKey:@"productName"] forKey:@"ProductName"];
    [entry setObject:ResolvedConfigurations(objects, project, target, [path stringByDeletingLastPathComponent])
              forKey:@"Configurations"];
    for (NSString *phase in [target objectForKey:@"buildPhases"])
    {
      NSDictionary *description = Phase(objects, phase, paths);
      if (description) [phases addObject:description];
    }
    [entry setObject:phases forKey:@"Phases"];
    for (NSString *dependency in [target objectForKey:@"dependencies"])
    {
      NSString *name = ObjectName(objects, [[objects objectForKey:dependency] objectForKey:@"target"]);
      if (!name) name = [[objects objectForKey:dependency] objectForKey:@"name"];
      if ([name isKindOfClass:[NSString class]]) [dependencies addObject:name];
    }
    [entry setObject:dependencies forKey:@"Dependencies"];
    if ([target objectForKey:@"buildToolPath"])
      [entry setObject:[NSString stringWithFormat:@"%@ %@", [target objectForKey:@"buildToolPath"],
                        [target objectForKey:@"buildArgumentsString"] ? [target objectForKey:@"buildArgumentsString"] : @""]
                forKey:@"BuildTool"];
    [targets addObject:entry];
  }
  [overview setObject:targets forKey:@"Targets"];
  return overview;
}
// --- GNUstep settings and themes

static NSString *SettingsPath(NSString *path)
{
  path = [[path stringByExpandingTildeInPath] stringByStandardizingPath];
  if ([[path lastPathComponent] isEqual:@"project.pbxproj"])
  {
    path = [path stringByDeletingLastPathComponent];
  }
  return [[path stringByDeletingLastPathComponent]
          stringByAppendingPathComponent:@"GNUstep/ProjectCenter.plist"];
}

/* An OpenStep property list of strings, as the file is written by hand. */
static NSString *Quoted(NSString *string)
{
  NSMutableString *quoted = [NSMutableString stringWithString:string];

  [quoted replaceOccurrencesOfString:@"\\" withString:@"\\\\" options:0
                               range:NSMakeRange(0, [quoted length])];
  [quoted replaceOccurrencesOfString:@"\"" withString:@"\\\"" options:0
                               range:NSMakeRange(0, [quoted length])];
  [quoted replaceOccurrencesOfString:@"\n" withString:@"\\n" options:0
                               range:NSMakeRange(0, [quoted length])];
  return [NSString stringWithFormat:@"\"%@\"", quoted];
}

// --- Editing the Xcode project

/* project.pbxproj is edited as text, one entry at a time, so that the rest
 * of the file stays as Xcode wrote it. */

static NSUInteger SkipQuoted(NSString *text, NSUInteger i, NSUInteger end)
{
  for (i++; i < end; i++)
  {
    unichar c = [text characterAtIndex:i];

    if (c == '\\') i++;
    else if (c == '"') return i + 1;
  }
  return end;
}

/* Skips white space and comments. */
static NSUInteger SkipSpace(NSString *text, NSUInteger i, NSUInteger end)
{
  while (i < end)
  {
    unichar c = [text characterAtIndex:i];
    unichar next = i + 1 < end ? [text characterAtIndex:i + 1] : 0;

    if (c == ' ' || c == '\t' || c == '\n' || c == '\r')
    {
      i++;
    }
    else if (c == '/' && (next == '*' || next == '/'))
    {
      NSRange close = [text rangeOfString:(next == '*' ? @"*/" : @"\n") options:0
                                    range:NSMakeRange(i + 2, end - i - 2)];

      i = close.location == NSNotFound ? end : NSMaxRange(close);
    }
    else
    {
      break;
    }
  }
  return i;
}

/* The end of the value (or key) that starts at i. */
static NSUInteger ValueEnd(NSString *text, NSUInteger i, NSUInteger end)
{
  NSInteger depth = 0;

  while (i < end)
  {
    unichar c = [text characterAtIndex:i];

    if (c == '"')
    {
      i = SkipQuoted(text, i, end);
    }
    else if (c == '{' || c == '(')
    {
      depth++;
      i++;
    }
    else if (c == '}' || c == ')')
    {
      if (depth == 0) return i;
      depth--;
      i++;
    }
    else if (c == '/' && i + 1 < end && ([text characterAtIndex:i + 1] == '*'
                                         || [text characterAtIndex:i + 1] == '/'))
    {
      if (depth == 0) return i;
      i = SkipSpace(text, i, end);
    }
    else if (depth == 0 && (c == ';' || c == '=' || c == ',' || c == ' ' || c == '\t'
                            || c == '\n'))
    {
      return i;
    }
    else
    {
      i++;
    }
  }
  return end;
}

/* The entries `key = value;` of the dictionary whose contents run from start
 * to end: [{Key, Line (the whole line), Value}], as NSValue ranges. */
static NSArray *Entries(NSString *text, NSUInteger start, NSUInteger end)
{
  NSMutableArray *entries = [NSMutableArray array];
  NSUInteger     i = SkipSpace(text, start, end);

  while (i < end && [text characterAtIndex:i] != '}')
  {
    NSUInteger keyEnd = ValueEnd(text, i, end);
    NSString   *key = [text substringWithRange:NSMakeRange(i, keyEnd - i)];
    NSUInteger valueStart, valueEnd, lineStart, lineEnd;

    if ([key hasPrefix:@"\""])
    {
      @try { key = [key propertyList]; } @catch (NSException *exception) { key = nil; }
    }
    valueStart = SkipSpace(text, keyEnd, end);
    if (valueStart >= end || [text characterAtIndex:valueStart] != '=') break;
    valueStart = SkipSpace(text, valueStart + 1, end);
    valueEnd = ValueEnd(text, valueStart, end);
    lineEnd = SkipSpace(text, valueEnd, end);
    if (lineEnd >= end || [text characterAtIndex:lineEnd] != ';') break;
    lineEnd++;
    lineStart = [text rangeOfString:@"\n" options:NSBackwardsSearch
                              range:NSMakeRange(0, i)].location;
    lineStart = lineStart == NSNotFound ? 0 : lineStart + 1;
    if (lineEnd < end && [text characterAtIndex:lineEnd] == '\n') lineEnd++;
    [entries addObject:[NSDictionary dictionaryWithObjectsAndKeys:
                        (key ? key : @""), @"Key",
                        [NSValue valueWithRange:NSMakeRange(lineStart, lineEnd - lineStart)], @"Line",
                        [NSValue valueWithRange:NSMakeRange(i, keyEnd - i)], @"KeyRange",
                        [NSValue valueWithRange:NSMakeRange(valueStart, valueEnd - valueStart)], @"Value",
                        nil]];
    i = SkipSpace(text, lineEnd, end);
  }
  return entries;
}

static NSDictionary *Entry(NSArray *entries, NSString *key)
{
  for (NSDictionary *entry in entries)
  {
    if ([[entry objectForKey:@"Key"] isEqual:key]) return entry;
  }
  return nil;
}

/* The contents of the dictionary value of an entry, inside its braces. */
static NSRange DictionaryContents(NSString *text, NSDictionary *entry)
{
  NSRange value = [[entry objectForKey:@"Value"] rangeValue];

  if (value.length < 2 || [text characterAtIndex:value.location] != '{')
  {
    return NSMakeRange(NSNotFound, 0);
  }
  return NSMakeRange(value.location + 1, value.length - 2);
}

static NSRange ObjectsContents(NSString *text)
{
  NSUInteger   start = SkipSpace(text, 0, [text length]);
  NSUInteger   end;

  if (start >= [text length] || [text characterAtIndex:start] != '{')
  {
    return NSMakeRange(NSNotFound, 0);
  }
  end = ValueEnd(text, start, [text length]);
  return DictionaryContents(text, Entry(Entries(text, start + 1, end), @"objects"));
}

static NSDictionary *ObjectEntry(NSString *text, NSString *identifier)
{
  NSRange objects = ObjectsContents(text);
  if (objects.location == NSNotFound) return nil;
  return Entry(Entries(text, objects.location, NSMaxRange(objects)), identifier);
}

static NSRange ObjectContents(NSString *text, NSString *identifier)
{
  return DictionaryContents(text, ObjectEntry(text, identifier));
}

/* A value as Xcode writes it: bare when it can be, else quoted. */
static NSString *PBXValue(NSString *value)
{
  static NSCharacterSet *bare = nil;

  if (bare == nil)
  {
    bare = [[[NSCharacterSet characterSetWithCharactersInString:
              @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$/:."]
             invertedSet] retain];
  }
  if ([value length] && [value rangeOfCharacterFromSet:bare].location == NSNotFound
      && [value rangeOfString:@"//"].location == NSNotFound)
  {
    return value;
  }
  return Quoted(value);
}

/* Sets (or, with nil, removes) the entry `key` of the dictionary whose
 * contents are `contents`. New entries go in Xcode's order, sorted by key. */
static void SetEntry(NSMutableString *text, NSRange contents, NSString *key, NSString *value)
{
  NSArray      *entries = Entries(text, contents.location, NSMaxRange(contents));
  NSDictionary *entry = Entry(entries, key);
  NSString     *indent;
  NSUInteger   at;

  if (entry)
  {
    if (value)
      [text replaceCharactersInRange:[[entry objectForKey:@"Value"] rangeValue] withString:PBXValue(value)];
    else
      [text deleteCharactersInRange:[[entry objectForKey:@"Line"] rangeValue]];
    return;
  }
  if (value == nil) return;
  if ([entries count])
  {
    NSRange line = [[[entries objectAtIndex:0] objectForKey:@"Line"] rangeValue];

    indent = [text substringWithRange:NSMakeRange(line.location,
              [[[entries objectAtIndex:0] objectForKey:@"KeyRange"] rangeValue].location - line.location)];
    at = NSMaxRange([[[entries lastObject] objectForKey:@"Line"] rangeValue]);
    for (entry in entries)
    {
      if ([[entry objectForKey:@"Key"] compare:key] == NSOrderedDescending)
      {
        at = [[entry objectForKey:@"Line"] rangeValue].location;
        break;
      }
    }
  }
  else
  {
    /* An empty dictionary: one level deeper than its closing brace. */
    at = [text rangeOfString:@"\n" options:NSBackwardsSearch
                       range:NSMakeRange(0, NSMaxRange(contents))].location;
    if (at == NSNotFound || at < contents.location)
    {
      [text replaceCharactersInRange:contents withString:[NSString stringWithFormat:@" %@ = %@; ",
                                                          PBXValue(key), PBXValue(value)]];
      return;
    }
    at++;
    indent = [[text substringWithRange:NSMakeRange(at, NSMaxRange(contents) - at)]
              stringByAppendingString:@"\t"];
  }
  [text insertString:[NSString stringWithFormat:@"%@%@ = %@;\n", indent, PBXValue(key), PBXValue(value)]
             atIndex:at];
}

static NSString *PBXProjectFile(NSString *path)
{
  path = [[path stringByExpandingTildeInPath] stringByStandardizingPath];
  if ([[path lastPathComponent] isEqual:@"project.pbxproj"]) return path;
  return [path stringByAppendingPathComponent:@"project.pbxproj"];
}

/* Applies `edit` to the text of project.pbxproj and writes it, when the
 * result is still a property list. */
static BOOL EditProject(NSString *path, NSString **error, BOOL (^edit)(NSMutableString *))
{
  NSString        *file = PBXProjectFile(path);
  NSMutableString *text = [NSMutableString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding
                                                              error:NULL];
  NSString        *original = [[text copy] autorelease];
  id              plist = nil;

  if (error) *error = nil;
  if (text == nil)
  {
    if (error) *error = [NSString stringWithFormat:@"Cannot read %@.", file];
    return NO;
  }
  @try
  {
    if (!edit(text))
    {
      if (error) *error = [NSString stringWithFormat:@"%@ does not have the expected entries.", file];
      return NO;
    }
    if ([text isEqual:original]) return YES;
    plist = [text propertyList];
  }
  @catch (NSException *exception)
  {
    plist = nil;
  }
  if (![plist isKindOfClass:[NSDictionary class]])
  {
    if (error) *error = [NSString stringWithFormat:@"Editing %@ failed; it was left unchanged.", file];
    return NO;
  }
  if (![[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] isEqual:original])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ changed on disk. Try the edit again.", file];
    return NO;
  }
  if (![text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL])
  {
    if (error) *error = [NSString stringWithFormat:@"Cannot write %@.", file];
    return NO;
  }
  [[NSNotificationCenter defaultCenter] postNotificationName:PCConditionalCompilationSettingsDidChangeNotification
                                                       object:[file stringByDeletingLastPathComponent]];
  return YES;
}

// --- File target membership

static NSString *MembershipPhaseType(NSString *file, NSDictionary *reference)
{
  NSString *extension = [[file pathExtension] lowercaseString];
  NSString *type = reference[@"explicitFileType"] ?: reference[@"lastKnownFileType"];

  if ([type isEqual:@"wrapper.pb-project"] || [extension isEqual:@"xcodeproj"]) return nil;
  if ([@[@"h", @"hh", @"hpp", @"hxx"] containsObject:extension] || [type hasSuffix:@".h"])
    return @"PBXHeadersBuildPhase";
  if ([@[@"c", @"cc", @"cpp", @"cxx", @"m", @"mm", @"swift", @"s", @"metal", @"mig",
         /* Lex and yacc files, which are made into a source. */
         @"l", @"lm", @"lmm", @"lpp", @"lxx", @"y", @"ym", @"ymm", @"ypp", @"yxx"] containsObject:extension]
      || [type isEqual:@"sourcecode.lex"] || [type isEqual:@"sourcecode.yacc"])
    return @"PBXSourcesBuildPhase";
  if ([@[@"a", @"dylib", @"framework", @"xcframework", @"tbd"] containsObject:extension])
    return @"PBXFrameworksBuildPhase";
  return @"PBXResourcesBuildPhase";
}

static NSDictionary *MembershipFile(NSDictionary *plist, NSString *projectPath, NSString *file)
{
  NSDictionary *objects = plist[@"objects"];
  if (![objects isKindOfClass:[NSDictionary class]]) return nil;
  NSDictionary *project = objects[plist[@"rootObject"] ?: @""];
  if (![project isKindOfClass:[NSDictionary class]] || ![project[@"isa"] isEqual:@"PBXProject"]) return nil;
  NSString *root = [PBXProjectFile(projectPath) stringByDeletingLastPathComponent];
  root = [root stringByDeletingLastPathComponent];
  NSMutableDictionary *paths = [NSMutableDictionary dictionary];
  NSMutableSet *identifiers = [NSMutableSet set];

  ReadGroup(project[@"mainGroup"], root, root, root, objects, paths, nil, nil, nil,
            [NSMutableSet set], nil);
  file = [file stringByStandardizingPath];
  for (NSString *identifier in paths)
    if ([paths[identifier] isEqual:file]) [identifiers addObject:identifier];
  if ([identifiers count] != 1) return nil;

  NSString *identifier = [identifiers anyObject];
  NSString *phaseType = MembershipPhaseType(file, objects[identifier]);
  if (!phaseType) return nil;
  NSRange slash = [identifier rangeOfString:@"/"];
  if (slash.location != NSNotFound)
  {
    return @{@"Group": [identifier substringToIndex:slash.location],
             @"RelativePath": [identifier substringFromIndex:NSMaxRange(slash)],
             @"PhaseType": phaseType};
  }
  /* The build phase holds the variant group, which includes all locales. */
  for (NSString *group in objects)
  {
    NSDictionary *node = objects[group];
    if ([node[@"isa"] isEqual:@"PBXVariantGroup"] && [node[@"children"] containsObject:identifier])
      return @{@"Reference": group, @"PhaseType": @"PBXResourcesBuildPhase", @"Localized": @YES};
  }
  if (![objects[identifier][@"isa"] isEqual:@"PBXFileReference"]) return nil;
  return @{@"Reference": identifier, @"PhaseType": phaseType};
}

static NSDictionary *MembershipOfTarget(NSDictionary *file, NSDictionary *objects,
                                        NSArray *targets, NSString *identifier)
{
  NSDictionary *target = objects[identifier];
  if (![target[@"isa"] isEqual:@"PBXNativeTarget"]) return nil;
  NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:
                               @{@"Name": target[@"name"] ?: identifier, @"Identifier": identifier}];
  NSString *group = file[@"Group"], *relative = file[@"RelativePath"];
  BOOL editable = YES, member = NO;
  NSString *detail = nil;

  if (group)
  {
    BOOL ownsGroup = [target[@"fileSystemSynchronizedGroups"] containsObject:group];
    member = ownsGroup;
    row[@"DefaultMember"] = @(ownsGroup);
    for (NSString *exception in objects[group][@"exceptions"])
    {
      NSDictionary *entry = objects[exception];
      if ([entry[@"isa"] isEqual:@"PBXFileSystemSynchronizedBuildFileExceptionSet"]
          && [entry[@"target"] isEqual:identifier])
      {
        if (row[@"Exception"])
        {
          editable = NO;
          detail = @"Multiple synchronized folder exceptions for this target";
        }
        row[@"Exception"] = exception;
        for (NSString *path in entry[@"membershipExceptions"])
        {
          if ([path isEqual:relative]) member = !ownsGroup;
          else if ([relative hasPrefix:[path stringByAppendingString:@"/"]])
          {
            member = !ownsGroup;
            editable = NO;
            detail = @"Membership is inherited from a folder exception";
          }
        }
      }
      if ([entry[@"isa"] isEqual:@"PBXFileSystemSynchronizedGroupBuildPhaseMembershipExceptionSet"]
          && [target[@"buildPhases"] containsObject:entry[@"buildPhase"]]
          && [entry[@"membershipExceptions"] containsObject:relative])
      {
        row[@"PhaseException"] = @YES;
        editable = NO;
      }
    }
    if ([row[@"PhaseException"] boolValue])
      detail = @"Synchronized folder with a build phase override";
    else if (!detail)
      detail = @"Synchronized folder";
  }
  else
  {
    NSString *reference = file[@"Reference"];
    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *phaseID in target[@"buildPhases"])
    {
      NSDictionary *phase = objects[phaseID];
      NSMutableArray *entries = [NSMutableArray array];
      BOOL preferred = [phase[@"isa"] isEqual:file[@"PhaseType"]] && !row[@"Phase"];

      for (NSString *entry in phase[@"files"])
        if ([objects[entry][@"fileRef"] isEqual:reference]) [entries addObject:entry];
      if (preferred) row[@"Phase"] = phaseID;
      if ([entries count])
      {
        matches[phaseID] = entries;
        [names addObject:phase[@"name"] ?: PhaseKind(phase[@"isa"])];
      }
      if ([entries count] || preferred)
        for (NSString *other in targets)
          if (![other isEqual:identifier] && [objects[other][@"buildPhases"] containsObject:phaseID])
            editable = NO;
    }
    member = [matches count] > 0;
    row[@"Entries"] = matches;
    if (!editable) detail = @"Shared build phase";
    else if ([file[@"Localized"] boolValue]) detail = @"All localizations";
    else if ([names count]) detail = [names componentsJoinedByString:@", "];
  }
  row[@"Member"] = @(member);
  row[@"Editable"] = @(editable);
  if (detail) row[@"Detail"] = detail;
  return row;
}

/* Add or remove one identifier/path in a list, preserving other entries
 * and their comments. An absent key is an empty list. */
static BOOL ChangeArrayMember(NSMutableString *text, NSString *object, NSString *key,
                              NSString *member, BOOL include)
{
  NSRange contents = ObjectContents(text, object);
  NSDictionary *entry;
  NSRange value;
  NSUInteger i, end;

  if (contents.location == NSNotFound) return NO;
  entry = Entry(Entries(text, contents.location, NSMaxRange(contents)), key);
  if (!entry)
  {
    if (include)
      [text insertString:[NSString stringWithFormat:@"\n\t\t\t%@ = (%@,); ", key, PBXValue(member)]
                 atIndex:contents.location];
    return YES;
  }
  value = [entry[@"Value"] rangeValue];
  if (value.length < 2 || [text characterAtIndex:value.location] != '(') return NO;
  end = NSMaxRange(value) - 1;
  for (i = SkipSpace(text, value.location + 1, end); i < end;)
  {
    NSUInteger tokenEnd = ValueEnd(text, i, end);
    if (tokenEnd == i) return NO;
    NSString *token = [text substringWithRange:NSMakeRange(i, tokenEnd - i)];
    NSUInteger delimiter = SkipSpace(text, tokenEnd, end);
    if (delimiter < end && [text characterAtIndex:delimiter] != ',') return NO;
    if ([token hasPrefix:@"\""]) token = [token propertyList];
    if ([token isEqual:member])
    {
      if (!include)
        [text deleteCharactersInRange:NSMakeRange(i, MIN(delimiter + 1, end) - i)];
      return YES;
    }
    i = SkipSpace(text, MIN(delimiter + 1, end), end);
  }
  if (include)
  {
    BOOL multiline = [text characterAtIndex:value.location + 1] == '\n';
    [text insertString:[NSString stringWithFormat:@"%@%@,", multiline ? @"\n\t\t\t\t" : @" ", PBXValue(member)]
               atIndex:value.location + 1];
  }
  return YES;
}

static NSString *InsertMembershipObject(NSMutableString *text, NSDictionary *objects,
                                        NSString *isa, NSString *fields)
{
  NSRange contents = ObjectsContents(text);
  if (contents.location == NSNotFound) return nil;
  NSString *identifier;
  do
  {
    NSString *uuid = [[[[NSUUID UUID] UUIDString] componentsSeparatedByString:@"-"] componentsJoinedByString:@""];
    identifier = [uuid substringToIndex:24];
  }
  while (objects[identifier] || ObjectEntry(text, identifier));
  NSUInteger at = contents.location;
  for (NSString *sibling in objects)
  {
    if (![objects[sibling][@"isa"] isEqual:isa]) continue;
    NSDictionary *entry = ObjectEntry(text, sibling);
    if (!entry) continue;
    NSRange value = [entry[@"Value"] rangeValue];
    NSUInteger end = SkipSpace(text, NSMaxRange(value), NSMaxRange(contents));
    if (end < NSMaxRange(contents) && [text characterAtIndex:end] == ';') at = end + 1;
    break;
  }
  [text insertString:[NSString stringWithFormat:@"\n\t\t%@ = {isa = %@; %@};", identifier, isa, fields]
             atIndex:at];
  return identifier;
}

static BOOL RemoveMembershipObject(NSMutableString *text, NSString *identifier)
{
  NSDictionary *entry = ObjectEntry(text, identifier);
  if (!entry) return NO;
  NSRange value = [entry[@"Value"] rangeValue];
  NSRange key = [entry[@"KeyRange"] rangeValue];
  NSUInteger end = SkipSpace(text, NSMaxRange(value), [text length]);
  if (end >= [text length] || [text characterAtIndex:end] != ';') return NO;
  NSRange line = [entry[@"Line"] rangeValue];
  NSUInteger start = key.location;
  if ([[[text substringWithRange:NSMakeRange(line.location, start - line.location)]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length] == 0)
    start = line.location;
  [text deleteCharactersInRange:NSMakeRange(start, NSMaxRange(line) - start)];
  return YES;
}

/* The membership rows of a file for every native target, from a parsed project. */
static NSArray *MembershipOfFile(NSDictionary *plist, NSString *path, NSString *file)
{
  NSDictionary *reference = MembershipFile(plist, path, file);
  if (!reference) return nil;
  NSDictionary *objects = plist[@"objects"];
  NSArray *targets = objects[plist[@"rootObject"]][@"targets"];
  NSMutableArray *rows = [NSMutableArray array];
  for (NSString *target in targets)
  {
    NSDictionary *row = MembershipOfTarget(reference, objects, targets, target);
    if (row) [rows addObject:row];
  }
  return rows;
}

/* Makes file a member of target or not, in the text of project.pbxproj. */
static BOOL SetMembership(NSMutableString *text, NSString *path, NSString *file,
                          BOOL member, NSString *target)
{
  NSDictionary *plist = [text propertyList];
  NSDictionary *reference = MembershipFile(plist, path, file);
  NSDictionary *objects = plist[@"objects"];
  NSArray *targets = objects[plist[@"rootObject"] ?: @""][@"targets"];
  if (!reference || ![targets containsObject:target]) return NO;
  NSDictionary *row = MembershipOfTarget(reference, objects, targets, target);
  if (!row || ![row[@"Editable"] boolValue]) return NO;
  if ([row[@"Member"] boolValue] == member) return YES;

  NSString *group = reference[@"Group"];
  if (group)
  {
    NSString *exception = row[@"Exception"];
    if (!exception)
    {
      exception = InsertMembershipObject(text, objects, @"PBXFileSystemSynchronizedBuildFileExceptionSet",
                                         [NSString stringWithFormat:@"target = %@; ", PBXValue(target)]);
      if (!exception || !ChangeArrayMember(text, group, @"exceptions", exception, YES)) return NO;
    }
    BOOL exceptionNeeded = member != [row[@"DefaultMember"] boolValue];
    return ChangeArrayMember(text, exception, @"membershipExceptions", reference[@"RelativePath"], exceptionNeeded);
  }
  if (member)
  {
    NSString *phase = row[@"Phase"];
    if (!phase)
    {
      phase = InsertMembershipObject(text, objects, reference[@"PhaseType"],
                                     @"buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; ");
      if (!phase || !ChangeArrayMember(text, target, @"buildPhases", phase, YES)) return NO;
    }
    NSString *entry = InsertMembershipObject(text, objects, @"PBXBuildFile",
                                            [NSString stringWithFormat:@"fileRef = %@; ", PBXValue(reference[@"Reference"])]);
    return entry && ChangeArrayMember(text, phase, @"files", entry, YES);
  }

  NSDictionary *matches = row[@"Entries"];
  NSMutableSet *removed = [NSMutableSet set];
  for (NSString *phase in matches)
    for (NSString *entry in matches[phase])
    {
      if (!ChangeArrayMember(text, phase, @"files", entry, NO)) return NO;
      [removed addObject:entry];
    }
  for (NSString *object in objects)
    if (!matches[object] && [objects[object][@"files"] isKindOfClass:[NSArray class]])
      [removed minusSet:[NSSet setWithArray:objects[object][@"files"]]];
  for (NSString *entry in removed)
    if (!RemoveMembershipObject(text, entry)) return NO;
  return YES;
}

+ (NSArray *)targetMembershipOfFile:(NSString *)file inProjectAtPath:(NSString *)path
{
  if (![path length] || ![file length]) return nil;
  return MembershipOfFile([NSDictionary dictionaryWithContentsOfFile:PBXProjectFile(path)], path, file);
}

+ (NSArray *)targetMembershipOfFiles:(NSArray *)files inProjectAtPath:(NSString *)path
{
  if (![path length] || ![files count]) return nil;
  NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:PBXProjectFile(path)];
  NSMutableArray *result = [NSMutableArray array];
  for (NSString *file in files)
  {
    NSArray *rows = [file length] ? MembershipOfFile(plist, path, file) : nil;
    [result addObject:rows ?: (id)[NSNull null]];
  }
  return result;
}

+ (BOOL)setFile:(NSString *)file member:(BOOL)member ofTarget:(NSString *)target
  inProjectAtPath:(NSString *)path error:(NSString **)error
{
  if (![file length] || ![path length] || ![target length]) return NO;
  return EditProject(path, error, ^BOOL(NSMutableString *text) {
    return SetMembership(text, path, file, member, target);
  });
}

+ (BOOL)setFiles:(NSArray *)files member:(BOOL)member ofTarget:(NSString *)target
  inProjectAtPath:(NSString *)path error:(NSString **)error
{
  if (![files count] || ![path length] || ![target length]) return NO;
  return EditProject(path, error, ^BOOL(NSMutableString *text) {
    for (NSString *file in files)
      if (![file length] || !SetMembership(text, path, file, member, target)) return NO;
    return YES;
  });
}

/* An Info.plist value as XML. */
static NSString *XMLEscaped(NSString *string)
{
  NSMutableString *escaped = [NSMutableString stringWithString:string];

  [escaped replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0
                                range:NSMakeRange(0, [escaped length])];
  [escaped replaceOccurrencesOfString:@"<" withString:@"&lt;" options:0
                                range:NSMakeRange(0, [escaped length])];
  [escaped replaceOccurrencesOfString:@">" withString:@"&gt;" options:0
                                range:NSMakeRange(0, [escaped length])];
  return escaped;
}

static id PropertyListOfString(NSString *text)
{
  NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];

  return data ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable
                                                           format:NULL error:NULL] : nil;
}

+ (BOOL)setBuildSetting:(NSString *)key
                     to:(NSString *)value
       inConfigurations:(NSArray *)identifiers
        ofProjectAtPath:(NSString *)path
                  error:(NSString **)error
{
  return [self setBuildSettings:[NSDictionary dictionaryWithObject:(value ? (id)value : (id)[NSNull null]) forKey:key]
               inConfigurations:identifiers ofProjectAtPath:path error:error];
}

+ (BOOL)setBuildSettings:(NSDictionary *)values
        inConfigurations:(NSArray *)identifiers
         ofProjectAtPath:(NSString *)path
                   error:(NSString **)error
{
  return EditProject(path, error, ^BOOL (NSMutableString *text) {
    for (NSString *identifier in identifiers)
    {
      for (NSString *key in values)
      {
        NSRange      object = ObjectContents(text, identifier);
        NSDictionary *settings;
        id           value = [values objectForKey:key];

        if (object.location == NSNotFound) return NO;
        settings = Entry(Entries(text, object.location, NSMaxRange(object)), @"buildSettings");
        if (settings == nil || DictionaryContents(text, settings).location == NSNotFound) return NO;
        SetEntry(text, DictionaryContents(text, settings), key, [value isKindOfClass:[NSString class]] ? value : nil);
      }
    }
    return YES;
  });
}

+ (BOOL)setAttribute:(NSString *)key
                  to:(NSString *)value
            ofObject:(NSString *)identifier
     ofProjectAtPath:(NSString *)path
               error:(NSString **)error
{
  return EditProject(path, error, ^BOOL (NSMutableString *text) {
    NSRange object = ObjectContents(text, identifier);

    if (object.location == NSNotFound) return NO;
    SetEntry(text, object, key, value);
    return YES;
  });
}

+ (BOOL)setInfoValue:(NSString *)value
              forKey:(NSString *)key
              inFile:(NSString *)file
               error:(NSString **)error
{
  NSString            *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding
                                                           error:NULL];
  NSDictionary        *original = text ? PropertyListOfString(text) : nil;
  NSMutableDictionary *expected;
  NSMutableString     *edited = nil;
  NSData              *data;

  if (error) *error = nil;
  if (![original isKindOfClass:[NSDictionary class]])
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not a readable property list.", file];
    return NO;
  }
  expected = [NSMutableDictionary dictionaryWithDictionary:original];
  if (value) [expected setObject:value forKey:key];
  else [expected removeObjectForKey:key];
  if ([expected isEqual:original]) return YES;

  if ([text rangeOfString:@"<plist"].location != NSNotFound)
  {
    /* Edit the XML in place, so the rest stays as written. */
    NSString            *pattern = [NSString stringWithFormat:
                                    @"^([ \\t]*)<key>%@</key>\\s*<string>([^<]*)</string>[ \\t]*\\n?",
                                    [NSRegularExpression escapedPatternForString:XMLEscaped(key)]];
    NSRegularExpression *expression = [NSRegularExpression regularExpressionWithPattern:pattern
                                       options:NSRegularExpressionAnchorsMatchLines error:NULL];
    NSArray             *matches = [expression matchesInString:text options:0
                                                         range:NSMakeRange(0, [text length])];

    edited = [NSMutableString stringWithString:text];
    if ([matches count] == 1)
    {
      NSTextCheckingResult *match = [matches objectAtIndex:0];

      if (value) [edited replaceCharactersInRange:[match rangeAtIndex:2] withString:XMLEscaped(value)];
      else [edited deleteCharactersInRange:[match range]];
    }
    else if ([matches count] == 0 && value)
    {
      NSRange              close = [edited rangeOfString:@"</dict>" options:NSBackwardsSearch];
      NSTextCheckingResult *first = [[NSRegularExpression regularExpressionWithPattern:@"^([ \\t]*)<key>"
                                      options:NSRegularExpressionAnchorsMatchLines error:NULL]
                                     firstMatchInString:edited options:0
                                                  range:NSMakeRange(0, [edited length])];
      NSString             *indent = first ? [edited substringWithRange:[first rangeAtIndex:1]] : @"\t";
      NSUInteger           at;

      if (close.location != NSNotFound)
      {
        at = [edited rangeOfString:@"\n" options:NSBackwardsSearch
                             range:NSMakeRange(0, close.location)].location;
        at = at == NSNotFound ? close.location : at + 1;
        [edited insertString:[NSString stringWithFormat:@"%@<key>%@</key>\n%@<string>%@</string>\n",
                              indent, XMLEscaped(key), indent, XMLEscaped(value)]
                     atIndex:at];
      }
    }
    if (![PropertyListOfString(edited) isEqual:expected]) edited = nil;
  }
  data = edited ? [edited dataUsingEncoding:NSUTF8StringEncoding]
    : [NSPropertyListSerialization dataWithPropertyList:expected format:NSPropertyListXMLFormat_v1_0
                                                options:0 error:NULL];
  if (data == nil || ![data writeToFile:file atomically:YES])
  {
    if (error) *error = [NSString stringWithFormat:@"Cannot write %@.", file];
    return NO;
  }
  return YES;
}

// --- GNUstep settings

+ (NSDictionary *)_sidecarSettingsOfProjectAtPath:(NSString *)path
{
  NSDictionary *settings = [NSDictionary dictionaryWithContentsOfFile:SettingsPath(path)];

  return [settings isKindOfClass:[NSDictionary class]] ? settings : [NSDictionary dictionary];
}

/* The settings kept as build settings of the Linux target. */
static NSDictionary *TargetGNUstepKeys(void)
{
  return @{@"BuildScript": @"GNUSTEP_BUILD_SCRIPT", @"Executable": @"GNUSTEP_EXECUTABLE"};
}


+ (NSDictionary *)GNUstepSettingsOfProjectAtPath:(NSString *)path
{
  NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithDictionary:
                                   [self _sidecarSettingsOfProjectAtPath:path]];
  NSDictionary        *keys = TargetGNUstepKeys();
  PCXcodeTarget       *target = [PCXcodeTarget GNUstepTargetOfOverview:[self overviewOfProjectAtPath:path error:NULL]];

  /* A value of the Linux target wins over one GNUstep/ProjectCenter.plist
   * still has from before. */
  for (NSString *key in keys)
  {
    NSString *value = [target buildSetting:[keys objectForKey:key]];

    if ([value length]) [settings setObject:value forKey:key];
  }
  return settings;
}

/* A value as an OpenStep property list, indented as the file's top level
 * entries are: strings quoted, arrays and dictionaries one entry a line,
 * dictionaries sorted. */
static NSString *PropertyListText(id value, NSString *indent)
{
  NSMutableString *text;
  NSString        *inner = [indent stringByAppendingString:@"    "];
  NSUInteger      i = 0;

  if ([value isKindOfClass:[NSArray class]])
  {
    if ([value count] == 0) return @"()";
    text = [NSMutableString stringWithString:@"(\n"];
    for (id item in value)
    {
      [text appendFormat:@"%@%@%@\n", inner, PropertyListText(item, inner), ++i < [value count] ? @"," : @""];
    }
    [text appendFormat:@"%@)", indent];
    return text;
  }
  if ([value isKindOfClass:[NSDictionary class]])
  {
    if ([value count] == 0) return @"{}";
    text = [NSMutableString stringWithString:@"{\n"];
    for (NSString *key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
    {
      [text appendFormat:@"%@%@ = %@;\n", inner, key, PropertyListText([value objectForKey:key], inner)];
    }
    [text appendFormat:@"%@}", indent];
    return text;
  }
  return Quoted([value description]);
}

+ (BOOL)setGNUstepSetting:(NSString *)value
                   forKey:(NSString *)key
         ofProjectAtPath:(NSString *)path
                    error:(NSString **)error
{
  NSString      *setting = [TargetGNUstepKeys() objectForKey:key];
  PCXcodeTarget *target = setting ? [PCXcodeTarget GNUstepTargetOfOverview:[self overviewOfProjectAtPath:path error:NULL]]
                                  : nil;

  if (target)
  {
    /* Into the Linux target; then out of ProjectCenter.plist, if it was
     * there. */
    if (![target setBuildSetting:setting to:value ofProjectAtPath:path error:error]) return NO;
    if ([[self _sidecarSettingsOfProjectAtPath:path] objectForKey:key] == nil) return YES;
    return [self setGNUstepValue:nil forKey:key ofProjectAtPath:path error:error];
  }
  return [self setGNUstepValue:value forKey:key ofProjectAtPath:path error:error];
}

+ (BOOL)setGNUstepValue:(id)value
                 forKey:(NSString *)key
        ofProjectAtPath:(NSString *)path
                  error:(NSString **)error
{
  NSFileManager       *fm = [NSFileManager defaultManager];
  NSString            *file = SettingsPath(path);
  NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithDictionary:
                                   [self _sidecarSettingsOfProjectAtPath:path]];
  NSMutableString     *text = [NSMutableString stringWithString:@"{\n"];

  if (error) *error = nil;
  if ([fm fileExistsAtPath:file] && [NSDictionary dictionaryWithContentsOfFile:file] == nil)
  {
    if (error) *error = [NSString stringWithFormat:@"%@ is not a valid property list.", file];
    return NO;
  }
  if ([value isKindOfClass:[NSString class]] ? [value length] > 0 : [value count] > 0)
  {
    [settings setObject:value forKey:key];
  }
  else
  {
    [settings removeObjectForKey:key];
  }
  if ([settings count] == 0)
  {
    if ([fm fileExistsAtPath:file] && ![fm removeItemAtPath:file error:NULL])
    {
      if (error) *error = [NSString stringWithFormat:@"Cannot remove %@.", file];
      return NO;
    }
    /* The GNUstep folder too, when nothing else is in it. */
    if ([[fm contentsOfDirectoryAtPath:[file stringByDeletingLastPathComponent] error:NULL] count] == 0)
    {
      [fm removeItemAtPath:[file stringByDeletingLastPathComponent] error:NULL];
    }
    return YES;
  }
  for (NSString *name in [[settings allKeys] sortedArrayUsingSelector:@selector(compare:)])
  {
    [text appendFormat:@"    %@ = %@;\n", name, PropertyListText([settings objectForKey:name], @"    ")];
  }
  [text appendString:@"}\n"];
  [fm createDirectoryAtPath:[file stringByDeletingLastPathComponent]
withIntermediateDirectories:YES attributes:nil error:NULL];
  if (![text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL])
  {
    if (error) *error = [NSString stringWithFormat:@"Cannot write %@.", file];
    return NO;
  }
  return YES;
}

+ (NSArray *)themesInLibraries:(NSArray *)libraries
{
  NSMutableSet *themes = [NSMutableSet set];

  for (NSString *library in libraries)
  {
    NSString *folder = [library stringByAppendingPathComponent:@"Themes"];

    for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL])
    {
      BOOL isDirectory = NO;

      if ([[name pathExtension] isEqual:@"theme"]
          && [[NSFileManager defaultManager] fileExistsAtPath:[folder stringByAppendingPathComponent:name]
                                                  isDirectory:&isDirectory]
          && isDirectory)
      {
        [themes addObject:[name stringByDeletingPathExtension]];
      }
    }
  }
  return [[themes allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

static NSArray *installedThemes = nil;

+ (void)forgetInstalledThemes
{
  [installedThemes release];
  installedThemes = nil;
}

+ (NSArray *)installedThemes
{
  if (installedThemes == nil)
  {
    installedThemes = [[self _findInstalledThemes] retain];
  }
  return installedThemes;
}

/* The folders that a path list such as PKG_CONFIG_PATH names. A native Windows
 * program gets the list from MSYS2 converted to Windows form, separated by ';'. */
static NSArray *PathList(NSString *list)
{
#ifdef _WIN32
  NSString *separator = @";";
#else
  NSString *separator = @":";
#endif
  NSMutableArray *folders = [NSMutableArray array];

  for (NSString *folder in [list componentsSeparatedByString:separator])
    if ([folder length]) [folders addObject:folder];
  return folders;
}

+ (NSArray *)themesInPkgConfigFolders:(NSArray *)folders
{
  NSMutableSet *names = [NSMutableSet set];

  for (NSString *folder in folders)
    for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL])
      if ([file hasPrefix:@"gnustep-theme-"] && [file hasSuffix:@".pc"])
      {
        NSString *name = [[file stringByDeletingPathExtension] substringFromIndex:[@"gnustep-theme-" length]];
        if ([name length]) [names addObject:name];
      }
  return [[names allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

+ (NSArray *)_findInstalledThemes
{
  NSMutableSet *names = [NSMutableSet set];
  NSMutableArray *folders = [NSMutableArray array];
  NSDictionary *environment = [[NSProcessInfo processInfo] environment];
  void (^collect)(void) = ^{
    [names addObjectsFromArray:[self themesInPkgConfigFolders:folders]];
  };

  /* Installed application providers register the same pkg-config profiles
   * that GNUstep Make uses when linking the selected appearance. Starting a
   * program is slow (seconds in MSYS2), so the GNUstep library folders come
   * from GNUstep's own configuration where ProjectCenter runs on it. */
  for (NSString *key in @[@"PKG_CONFIG_PATH", @"PKG_CONFIG_LIBDIR"])
    [folders addObjectsFromArray:PathList([environment objectForKey:key])];
#ifdef GNUSTEP
  for (NSString *path in NSSearchPathForDirectoriesInDomains(GSLibrariesDirectory, NSAllDomainsMask, YES))
    [folders addObject:[path stringByAppendingPathComponent:@"pkgconfig"]];
#else
  for (NSString *variable in @[@"GNUSTEP_SYSTEM_LIBRARIES", @"GNUSTEP_LOCAL_LIBRARIES", @"GNUSTEP_USER_LIBRARIES"])
  {
    NSData *data = RunTool(@"/usr/bin/env", @[@"gnustep-config", [@"--variable=" stringByAppendingString:variable]]);
    NSString *path = data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;

    path = [path stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([path length]) [folders addObject:[path stringByAppendingPathComponent:@"pkgconfig"]];
  }
#endif
  collect();
  /* pkg-config's own search path, if that found nothing. */
  if ([names count] == 0)
  {
    NSData *data = RunTool(@"/usr/bin/env", @[@"pkg-config", @"--variable=pc_path", @"pkg-config"]);
    NSString *path = data ? [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease] : nil;

    [folders removeAllObjects];
    if ([path length]) [folders addObjectsFromArray:[[path stringByTrimmingCharactersInSet:
      [NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsSeparatedByString:@":"]];
    collect();
  }
  return [[names allObjects] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

+ (NSString *)themeForProject:(NSDictionary *)projectDict
{
  NSString     *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSDictionary *selection;
  NSDictionary *scheme;
  NSDictionary *cross;
  NSString     *name;
  PCDeployment *native;
  NSString     *theme;

  if (path == nil) return nil;
  selection = [self buildSelectionForProject:projectDict];
  scheme = [selection objectForKey:@"Scheme"];
  cross = [[selection objectForKey:@"Destination"] objectForKey:@"Toolchain"];
  if (cross == nil && ![[PCPackageKind hostKind] buildsWithGNUstep]) return nil;
  name = [scheme objectForKey:@"RunTarget"] ?: [[scheme objectForKey:@"Targets"] firstObject];
  if (![name length]) name = [projectDict objectForKey:@"XCODE_TARGET"];
  PCXcodeTarget *target = [PCXcodeTarget targetNamed:name ofProjectAtPath:path];
  if (cross)
  {
    PCPackageFormat format = [[cross objectForKey:@"Distribution"] isEqual:@"fedora"]
      ? PCPackageFormatRPM : PCPackageFormatDebian;
    native = [PCDeployment deploymentOfTarget:target forHostKind:[PCPackageKind kindWithFormat:format]];
  }
  else
  {
    native = [PCDeployment nativeDeploymentOfTarget:target];
  }
  theme = [native valueForSetting:PCDeploymentSettingTheme project:projectDict];
  return [theme length] ? theme : nil;
}

+ (NSArray *)launchArgumentsForProject:(NSDictionary *)projectDict
{
  NSString *theme = [self themeForProject:projectDict];

  return [theme length] ? [NSArray arrayWithObjects:@"-GSTheme", theme, nil] : [NSArray array];
}

// --- Schemes, configurations and run destinations

static NSString * const PCXcodeSelectionsDefault = @"PCXcodeBuildSelections";
static NSString * const PCManagedSchemesDefault = @"PCManagedSchemes";

static NSString *ProjectBundlePath(NSString *path)
{
  path = [[path stringByExpandingTildeInPath] stringByStandardizingPath];
  if ([[path lastPathComponent] isEqual:@"project.pbxproj"])
  {
    path = [path stringByDeletingLastPathComponent];
  }
  return path;
}

static NSDictionary *ProjectObjects(NSString *path, NSDictionary **project)
{
  NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:
                         [path stringByAppendingPathComponent:@"project.pbxproj"]];
  NSDictionary *objects = [plist objectForKey:@"objects"];
  NSDictionary *root = [objects objectForKey:[plist objectForKey:@"rootObject"]];

  if (![objects isKindOfClass:[NSDictionary class]]
      || ![[root objectForKey:@"isa"] isEqual:@"PBXProject"])
  {
    return nil;
  }
  if (project)
  {
    *project = root;
  }
  return objects;
}

static NSString *ReferenceProjectPath(NSDictionary *reference, NSString *root)
{
  NSString *path = [reference objectForKey:@"Project"];
  if ([path length] == 0) return root;
  if (![path isAbsolutePath]) path = [[root stringByDeletingLastPathComponent] stringByAppendingPathComponent:path];
  return [path stringByStandardizingPath];
}

static NSString *SchemeKey(NSDictionary *scheme)
{
  return [scheme objectForKey:@"Identifier"] ?: [scheme objectForKey:@"Name"];
}

static NSString *UserDataPath(NSString *path)
{
  return [path stringByAppendingPathComponent:
          [NSString stringWithFormat:@"xcuserdata/%@.xcuserdatad", NSUserName()]];
}

/* Changes when the project, its scheme folders or the user's scheme order
 * change, so cached schemes are read again. */
static NSString *ProjectSignature(NSString *path)
{
  NSFileManager   *fm = [NSFileManager defaultManager];
  NSMutableString *signature = [NSMutableString stringWithString:path];
  NSArray         *files = @[@"project.pbxproj", @"xcshareddata/xcschemes",
                             @"xcshareddata/xcschemes/xcschememanagement.plist"];

  files = [files arrayByAddingObjectsFromArray:
           @[[UserDataPath(@"") stringByAppendingPathComponent:@"xcschemes"],
             [UserDataPath(@"") stringByAppendingPathComponent:@"xcschemes/xcschememanagement.plist"]]];
  for (NSString *file in files)
  {
    NSString *full = [path stringByAppendingPathComponent:file];
    NSArray  *names = [[full pathExtension] length] ? nil : [fm contentsOfDirectoryAtPath:full error:NULL];

    [signature appendFormat:@"|%@", [[fm attributesOfItemAtPath:full error:NULL] fileModificationDate]];
    /* A scheme edited in place leaves its folder's date unchanged. */
    for (NSString *name in names)
    {
      [signature appendFormat:@",%@", [[fm attributesOfItemAtPath:[full stringByAppendingPathComponent:name]
                                                            error:NULL] fileModificationDate]];
    }
  }
  return signature;
}

static NSString *Attribute(NSXMLElement *element, NSString *name)
{
  NSString *value = [[element attributeForName:name] stringValue];

  return [value length] ? value : nil;
}

static NSArray *Elements(NSXMLNode *node, NSString *query)
{
  NSArray *nodes = [node nodesForXPath:query error:NULL];

  return nodes ? nodes : [NSArray array];
}

static NSDictionary *ReadBuildReference(NSXMLElement *element, NSString *fallback)
{
  NSString *name = Attribute(element, @"BlueprintName");
  if (name == nil) return nil;
  NSString *project = Attribute(element, @"ReferencedContainer");
  if ([project hasPrefix:@"container:"]) project = [project substringFromIndex:10];
  return @{@"Name":name, @"Identifier":Attribute(element, @"BlueprintIdentifier") ?: name,
           @"Project":project ?: fallback};
}

/* {Name, Shared, Targets, RunTarget, ArchiveTargets, Configurations} from an .xcscheme. */
static NSMutableDictionary *ReadScheme(NSString *file, BOOL shared, NSString *project)
{
  NSData              *data = [NSData dataWithContentsOfFile:file];
  NSXMLDocument       *document;
  NSXMLElement        *root;
  NSMutableArray      *targets = [NSMutableArray array];
  NSMutableArray      *allTargets = [NSMutableArray array];
  NSMutableArray      *references = [NSMutableArray array];
  NSMutableArray      *allReferences = [NSMutableArray array];
	NSMutableArray *archiveTargets = nil;
	NSMutableArray *archiveReferences = nil;
  NSMutableDictionary *configurations = [NSMutableDictionary dictionary];
  NSMutableDictionary *scheme;
  NSDictionary        *actions;
  NSString            *runTarget;

  if (data == nil)
  {
    return nil;
  }
  document = [[[NSXMLDocument alloc] initWithData:data options:0 error:NULL] autorelease];
  root = [document rootElement];
  if (![[root name] isEqual:@"Scheme"])
  {
    return nil;
  }
  for (NSXMLElement *entry in Elements(root, @"BuildAction/BuildActionEntries/BuildActionEntry"))
  {
    NSDictionary *reference = ReadBuildReference([Elements(entry, @"BuildableReference") lastObject], project);
    NSString *name = [reference objectForKey:@"Name"];

    if (name == nil)
    {
      continue;
    }
    [allTargets addObject:name];
    [allReferences addObject:reference];
	NSString *archive = Attribute(entry, @"buildForArchiving");
	if (archive) {
		if (archiveTargets == nil) archiveTargets = [NSMutableArray array];
		if (archiveReferences == nil) archiveReferences = [NSMutableArray array];
		if ([archive isEqual:@"YES"])
		{
			[archiveTargets addObject:name];
			[archiveReferences addObject:reference];
		}
	}
    if ([Attribute(entry, @"buildForRunning") isEqual:@"YES"])
    {
      [targets addObject:name];
      [references addObject:reference];
    }
  }
  actions = [NSDictionary dictionaryWithObjectsAndKeys:
             @"Run", @"LaunchAction", @"Test", @"TestAction",
             @"Profile", @"ProfileAction", @"Analyze", @"AnalyzeAction",
             @"Archive", @"ArchiveAction", nil];
  for (NSString *action in actions)
  {
    NSString *configuration = Attribute([Elements(root, action) lastObject],
                                        @"buildConfiguration");

    if (configuration)
    {
      [configurations setObject:configuration forKey:[actions objectForKey:action]];
    }
  }
  /* Every target the scheme uses, its test targets too: Xcode makes no
   * scheme of its own for them. */
  NSMutableArray *covered = [NSMutableArray arrayWithArray:allTargets];
  for (NSXMLElement *testable in Elements(root, @"TestAction/Testables/TestableReference/BuildableReference"))
  {
    NSString *name = Attribute(testable, @"BlueprintName");
    if (name && ![covered containsObject:name]) [covered addObject:name];
  }
  NSDictionary *runReference = ReadBuildReference(
    [Elements(root, @"LaunchAction/BuildableProductRunnable/BuildableReference") lastObject], project);
  runTarget = [runReference objectForKey:@"Name"];
  scheme = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [[file lastPathComponent] stringByDeletingPathExtension], @"Name",
            [NSNumber numberWithBool:shared], @"Shared",
            [NSNumber numberWithBool:NO], @"Implicit",
            ([targets count] ? targets : allTargets), @"Targets",
            ([references count] ? references : allReferences), @"BuildReferences",
            configurations, @"Configurations", nil];
  if (runTarget)
  {
    [scheme setObject:runTarget forKey:@"RunTarget"];
    [scheme setObject:runReference forKey:@"RunReference"];
  }
	if (archiveTargets) [scheme setObject:archiveTargets forKey:@"ArchiveTargets"];
  if (archiveReferences) [scheme setObject:archiveReferences forKey:@"ArchiveReferences"];
  [scheme setObject:covered forKey:@"CoveredTargets"];
  return scheme;
}

static NSArray *SchemeFiles(NSString *directory)
{
  NSMutableArray *files = [NSMutableArray array];
  NSArray        *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL];

  for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)])
  {
    if ([[name pathExtension] isEqual:@"xcscheme"])
    {
      [files addObject:[directory stringByAppendingPathComponent:name]];
    }
  }
  return files;
}

static NSInteger CompareSchemes(id a, id b, void *context)
{
  NSComparisonResult result = [[a objectForKey:@"_Hint"] compare:[b objectForKey:@"_Hint"]];

  return result != NSOrderedSame ? result : [[a objectForKey:@"_Index"] compare:[b objectForKey:@"_Index"]];
}

static NSArray *ConfigurationNames(NSDictionary *objects, NSDictionary *project)
{
  return [Configurations(objects, [project objectForKey:@"buildConfigurationList"])
          valueForKey:@"Name"];
}

/* The schemes of one project, as Xcode lists them for it. */
static NSArray *ProjectSchemes(NSString *path)
{
  NSDictionary   *project = nil;
  NSDictionary   *objects = ProjectObjects(path, &project);
  NSMutableArray *schemes = [NSMutableArray array];
  NSMutableSet   *built = [NSMutableSet set];
  NSString       *user = UserDataPath(path);
  NSDictionary   *state;
  NSArray        *names = ConfigurationNames(objects, project);
  NSString       *runConfiguration;
  NSString       *releaseConfiguration;
  NSUInteger     index = 0;

  if (objects == nil)
  {
    return [NSArray array];
  }
  for (NSString *file in SchemeFiles([path stringByAppendingPathComponent:@"xcshareddata/xcschemes"]))
  {
    NSMutableDictionary *scheme = ReadScheme(file, YES, [path lastPathComponent]);
    if (scheme) [schemes addObject:scheme];
  }
  for (NSString *file in SchemeFiles([user stringByAppendingPathComponent:@"xcschemes"]))
  {
    NSMutableDictionary *scheme = ReadScheme(file, NO, [path lastPathComponent]);
    if (scheme) [schemes addObject:scheme];
  }
  for (NSDictionary *scheme in schemes)
  {
    [built addObjectsFromArray:[scheme objectForKey:@"CoveredTargets"] ?: [scheme objectForKey:@"Targets"]];
  }

  /* Xcode creates a scheme for each target that none builds, with the
   * configurations of a new scheme. */
  runConfiguration = [names containsObject:@"Debug"] ? @"Debug" : [names firstObject];
  releaseConfiguration = [[objects objectForKey:[project objectForKey:@"buildConfigurationList"]]
                          objectForKey:@"defaultConfigurationName"];
  if (![names containsObject:releaseConfiguration])
  {
    releaseConfiguration = [names containsObject:@"Release"] ? @"Release" : [names lastObject];
  }
  for (NSString *identifier in [project objectForKey:@"targets"])
  {
    NSDictionary        *target = [objects objectForKey:identifier];
    NSString            *name = [target objectForKey:@"name"];
    NSString            *type = [target objectForKey:@"productType"];
    NSMutableDictionary *scheme;

    /* Nor one for a target whose name a scheme has already. */
    if (![name isKindOfClass:[NSString class]] || [built containsObject:name]
        || [[schemes valueForKey:@"Name"] containsObject:name])
    {
      continue;
    }
    scheme = [NSMutableDictionary dictionaryWithObjectsAndKeys:
              name, @"Name", [NSNumber numberWithBool:YES], @"Shared",
              [NSNumber numberWithBool:YES], @"Implicit", @[name], @"Targets",
              [NSMutableDictionary dictionary], @"Configurations", nil];
    NSDictionary *reference = @{@"Name":name, @"Identifier":identifier, @"Project":[path lastPathComponent]};
    [scheme setObject:@[reference] forKey:@"BuildReferences"];
    if (runConfiguration)
    {
      for (NSString *action in @[@"Run", @"Test", @"Analyze"])
        [[scheme objectForKey:@"Configurations"] setObject:runConfiguration forKey:action];
    }
    if (releaseConfiguration)
    {
      for (NSString *action in @[@"Profile", @"Archive"])
        [[scheme objectForKey:@"Configurations"] setObject:releaseConfiguration forKey:action];
    }
    if ([type isEqual:@"com.apple.product-type.application"]
        || [type isEqual:@"com.apple.product-type.tool"])
    {
      [scheme setObject:name forKey:@"RunTarget"];
      [scheme setObject:reference forKey:@"RunReference"];
    }
    [schemes addObject:scheme];
  }

  /* Desktop schemes can be cross compiled; build-only schemes can also be
   * explicitly GNUstep targets. */
  for (NSMutableDictionary *scheme in schemes)
  {
    NSArray *references = [scheme objectForKey:@"BuildReferences"];
    BOOL buildsWithGNUstep = [references count] > 0;
    BOOL desktop = [references count] > 0;
    for (NSDictionary *reference in references)
    {
      NSString *container = [reference objectForKey:@"Project"];
      if (![container isAbsolutePath]) container = [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:container];
      NSDictionary *owner = nil;
      NSDictionary *entries = [container isEqual:path] ? objects : ProjectObjects(container, &owner);
      NSDictionary *target = [entries objectForKey:[reference objectForKey:@"Identifier"]];
      if (target == nil)
        for (NSString *identifier in [(owner ?: project) objectForKey:@"targets"])
          if ([[[entries objectForKey:identifier] objectForKey:@"name"] isEqual:[reference objectForKey:@"Name"]])
          { target = [entries objectForKey:identifier]; break; }
      NSString *root = [container stringByDeletingLastPathComponent];
      if (!SupportsGNUstep(target, entries, owner ?: project, root)) buildsWithGNUstep = NO;
      if (!DesktopTarget(target, entries, owner ?: project, root)) desktop = NO;
    }
    if (desktop) [scheme setObject:@YES forKey:@"AllowsCrossToolchain"];
    if (buildsWithGNUstep) [scheme setObject:@YES forKey:@"SupportsGNUstep"];
  }

  /* The order and visibility the user chose in Manage Schemes. */
  state = [[NSDictionary dictionaryWithContentsOfFile:
            [user stringByAppendingPathComponent:@"xcschemes/xcschememanagement.plist"]]
           objectForKey:@"SchemeUserState"];
  for (NSMutableDictionary *scheme in [[schemes copy] autorelease])
  {
    NSString     *file = [[scheme objectForKey:@"Name"] stringByAppendingPathExtension:@"xcscheme"];
    NSDictionary *entry = [state objectForKey:[file stringByAppendingString:@"_^#shared#^_"]];
    id           hint;

    if (entry == nil)
    {
      entry = [state objectForKey:file];
    }
    if ([entry objectForKey:@"isShown"] && ![[entry objectForKey:@"isShown"] boolValue])
    {
      [schemes removeObject:scheme];
      continue;
    }
    hint = [entry objectForKey:@"orderHint"];
    [scheme setObject:[NSNumber numberWithInteger:([hint respondsToSelector:@selector(integerValue)]
                                                   ? [hint integerValue] : NSIntegerMax)]
               forKey:@"_Hint"];
    [scheme setObject:[NSNumber numberWithUnsignedInteger:index++] forKey:@"_Index"];
  }
  [schemes sortUsingFunction:CompareSchemes context:NULL];
  [schemes makeObjectsPerformSelector:@selector(removeObjectForKey:) withObject:@"_Hint"];
  [schemes makeObjectsPerformSelector:@selector(removeObjectForKey:) withObject:@"_Index"];
  return schemes;
}

/* The projects a project references (Sparkle.xcodeproj in a Frameworks
 * group, say), and theirs, in the order of their paths. */
static void CollectSubprojects(NSString *path, NSMutableSet *visited, NSMutableArray *result)
{
  NSDictionary        *project = nil;
  NSDictionary        *objects;
  NSMutableDictionary *paths = [NSMutableDictionary dictionary];
  NSString            *folder = [path stringByDeletingLastPathComponent];

  if ([visited containsObject:[path stringByResolvingSymlinksInPath]]) return;
  [visited addObject:[path stringByResolvingSymlinksInPath]];
  objects = ProjectObjects(path, &project);
  if (objects == nil) return;
  ReadGroup([project objectForKey:@"mainGroup"], folder, folder, folder, objects,
            paths, nil, nil, nil, [NSMutableSet set], nil);
  for (NSString *file in [[paths allValues] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
  {
    if (![[file pathExtension] isEqual:@"xcodeproj"]) continue;
    if ([visited containsObject:[file stringByResolvingSymlinksInPath]]) continue;
    if (![[NSFileManager defaultManager] fileExistsAtPath:[file stringByAppendingPathComponent:@"project.pbxproj"]])
      continue;
    [result addObject:file];
    CollectSubprojects(file, visited, result);
  }
}

/* A container of a subproject's scheme, relative to the main project's
 * folder where it is inside it. */
static NSString *MainContainer(NSString *container, NSString *subFolder, NSString *mainFolder)
{
  NSString *full = [container isAbsolutePath] ? container : [subFolder stringByAppendingPathComponent:container];
  NSString *prefix = [mainFolder stringByAppendingString:@"/"];

  full = [full stringByStandardizingPath];
  return [full hasPrefix:prefix] ? [full substringFromIndex:[prefix length]] : full;
}

static NSDictionary *MainReference(NSDictionary *reference, NSString *subFolder, NSString *mainFolder)
{
  NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:reference];

  [result setObject:MainContainer([reference objectForKey:@"Project"] ?: @"", subFolder, mainFolder)
             forKey:@"Project"];
  return result;
}

/* As Xcode's scheme menu: the project's schemes, then those of the
 * projects it references, each in the order and visibility Xcode keeps for
 * that project. A subproject's scheme named like one before it is left
 * out. */
static NSArray *ReadSchemes(NSString *path, NSArray *subprojects)
{
  NSMutableArray *schemes = [NSMutableArray arrayWithArray:ProjectSchemes(path)];
  NSMutableSet   *names = [NSMutableSet setWithArray:[schemes valueForKey:@"Name"]];
  NSString       *mainFolder = [[path stringByDeletingLastPathComponent] stringByStandardizingPath];

  for (NSString *subproject in subprojects)
  {
    NSString *subFolder = [[subproject stringByDeletingLastPathComponent] stringByStandardizingPath];
    NSString *container = MainContainer([subproject lastPathComponent], subFolder, mainFolder);

    for (NSMutableDictionary *scheme in ProjectSchemes(subproject))
    {
      NSMutableArray *references = [NSMutableArray array];

      if ([names containsObject:[scheme objectForKey:@"Name"]]) continue;
      [names addObject:[scheme objectForKey:@"Name"]];
      for (NSDictionary *reference in [scheme objectForKey:@"BuildReferences"])
      {
        [references addObject:MainReference(reference, subFolder, mainFolder)];
      }
      [scheme setObject:references forKey:@"BuildReferences"];
      if ([scheme objectForKey:@"RunReference"])
      {
        [scheme setObject:MainReference([scheme objectForKey:@"RunReference"], subFolder, mainFolder)
                   forKey:@"RunReference"];
      }
      [scheme setObject:container forKey:@"Container"];
      [schemes addObject:scheme];
    }
  }
  return schemes;
}

/* The architecture of this computer, also when running under Rosetta. */
static NSString *NativeArchitecture(void)
{
#ifdef __APPLE__
  int    arm64 = 0;
  size_t size = sizeof(arm64);

  if (sysctlbyname("hw.optional.arm64", &arm64, &size, NULL, 0) == 0 && arm64)
  {
    return @"arm64";
  }
  return @"x86_64";
#elif defined(__aarch64__)
  return @"arm64";
#else
  return @"x86_64";
#endif
}

/* The signature of a project and the subprojects whose schemes it lists. */
static NSString *SchemesSignature(NSString *path, NSArray *subprojects)
{
  NSMutableString *signature = [NSMutableString stringWithString:ProjectSignature(path)];

  for (NSString *subproject in subprojects)
  {
    [signature appendFormat:@"||%@", ProjectSignature(subproject)];
  }
  return signature;
}

+ (NSArray *)schemesOfProjectAtPath:(NSString *)path
{
  static NSMutableDictionary *cache = nil;
  NSDictionary *entry;
  NSArray      *subprojects;
  NSArray      *schemes;

  path = ProjectBundlePath(path);
  if (cache == nil)
  {
    cache = [NSMutableDictionary new];
  }
  entry = [cache objectForKey:path];
  schemes = [entry objectForKey:@"Schemes"];
  subprojects = [entry objectForKey:@"Subprojects"];
  if (schemes == nil || ![[entry objectForKey:@"Signature"] isEqual:SchemesSignature(path, subprojects)])
  {
    NSMutableArray *found = [NSMutableArray array];

    CollectSubprojects(path, [NSMutableSet set], found);
    schemes = ReadSchemes(path, found);
    [cache setObject:@{@"Schemes": schemes, @"Subprojects": found,
                       @"Signature": SchemesSignature(path, found)} forKey:path];
  }
  return schemes;
}

static void CollectSchemeTargets(NSString *path, NSString *root, NSMutableSet *visited, NSMutableArray *groups)
{
  NSString *absolute = [path stringByResolvingSymlinksInPath];
  if ([visited containsObject:absolute]) return;
  [visited addObject:absolute];
  NSDictionary *project = nil;
  NSDictionary *objects = ProjectObjects(absolute, &project);
  if (objects == nil) return;
  NSString *rootFolder = [root stringByDeletingLastPathComponent];
  NSString *prefix = [rootFolder stringByAppendingString:@"/"];
  NSString *container = [absolute hasPrefix:prefix] ? [absolute substringFromIndex:[prefix length]] : absolute;
  NSMutableArray *targets = [NSMutableArray array];
  for (NSString *identifier in [project objectForKey:@"targets"])
  {
    NSDictionary *target = [objects objectForKey:identifier];
    NSString *name = [target objectForKey:@"name"];
    if ([name length]) [targets addObject:@{@"Name":name, @"Identifier":identifier, @"Project":container}];
  }
  if ([targets count])
    [groups addObject:@{@"Name":container, @"Targets":[targets sortedArrayUsingDescriptors:
      @[[NSSortDescriptor sortDescriptorWithKey:@"Name" ascending:YES]]]}];
  NSMutableDictionary *paths = [NSMutableDictionary dictionary];
  NSString *folder = [absolute stringByDeletingLastPathComponent];
  ReadGroup([project objectForKey:@"mainGroup"], folder, folder, folder, objects,
            paths, nil, nil, nil, [NSMutableSet set], nil);
  for (NSString *file in [[paths allValues] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
    if ([[file pathExtension] isEqual:@"xcodeproj"]) CollectSchemeTargets(file, root, visited, groups);
}

+ (NSArray *)schemeTargetGroupsAtPath:(NSString *)path
{
  NSMutableArray *groups = [NSMutableArray array];
  NSString *root = [ProjectBundlePath(path) stringByResolvingSymlinksInPath];
  CollectSchemeTargets(root, root, [NSMutableSet set], groups);
  return groups;
}

static NSDictionary *ManagedSchemeState(NSString *path)
{
  return [[[NSUserDefaults standardUserDefaults] dictionaryForKey:PCManagedSchemesDefault] objectForKey:path];
}

static void SaveManagedSchemeState(NSString *path, NSDictionary *state)
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:[defaults dictionaryForKey:PCManagedSchemesDefault]];
  [all setObject:state forKey:path];
  [defaults setObject:all forKey:PCManagedSchemesDefault];
}

+ (NSArray *)managedSchemesAtPath:(NSString *)path
{
  path = ProjectBundlePath(path);
  NSDictionary *state = ManagedSchemeState(path);
  NSArray *hidden = [state objectForKey:@"Hidden"];
  NSMutableArray *schemes = [NSMutableArray array];
  for (NSDictionary *original in [self schemesOfProjectAtPath:path])
  {
    NSMutableDictionary *scheme = [[original mutableCopy] autorelease];
    [scheme setObject:@(![hidden containsObject:SchemeKey(scheme)]) forKey:@"Visible"];
    [schemes addObject:scheme];
  }
  for (NSDictionary *entry in [state objectForKey:@"Custom"])
  {
    NSDictionary *reference = [entry objectForKey:@"Target"];
    NSString *projectPath = ReferenceProjectPath(reference, path);
    NSDictionary *project = nil;
    NSDictionary *objects = ProjectObjects(projectPath, &project);
    NSString *identifier = [reference objectForKey:@"Identifier"];
    NSDictionary *target = [[project objectForKey:@"targets"] containsObject:identifier] ? [objects objectForKey:identifier] : nil;
    NSString *name = [target objectForKey:@"name"] ?: [reference objectForKey:@"Name"];
    NSString *type = [target objectForKey:@"productType"];
    NSMutableDictionary *scheme = [NSMutableDictionary dictionaryWithDictionary:entry];
    [scheme setObject:@(![hidden containsObject:SchemeKey(scheme)]) forKey:@"Visible"];
    [scheme setObject:@YES forKey:@"ProjectCenter"];
    [scheme setObject:@(target == nil) forKey:@"Unavailable"];
    [scheme setObject:@[name] forKey:@"Targets"];
    [scheme setObject:@[@{@"Name":name, @"Project":[reference objectForKey:@"Project"],
                         @"Identifier":identifier}] forKey:@"BuildReferences"];
    if ([type isEqual:@"com.apple.product-type.application"] || [type isEqual:@"com.apple.product-type.tool"])
      [scheme setObject:name forKey:@"RunTarget"];
    [scheme setObject:([type isEqual:@"com.apple.product-type.application"] && [projectPath isEqual:path]
                       ? @[name] : @[]) forKey:@"ArchiveTargets"];
    if ([type hasPrefix:@"com.apple.product-type.framework"] || [type hasPrefix:@"com.apple.product-type.library"]
        || DesktopTarget(target, objects, project, [projectPath stringByDeletingLastPathComponent]))
      [scheme setObject:@YES forKey:@"AllowsCrossToolchain"];
    if (SupportsGNUstep(target, objects, project, [projectPath stringByDeletingLastPathComponent]))
      [scheme setObject:@YES forKey:@"SupportsGNUstep"];
    NSArray *configurations = [self buildConfigurationsForScheme:scheme atPath:path];
    NSString *configuration = [configurations containsObject:@"Debug"] ? @"Debug" : [configurations firstObject];
    [scheme setObject:configuration ? @{@"Run":configuration} : @{} forKey:@"Configurations"];
    [schemes addObject:scheme];
  }
  return schemes;
}

+ (NSArray *)toolbarSchemesAtPath:(NSString *)path
{
  NSMutableArray *visible = [NSMutableArray array];
  for (NSDictionary *scheme in [self managedSchemesAtPath:path])
    if ([[scheme objectForKey:@"Visible"] boolValue]) [visible addObject:scheme];
  return visible;
}

+ (NSArray *)buildConfigurationsForScheme:(NSDictionary *)scheme atPath:(NSString *)path
{
  if ([[scheme objectForKey:@"ProjectCenter"] boolValue])
  {
    NSDictionary *reference = [[scheme objectForKey:@"BuildReferences"] firstObject];
    NSString *owner = ReferenceProjectPath(reference, path);
    NSDictionary *objects = ProjectObjects(owner, NULL);
    NSDictionary *target = [objects objectForKey:[reference objectForKey:@"Identifier"]];
    NSArray *names = [Configurations(objects, [target objectForKey:@"buildConfigurationList"]) valueForKey:@"Name"];
    return [names count] > 0 ? names : [self configurationsOfProjectAtPath:owner];
  }
  return [self configurationsOfProjectAtPath:path];
}

+ (NSString *)saveSchemeNamed:(NSString *)name target:(NSDictionary *)target
                   identifier:(NSString *)identifier atPath:(NSString *)path
{
  path = ProjectBundlePath(path);
  name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if ([name length] == 0 || target == nil) return nil;
  for (NSDictionary *scheme in [self managedSchemesAtPath:path])
    if ([[scheme objectForKey:@"Name"] isEqual:name] && ![SchemeKey(scheme) isEqual:identifier])
      return nil;
  NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:ManagedSchemeState(path)];
  NSMutableArray *custom = [NSMutableArray arrayWithArray:[state objectForKey:@"Custom"] ?: @[]];
  NSString *key = identifier ?: [[NSUUID UUID] UUIDString];
  NSDictionary *entry = @{@"Identifier":key, @"Name":name, @"Target":target};
  NSUInteger index = [[custom valueForKey:@"Identifier"] indexOfObject:key];
  if (index == NSNotFound) [custom addObject:entry];
  else [custom replaceObjectAtIndex:index withObject:entry];
  [state setObject:custom forKey:@"Custom"];
  SaveManagedSchemeState(path, state);
  return key;
}

+ (void)setScheme:(NSDictionary *)scheme visible:(BOOL)visible atPath:(NSString *)path
{
  path = ProjectBundlePath(path);
  NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:ManagedSchemeState(path)];
  NSMutableArray *hidden = [NSMutableArray arrayWithArray:[state objectForKey:@"Hidden"] ?: @[]];
  NSString *key = SchemeKey(scheme);
  if (key == nil) return;
  [hidden removeObject:key];
  if (!visible) [hidden addObject:key];
  [state setObject:hidden forKey:@"Hidden"];
  SaveManagedSchemeState(path, state);
}

+ (void)removeManagedScheme:(NSDictionary *)scheme atPath:(NSString *)path
{
  if (![[scheme objectForKey:@"ProjectCenter"] boolValue]) return;
  path = ProjectBundlePath(path);
  NSMutableDictionary *state = [NSMutableDictionary dictionaryWithDictionary:ManagedSchemeState(path)];
  NSMutableArray *custom = [NSMutableArray arrayWithArray:[state objectForKey:@"Custom"] ?: @[]];
  NSUInteger index = [[custom valueForKey:@"Identifier"] indexOfObject:SchemeKey(scheme)];
  if (index == NSNotFound) return;
  [custom removeObjectAtIndex:index];
  [state setObject:custom forKey:@"Custom"];
  SaveManagedSchemeState(path, state);
}

+ (NSArray *)configurationsOfProjectAtPath:(NSString *)path
{
  NSDictionary *project = nil;
  NSDictionary *objects = ProjectObjects(ProjectBundlePath(path), &project);
  NSArray      *names = objects ? ConfigurationNames(objects, project) : nil;

  return names ? names : [NSArray array];
}

+ (NSArray *)runDestinations
{
  NSString       *native = NativeArchitecture();
#ifndef __APPLE__
  return @[@{@"Name": [NSString stringWithFormat:@"This Computer (%@)", native],
             @"Architecture": native, @"BuildOnly": @NO, @"GNUstep": @YES}];
#else
  NSMutableArray *destinations = [NSMutableArray array];
  NSNumber       *no = [NSNumber numberWithBool:NO];

  [destinations addObject:@{@"Name": @"My Mac", @"Architecture": native, @"BuildOnly": no,
                            @"Destination": [@"platform=macOS,arch=" stringByAppendingString:native]}];
  /* Intel code runs on Apple silicon only where Rosetta is installed. */
  if ([native isEqual:@"arm64"]
      && [[NSFileManager defaultManager] fileExistsAtPath:@"/Library/Apple/usr/libexec/oah/libRosettaRuntime"])
  {
    [destinations addObject:@{@"Name": @"My Mac (Rosetta)", @"Architecture": @"x86_64",
                              @"BuildOnly": no, @"Destination": @"platform=macOS,arch=x86_64"}];
  }
  /* GNUstep's make and libraries, where GNUstep is installed. */
  if ([self GNUstepMakefiles])
  {
    [destinations addObject:@{@"Name": @"My Mac (GNUstep)", @"Architecture": native,
                              @"BuildOnly": no, @"GNUstep": [NSNumber numberWithBool:YES]}];
  }
  [destinations addObject:@{@"Name": @"Any Mac (arm64, x86_64)",
                            @"BuildOnly": [NSNumber numberWithBool:YES],
                            @"Destination": @"generic/platform=macOS"}];
  return destinations;
#endif
}

static NSDictionary *Named(NSArray *entries, NSString *name)
{
  for (NSDictionary *entry in entries)
  {
    if ([[entry objectForKey:@"Name"] isEqual:name])
    {
      return entry;
    }
  }
  return nil;
}

+ (NSArray *)buildDestinationsForProject:(NSDictionary *)projectDict scheme:(NSDictionary *)scheme
{
  NSArray *local = [self runDestinations];
  BOOL requiresGNUstep = [[scheme objectForKey:@"SupportsGNUstep"] boolValue];
  if (!requiresGNUstep && ![[scheme objectForKey:@"AllowsCrossToolchain"] boolValue])
  {
    return local;
  }
  NSMutableArray *result = [NSMutableArray array];
  for (NSDictionary *destination in local)
    if (!requiresGNUstep || [[destination objectForKey:@"GNUstep"] boolValue])
      [result addObject:destination];
  NSArray *installations = [PCToolchain installations];
  for (NSDictionary *toolchain in installations)
  {
    NSString *folder = [toolchain objectForKey:@"Path"];
    NSString *name = [toolchain objectForKey:@"Name"];
    BOOL duplicate = NO;
    for (NSDictionary *other in installations)
      if (other != toolchain && [[other objectForKey:@"Name"] isEqual:name]) duplicate = YES;
    if (duplicate) name = [NSString stringWithFormat:@"%@ (%@)", name, [folder stringByAbbreviatingWithTildeInPath]];
    BOOL updating = [PCToolchain isSettingUpAtPath:folder];
    if (updating) name = [name stringByAppendingString:@" (Updating)"];
    [result addObject:@{@"Name": name, @"Identifier": folder, @"Toolchain": toolchain, @"Unavailable":@(updating),
                        @"Architecture": [toolchain objectForKey:@"CPU"],
                        @"BuildOnly": @YES, @"GNUstep": @YES}];
  }
  if ([result count] == 0)
    [result addObject:@{@"Name": @"No GNUstep Toolchain", @"Unavailable": @YES,
                        @"GNUstep": @YES, @"BuildOnly": @YES}];
  return result;
}

static NSDictionary *DestinationNamed(NSArray *destinations, NSString *identifier)
{
  for (NSDictionary *destination in destinations)
    if ([([destination objectForKey:@"Identifier"] ?: [destination objectForKey:@"Name"]) isEqual:identifier])
      return destination;
  return nil;
}

static NSDictionary *SavedSelection(NSString *path)
{
  return [[[NSUserDefaults standardUserDefaults] dictionaryForKey:PCXcodeSelectionsDefault]
          objectForKey:path];
}

+ (NSDictionary *)buildSelectionForProject:(NSDictionary *)projectDict
{
  NSString     *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSString     *application = [projectDict objectForKey:@"XCODE_TARGET"];
  NSArray      *schemes;
  NSArray      *configurations;
  NSArray      *destinations;
  NSDictionary *saved;
  NSDictionary *scheme = nil;
  NSString     *configuration;
  NSDictionary *destination;

  if (path == nil)
  {
    return nil;
  }
  if (application == nil)
  {
    application = [projectDict objectForKey:@"PROJECT_NAME"];
  }
  schemes = [self toolbarSchemesAtPath:path];
  saved = SavedSelection(path);
  for (NSDictionary *candidate in schemes)
    if ([SchemeKey(candidate) isEqual:[saved objectForKey:@"Scheme"]]) { scheme = candidate; break; }
#ifdef GNUSTEP
  if (scheme == nil)
    for (NSDictionary *candidate in schemes)
      if ([[candidate objectForKey:@"SupportsGNUstep"] boolValue]) { scheme = candidate; break; }
#endif

  if (scheme == nil)
  {
    scheme = Named(schemes, application);
  }
  if (scheme == nil)
  {
    for (NSDictionary *candidate in schemes)
    {
      if ([[candidate objectForKey:@"RunTarget"] isEqual:application])
      {
        scheme = candidate;
        break;
      }
    }
  }
  if (scheme == nil)
  {
    scheme = [schemes firstObject];
  }
  if (scheme == nil && [[self managedSchemesAtPath:path] count])
  {
    scheme = @{@"Name":@"No Visible Schemes", @"Targets":@[], @"Unavailable":@YES};
  }
  else if (scheme == nil && application)
  {
    scheme = @{@"Name": application, @"Shared": @YES, @"Implicit": @YES,
               @"Targets": @[application], @"RunTarget": application,
               @"Configurations": @{}};
  }
  configurations = [self buildConfigurationsForScheme:scheme atPath:path];
  NSString *key = SchemeKey(scheme);
  configuration = key ? [[saved objectForKey:@"Configurations"] objectForKey:key] : nil;
  if (![configurations containsObject:configuration])
  {
    configuration = [[scheme objectForKey:@"Configurations"] objectForKey:@"Run"];
  }
  if (configuration == nil)
  {
    configuration = [configurations containsObject:@"Debug"] || [configurations count] == 0
      ? @"Debug" : [configurations firstObject];
  }
  destinations = [self buildDestinationsForProject:projectDict scheme:scheme];
  NSString *identifier = key ? [[saved objectForKey:@"Destinations"] objectForKey:key] : nil;
  if (identifier == nil) identifier = [saved objectForKey:@"Destination"];
  destination = DestinationNamed(destinations, identifier);
  if (destination == nil && [identifier isAbsolutePath])
  {
    destination = @{@"Name": [NSString stringWithFormat:@"%@ (Unavailable)", [identifier lastPathComponent]],
                     @"Identifier":identifier, @"Unavailable":@YES, @"GNUstep":@YES, @"BuildOnly":@YES};
  }
  if (destination == nil)
  {
    destination = [destinations firstObject];
  }
  return [NSDictionary dictionaryWithObjectsAndKeys:scheme, @"Scheme",
          configuration, @"Configuration", destination, @"Destination", nil];
}

+ (void)selectScheme:(NSString *)scheme
       configuration:(NSString *)configuration
         destination:(NSString *)destination
          forProject:(NSDictionary *)projectDict
{
  NSUserDefaults      *defaults = [NSUserDefaults standardUserDefaults];
  NSString            *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSMutableDictionary *all;
  NSMutableDictionary *saved;
  NSMutableDictionary *overrides;
  NSDictionary        *current;
  NSString            *schemeName;
  NSString            *own;

  if (path == nil)
  {
    return;
  }
  all = [NSMutableDictionary dictionaryWithDictionary:
         [defaults dictionaryForKey:PCXcodeSelectionsDefault]];
  saved = [NSMutableDictionary dictionaryWithDictionary:[all objectForKey:path]];
  overrides = [NSMutableDictionary dictionaryWithDictionary:[saved objectForKey:@"Configurations"]];
  if (scheme)
  {
    [saved setObject:scheme forKey:@"Scheme"];
  }
  [all setObject:saved forKey:path];
  [defaults setObject:all forKey:PCXcodeSelectionsDefault];
  if (configuration || destination)
  {
    current = [self buildSelectionForProject:projectDict];
    schemeName = SchemeKey([current objectForKey:@"Scheme"]);
    own = [[[current objectForKey:@"Scheme"] objectForKey:@"Configurations"] objectForKey:@"Run"];
    if (configuration && [configuration isEqual:own] && schemeName)
    {
      [overrides removeObjectForKey:schemeName];
    }
    else if (configuration && schemeName)
    {
      [overrides setObject:configuration forKey:schemeName];
    }
    [saved setObject:overrides forKey:@"Configurations"];
    if (destination && schemeName)
    {
      NSMutableDictionary *choices = [NSMutableDictionary dictionaryWithDictionary:[saved objectForKey:@"Destinations"]];
      [choices setObject:destination forKey:schemeName];
      [saved setObject:choices forKey:@"Destinations"];
    }
    [all setObject:saved forKey:path];
    [defaults setObject:all forKey:PCXcodeSelectionsDefault];
  }
  [[NSNotificationCenter defaultCenter] postNotificationName:PCConditionalCompilationSettingsDidChangeNotification
                                                       object:path];
}

static NSString *ConditionSettingText(id value)
{
  if ([value isKindOfClass:[NSArray class]]) return [value componentsJoinedByString:@" "];
  return [value isKindOfClass:[NSString class]] ? value : @"";
}

/* Expand settings referred to by a compiler flag, including the usual
 * shared definitions setting. Keep unresolved substitutions out of the
 * known definitions. */
static NSString *ConditionExpand(NSString *text, NSDictionary *settings)
{
  static NSRegularExpression *variables = nil;
  if (!variables)
    variables = [[NSRegularExpression alloc] initWithPattern:@"\\$\\(([^)]+)\\)|\\$\\{([^}]+)\\}"
                                                    options:0 error:NULL];
  NSMutableString *result = [NSMutableString stringWithString:text];
  for (NSUInteger pass = 0; pass < 8; pass++)
  {
    NSArray *matches = [variables matchesInString:result options:0 range:NSMakeRange(0, [result length])];
    BOOL changed = NO;
    for (NSTextCheckingResult *match in [matches reverseObjectEnumerator])
    {
      NSRange nameRange = [match rangeAtIndex:1];
      if (nameRange.location == NSNotFound) nameRange = [match rangeAtIndex:2];
      NSString *name = [result substringWithRange:nameRange];
      if (settings[name] || [name isEqual:@"inherited"])
      {
        [result replaceCharactersInRange:[match range] withString:ConditionSettingText(settings[name])];
        changed = YES;
      }
    }
    if (!changed) break;
  }
  return result;
}

static NSArray *ConditionWords(NSString *text)
{
  static NSRegularExpression *words = nil;
  if (!words)
    words = [[NSRegularExpression alloc] initWithPattern:@"(?:\"[^\"]*\"|'[^']*'|[^\\s\"'])+"
                                                options:0 error:NULL];
  NSMutableArray *result = [NSMutableArray array];
  for (NSTextCheckingResult *match in [words matchesInString:text options:0 range:NSMakeRange(0, [text length])])
  {
    NSString *word = [text substringWithRange:[match range]];
    if (([word hasPrefix:@"\""] && [word hasSuffix:@"\""]) || ([word hasPrefix:@"'"] && [word hasSuffix:@"'"]))
      word = [word substringWithRange:NSMakeRange(1, [word length] - 2)];
    [result addObject:word];
  }
  return result;
}

static void SetConditionDefinition(NSMutableDictionary *definitions, NSString *definition, BOOL undefine)
{
  NSRange equals = [definition rangeOfString:@"="];
  NSString *name = equals.location == NSNotFound ? definition : [definition substringToIndex:equals.location];
  if (![name length]) return;
  NSCharacterSet *valid = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"];
  if ([name rangeOfCharacterFromSet:[valid invertedSet]].location != NSNotFound) return;
  definitions[name] = undefine ? (id)[NSNull null]
    : (equals.location == NSNotFound ? @"1" : [definition substringFromIndex:NSMaxRange(equals)]);
}

static NSDictionary *ConditionDefinitions(NSDictionary *settings, NSString *extension, BOOL gnuStep)
{
  NSMutableDictionary *definitions = [NSMutableDictionary dictionary];
  BOOL swift = [extension isEqual:@"swift"];
  NSString *key = swift ? @"SWIFT_ACTIVE_COMPILATION_CONDITIONS" : @"GCC_PREPROCESSOR_DEFINITIONS";
  if (!swift || !gnuStep)
    for (NSString *word in ConditionWords(ConditionExpand(ConditionSettingText(settings[key]), settings)))
      SetConditionDefinition(definitions, word, NO);

  NSArray *flagKeys = swift ? @[@"OTHER_SWIFT_FLAGS"] : @[@"WARNING_CFLAGS", @"OTHER_CFLAGS", @"OTHER_CPLUSPLUSFLAGS"];
  if (!swift && ![@[@"cpp", @"cc", @"cxx", @"mm", @"hpp", @"hh", @"hxx"] containsObject:extension])
    flagKeys = @[@"WARNING_CFLAGS", @"OTHER_CFLAGS"];
  for (NSString *flagKey in flagKeys)
  {
    NSArray *flags = ConditionWords(ConditionExpand(ConditionSettingText(settings[flagKey]), settings));
    for (NSUInteger i = 0; i < [flags count]; i++)
    {
      NSString *flag = flags[i];
      BOOL undefine = [flag hasPrefix:@"-U"];
      if ([flag hasPrefix:@"-D"] || undefine)
      {
        NSString *definition = [flag substringFromIndex:2];
        if (![definition length] && i + 1 < [flags count]) definition = flags[++i];
        SetConditionDefinition(definitions, definition, undefine);
      }
    }
  }
  if (!swift && [settings[@"ENABLE_NS_ASSERTIONS"] isEqual:@"NO"]) definitions[@"NS_BLOCK_ASSERTIONS"] = @"1";
  return definitions;
}

+ (NSDictionary *)conditionalCompilerSettingsForFile:(NSString *)file
                                            inProject:(NSDictionary *)projectDict
                                               atPath:(NSString *)owningProjectPath
{
  NSString *extension = [[file pathExtension] lowercaseString];
  BOOL swift = [extension isEqual:@"swift"];
  NSDictionary *selection = [self buildSelectionForProject:projectDict];
  NSDictionary *destination = selection[@"Destination"];
  NSString *path = owningProjectPath ?: projectDict[PCXcodeProjectMarker];
  NSMutableDictionary *definitions = [NSMutableDictionary dictionary];
  BOOL external = NO;
  BOOL gnuStep = [destination[@"GNUstep"] boolValue];
  BOOL apple = NO, linuxTarget = NO;
#ifdef GNUSTEP
  if (!path) gnuStep = YES;
#endif
#ifdef __APPLE__
  linuxTarget = destination[@"Toolchain"] != nil || (gnuStep && [destination[@"Unavailable"] boolValue]);
  apple = !linuxTarget;
#else
  linuxTarget = YES;
#endif
  if (!swift)
  {
    BOOL header = [@[@"h", @"hh", @"hpp", @"hxx"] containsObject:extension];
    BOOL cpp = [@[@"cc", @"cpp", @"cxx", @"mm", @"hpp", @"hh", @"hxx"] containsObject:extension];
    definitions[@"GNUSTEP"] = gnuStep ? @"1" : (id)[NSNull null];
    definitions[@"__APPLE__"] = definitions[@"__MACH__"] = apple ? @"1" : (id)[NSNull null];
    definitions[@"__linux__"] = linuxTarget ? @"1" : (id)[NSNull null];
    if (!header)
    {
      definitions[@"__OBJC__"] = [@[@"m", @"mm"] containsObject:extension] ? @"1" : (id)[NSNull null];
      definitions[@"__cplusplus"] = cpp ? @"" : (id)[NSNull null];
      if (cpp)
      {
        definitions[@"true"] = @"1";
        definitions[@"false"] = @"0";
      }
    }
    // The value depends on the compiler's version.
    definitions[@"__GNUC__"] = @"";
    external = header;
  }
  else
  {
    definitions[@"os(macOS)"] = @(apple);
    definitions[@"os(Linux)"] = @(linuxTarget);
    for (NSString *os in @[@"iOS", @"tvOS", @"watchOS", @"visionOS", @"Windows"])
      definitions[[NSString stringWithFormat:@"os(%@)", os]] = @NO;
  }
  NSString *architecture = destination[@"Architecture"] ?: (selection ? nil : NativeArchitecture());
  if ([architecture length])
  {
    BOOL arm = [architecture isEqual:@"arm64"];
    BOOL intel = [architecture isEqual:@"x86_64"];
    if (swift)
    {
      definitions[@"arch(arm64)"] = @(arm);
      definitions[@"arch(x86_64)"] = @(intel);
    }
    else
    {
      definitions[@"__aarch64__"] = arm ? @"1" : (id)[NSNull null];
      definitions[@"__arm64__"] = arm && apple ? @"1" : (id)[NSNull null];
      definitions[@"__x86_64__"] = intel ? @"1" : (id)[NSNull null];
    }
  }

  if (path)
  {
    NSDictionary *project = nil;
    NSDictionary *objects = ProjectObjects(ProjectBundlePath(path), &project);
    NSString *targetName = selection[@"Scheme"][@"RunTarget"] ?: [selection[@"Scheme"][@"Targets"] firstObject];
    NSDictionary *target = nil;
    for (NSString *identifier in project[@"targets"])
      if ([objects[identifier][@"name"] isEqual:targetName]) { target = objects[identifier]; break; }
    if (!target)
    {
      // A file in a nested project may be compiled by one of its own targets.
      for (NSDictionary *row in [self targetMembershipOfFile:file inProjectAtPath:path])
        if ([row[@"Member"] boolValue]) { target = objects[row[@"Identifier"]]; break; }
    }
    NSString *configuration = selection[@"Configuration"];
    NSString *root = [ProjectBundlePath(path) stringByDeletingLastPathComponent];
    NSArray *projectConfigs = ResolvedConfigurations(objects, project, nil, root);
    NSArray *targetConfigs = target ? ResolvedConfigurations(objects, project, target, root) : @[];
    NSDictionary *projectConfig = Named(projectConfigs, configuration);
    NSDictionary *targetConfig = Named(targetConfigs, configuration);
    NSDictionary *settings = (targetConfig ?: projectConfig)[@"ResolvedSettings"] ?: @{};
    BOOL externalSettings = [projectConfig[@"ResolvedIncomplete"] boolValue] || [targetConfig[@"ResolvedIncomplete"] boolValue]
      || (!swift && [ConditionSettingText(settings[@"GCC_PREFIX_HEADER"]) length] > 0) || !target;
    NSDictionary *chosen = ConditionDefinitions(settings, extension, gnuStep);

    /* A flag defined only in another configuration is known to be absent in
     * this one, unless an external settings file might define it. */
    if (!externalSettings)
      for (NSDictionary *config in [projectConfigs arrayByAddingObjectsFromArray:targetConfigs])
        for (NSString *name in ConditionDefinitions(config[@"ResolvedSettings"], extension, gnuStep))
          if (!chosen[name] && !definitions[name]) definitions[name] = [NSNull null];
    [definitions addEntriesFromDictionary:chosen];
    external |= externalSettings;
    if (swift && apple)
    {
      NSString *sdk = [ConditionSettingText(settings[@"SDKROOT"]) lowercaseString];
      NSString *os = nil;
      if ([sdk containsString:@"iphone"]) os = @"iOS";
      else if ([sdk containsString:@"appletv"]) os = @"tvOS";
      else if ([sdk containsString:@"watch"]) os = @"watchOS";
      else if ([sdk containsString:@"xros"] || [sdk containsString:@"visionos"]) os = @"visionOS";
      if (os)
      {
        definitions[@"os(macOS)"] = @NO;
        definitions[[NSString stringWithFormat:@"os(%@)", os]] = @YES;
      }
    }
  }
  return @{@"Definitions":definitions, @"ExternalDefinitions":@(external)};
}

// --- Building with xcodebuild

static NSData *RunToolWithEnvironment(NSString *tool, NSArray *arguments, NSDictionary *environment)
{
  NSTask *task = [[NSTask alloc] init];
  NSPipe *output = [NSPipe pipe];
  NSData *data = nil;

  [task setLaunchPath:PCLaunchPath(tool)];
  [task setArguments:arguments];
  if (environment) [task setEnvironment:environment];
  [task setStandardOutput:output];
  [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
  @try
  {
    [task launch];
    data = [[output fileHandleForReading] readDataToEndOfFile];
    [task waitUntilExit];
    if ([task terminationStatus] != 0)
    {
      data = nil;
    }
  }
  @catch (NSException *exception)
  {
    data = nil;
  }
  [task release];
  return data;
}

static NSData *RunTool(NSString *tool, NSArray *arguments)
{
  return RunToolWithEnvironment(tool, arguments, nil);
}

static id JSONFromTool(NSString *tool, NSArray *arguments)
{
  NSData *data = RunTool(tool, arguments);

  if (data == nil)
  {
    return nil;
  }
  return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}

/* The xcodebuild of a developer folder (Contents/Developer of Xcode), or
 * nil: the Command Line Tools have none. */
static NSString *XcodebuildOfDeveloperFolder(NSString *folder)
{
  NSString *path = [folder stringByAppendingPathComponent:@"usr/bin/xcodebuild"];

  return [folder length] && [[NSFileManager defaultManager] isExecutableFileAtPath:path] ? path : nil;
}

/* Xcode's own xcodebuild, which runs with its Xcode: DEVELOPER_DIR's, else
 * xcode-select's, else an Xcode in an Applications folder, as
 * /usr/bin/xcodebuild only works when xcode-select points at an Xcode and
 * not at the Command Line Tools. */
+ (NSString *)xcodebuildPath
{
  static NSString *found = nil;
  static BOOL     looked = NO;

  if (!looked)
  {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString      *folder = [[[NSProcessInfo processInfo] environment] objectForKey:@"DEVELOPER_DIR"];
    NSData        *selected;
    NSString      *path = XcodebuildOfDeveloperFolder(folder);

    looked = YES;
    if (path == nil && [fm isExecutableFileAtPath:@"/usr/bin/xcode-select"]
        && (selected = RunTool(@"/usr/bin/xcode-select", @[@"-p"])) != nil)
    {
      folder = [[[[NSString alloc] initWithData:selected encoding:NSUTF8StringEncoding] autorelease]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
      path = XcodebuildOfDeveloperFolder(folder);
    }
    if (path == nil)
    {
      NSArray *applications = @[@"/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]];

      for (NSString *applicationsFolder in applications)
      {
        NSMutableArray *names = [NSMutableArray array];

        for (NSString *name in [fm contentsOfDirectoryAtPath:applicationsFolder error:NULL])
        {
          if ([name hasPrefix:@"Xcode"] && [[name pathExtension] isEqual:@"app"]) [names addObject:name];
        }
        /* Xcode.app before Xcode-beta.app and others. */
        [names sortUsingSelector:@selector(compare:)];
        if ([names containsObject:@"Xcode.app"])
        {
          [names removeObject:@"Xcode.app"];
          [names insertObject:@"Xcode.app" atIndex:0];
        }
        for (NSString *name in names)
        {
          path = XcodebuildOfDeveloperFolder([[applicationsFolder stringByAppendingPathComponent:name]
                                              stringByAppendingPathComponent:@"Contents/Developer"]);
          if (path) break;
        }
        if (path) break;
      }
    }
    found = [path copy];
  }
  return found;
}

/* The schemes that xcodebuild can build, asked again when the project's
 * schemes change. */
+ (NSArray *)_xcodebuildSchemesOfProjectAtPath:(NSString *)path
{
  static NSMutableDictionary *cache = nil;
  NSString *signature = ProjectSignature(path);
  NSArray  *known;

  if (cache == nil)
  {
    cache = [NSMutableDictionary new];
  }
  known = [[cache objectForKey:path] objectForKey:@"Schemes"];
  if (known == nil || ![[[cache objectForKey:path] objectForKey:@"Signature"] isEqual:signature])
  {
    NSDictionary *list = JSONFromTool([self xcodebuildPath],
                                      @[@"-list", @"-json", @"-project", path]);

    known = [[list objectForKey:@"project"] objectForKey:@"schemes"];
    if (![known isKindOfClass:[NSArray class]])
    {
      known = [NSArray array];
    }
    [cache setObject:@{@"Schemes": known, @"Signature": signature} forKey:path];
  }
  return known;
}

/* -project, -scheme or -target, -configuration and the architectures. */
+ (NSArray *)_xcodebuildSelectionForProject:(NSDictionary *)projectDict
                                  selection:(NSDictionary *)selection
                               knownSchemes:(NSArray *)knownSchemes
{
  NSString       *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSDictionary   *scheme = [selection objectForKey:@"Scheme"];
  NSDictionary   *destination = [selection objectForKey:@"Destination"];
  NSString       *name = [scheme objectForKey:@"Name"];
  NSMutableArray *arguments;

  if (path == nil || name == nil || [[scheme objectForKey:@"Unavailable"] boolValue]
      || [[destination objectForKey:@"Unavailable"] boolValue] || [destination objectForKey:@"Toolchain"])
  {
    return nil;
  }
  NSDictionary *reference = [scheme objectForKey:@"RunReference"] ?: [[scheme objectForKey:@"BuildReferences"] firstObject];
  BOOL useScheme = ![[scheme objectForKey:@"ProjectCenter"] boolValue] && [knownSchemes containsObject:name];
  NSString *owner = useScheme ? path : ReferenceProjectPath(reference, path);
  arguments = [NSMutableArray arrayWithObjects:@"-project", owner, nil];
  if (useScheme)
  {
    [arguments addObjectsFromArray:@[@"-scheme", name,
                                     @"-configuration", [selection objectForKey:@"Configuration"]]];
    if ([destination objectForKey:@"Destination"])
    {
      [arguments addObjectsFromArray:@[@"-destination", [destination objectForKey:@"Destination"]]];
    }
    return arguments;
  }

  /* Without a scheme there is no run destination: ask for its
   * architectures instead. */
  NSString *target = [reference objectForKey:@"Name"] ?: [scheme objectForKey:@"RunTarget"];
  if (target == nil)
  {
    target = [[scheme objectForKey:@"Targets"] firstObject];
  }
  if (target == nil)
  {
    target = name;
  }
  [arguments addObjectsFromArray:@[@"-target", target,
                                   @"-configuration", [selection objectForKey:@"Configuration"]]];
  if ([[destination objectForKey:@"BuildOnly"] boolValue])
  {
    [arguments addObject:@"ONLY_ACTIVE_ARCH=NO"];
  }
  else if ([destination objectForKey:@"Architecture"]
           && ![[destination objectForKey:@"Architecture"] isEqual:NativeArchitecture()])
  {
    [arguments addObjectsFromArray:@[@"-arch", [destination objectForKey:@"Architecture"]]];
  }
  return arguments;
}

+ (NSArray *)xcodebuildArgumentsForProject:(NSDictionary *)projectDict
                                    action:(NSString *)action
                                 selection:(NSDictionary *)selection
                              knownSchemes:(NSArray *)knownSchemes
{
  NSArray *arguments = [self _xcodebuildSelectionForProject:projectDict
                                                  selection:selection
                                               knownSchemes:knownSchemes];

  /* -quiet leaves the warnings, errors and the result. */
  return [arguments arrayByAddingObjectsFromArray:@[@"-quiet", action]];
}

+ (NSArray *)xcodebuildArgumentsForProject:(NSDictionary *)projectDict
                                    action:(NSString *)action
{
  NSString *path = [projectDict objectForKey:PCXcodeProjectMarker];

  if (path == nil || [self xcodebuildPath] == nil)
  {
    return nil;
  }
  NSDictionary *selection = [self buildSelectionForProject:projectDict];
  return [self xcodebuildArgumentsForProject:projectDict
                                      action:action
                                   selection:selection
                                knownSchemes:[[[selection objectForKey:@"Scheme"] objectForKey:@"ProjectCenter"] boolValue]
                                  ? @[] : [self _xcodebuildSchemesOfProjectAtPath:path]];
}

+ (BOOL)canRunProject:(NSDictionary *)projectDict
{
  NSDictionary *selection = [self buildSelectionForProject:projectDict];

  if (![projectDict objectForKey:PCXcodeProjectMarker]) return YES;
  return [[selection objectForKey:@"Scheme"] objectForKey:@"RunTarget"] != nil
    && ![[[selection objectForKey:@"Destination"] objectForKey:@"BuildOnly"] boolValue];
}

+ (NSString *)launchArchitectureForProject:(NSDictionary *)projectDict
{
  NSString *architecture = [[[self buildSelectionForProject:projectDict]
                             objectForKey:@"Destination"] objectForKey:@"Architecture"];

  return [architecture isEqual:NativeArchitecture()] ? nil : architecture;
}

+ (NSString *)GNUstepBuildTool
{
  return [[NSBundle bundleForClass:self] pathForResource:@"pc-xcode-build" ofType:@"py"];
}

+ (NSString *)crossToolchainForProject:(NSDictionary *)projectDict
{
  return [[[[self buildSelectionForProject:projectDict] objectForKey:@"Destination"]
           objectForKey:@"Toolchain"] objectForKey:@"Path"];
}

+ (NSString *)buildScriptForProject:(NSDictionary *)projectDict
{
  NSString *script = [projectDict objectForKey:@"XCODE_BuildScript"];
  if (script && [[[[self buildSelectionForProject:projectDict] objectForKey:@"Scheme"]
                  objectForKey:@"ProjectCenter"] boolValue])
    return nil;
  return script;
}

static NSString *BuildDirectoryKey(NSString *value)
{
  NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
  const unsigned char *bytes = [data bytes];
  uint64_t hash = UINT64_C(14695981039346656037);
  for (NSUInteger i = 0; i < [data length]; i++)
    hash = (hash ^ bytes[i]) * UINT64_C(1099511628211);
  return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

+ (NSString *)crossBuildDirectoryForProject:(NSDictionary *)projectDict
{
  NSDictionary *selection = [self buildSelectionForProject:projectDict];
  NSString *toolchain = [[[selection objectForKey:@"Destination"] objectForKey:@"Toolchain"] objectForKey:@"Path"];
  if (toolchain == nil) return nil;
  NSString *root = [[projectDict objectForKey:PCXcodeProjectMarker] stringByDeletingLastPathComponent];
  NSString *folder = [NSString stringWithFormat:@"%@-%@", [toolchain lastPathComponent], BuildDirectoryKey(toolchain)];
  NSString *configuration = [selection objectForKey:@"Configuration"];
  NSString *variant = [NSString stringWithFormat:@"%@-%@", [configuration lastPathComponent],
                        BuildDirectoryKey(configuration)];
  return [root stringByAppendingPathComponent:[NSString stringWithFormat:@"build/ProjectCenter/Cross/%@/%@/%@",
          folder, BuildDirectoryKey(SchemeKey([selection objectForKey:@"Scheme"])), variant]];
}

+ (NSArray *)GNUstepBuildArgumentsForProject:(NSDictionary *)projectDict action:(NSString *)action
{
  NSString *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSString *tool = [self GNUstepBuildTool];
  if (!path || !tool || ![self buildsWithGNUstepForProject:projectDict]
      || [self buildScriptForProject:projectDict]) return nil;
  NSDictionary *selection = [self buildSelectionForProject:projectDict];
  NSDictionary *scheme = [selection objectForKey:@"Scheme"];
  if ([[scheme objectForKey:@"Unavailable"] boolValue]
      || [[[selection objectForKey:@"Destination"] objectForKey:@"Unavailable"] boolValue]) return nil;
  NSMutableArray *references = [NSMutableArray array];
  NSDictionary *runReference = [scheme objectForKey:@"RunReference"];
  if (runReference) [references addObject:runReference];
  for (NSDictionary *reference in [scheme objectForKey:@"BuildReferences"])
    if (![references containsObject:reference]) [references addObject:reference];
#ifdef _WIN32
  /* MSYS2's python, not a native one: the script runs gnustep-config, a shell
   * script, and MSYS2 hands the native compiler Windows paths. */
  NSString *python = @"/usr/bin/python3";
#else
  NSString *python = @"python3";
#endif
  NSMutableArray *arguments = [NSMutableArray arrayWithObjects:python, PCMSYS2Path(tool),
    @"--project", PCMSYS2Path(path), @"--configuration", [selection objectForKey:@"Configuration"] ?: @"Debug", nil];
  if ([references count])
  {
    for (NSDictionary *reference in references)
      [arguments addObjectsFromArray:@[@"--target-reference", PCMSYS2Path(ReferenceProjectPath(reference, path)),
                                      [reference objectForKey:@"Identifier"]]];
  }
  else
  {
    for (NSString *target in [scheme objectForKey:@"Targets"])
      [arguments addObjectsFromArray:@[@"--target", target]];
  }
  NSString *buildDirectory = [self crossBuildDirectoryForProject:projectDict];
  if (buildDirectory)
    [arguments addObjectsFromArray:@[@"--build-dir", PCMSYS2Path(buildDirectory)]];
  NSString *theme = [self themeForProject:projectDict];
  if (theme.length) [arguments addObjectsFromArray:@[@"--theme", theme]];
  if ([action isEqual:@"describe"]) [arguments addObject:@"--describe"];
  else [arguments addObjectsFromArray:@[@"--action", action]];
#if !defined(__APPLE__) && !defined(_WIN32)
  /* A build for this computer registers the application with a desktop entry,
   * so that the desktop shows its windows with its name and icon. */
  if (buildDirectory == nil && ![action isEqual:@"describe"])
    [arguments addObject:@"--desktop-entry"];
#endif
  return arguments;
}

+ (NSString *)builtExecutableForProject:(NSDictionary *)projectDict
{
  static NSMutableDictionary *executables = nil;
  NSString     *path = [projectDict objectForKey:PCXcodeProjectMarker];
  NSDictionary *selection;
  NSString     *target;
  NSArray      *arguments;
  NSString     *key;
  NSString     *executable;

  if (path && [self buildsWithGNUstepForProject:projectDict]
      && ![self buildScriptForProject:projectDict])
  {
    if (![[[self buildSelectionForProject:projectDict] objectForKey:@"Scheme"] objectForKey:@"RunTarget"]) return nil;
    NSArray *arguments = [self GNUstepBuildArgumentsForProject:projectDict action:@"describe"];
    if (!arguments) return nil;
    NSData *data = RunToolWithEnvironment(@"/usr/bin/env", arguments, [self buildEnvironmentForProject:projectDict]);
    NSDictionary *description = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    return [description objectForKey:@"executable"];
  }
  if (path == nil || [self xcodebuildPath] == nil)
  {
    return nil;
  }
  selection = [self buildSelectionForProject:projectDict];
  target = [[selection objectForKey:@"Scheme"] objectForKey:@"RunTarget"];
  if (target == nil)
  {
    return nil;
  }
  arguments = [self _xcodebuildSelectionForProject:projectDict
                                         selection:selection
                                      knownSchemes:[self _xcodebuildSchemesOfProjectAtPath:path]];
  key = [[arguments componentsJoinedByString:@"\n"] stringByAppendingFormat:@"\n%@",
         ProjectSignature(path)];
  if (executables == nil)
  {
    executables = [NSMutableDictionary new];
  }
  executable = [executables objectForKey:key];
  if (executable != nil)
  {
    return executable;
  }
  for (NSDictionary *entry in JSONFromTool([self xcodebuildPath],
                                           [arguments arrayByAddingObjectsFromArray:
                                            @[@"-showBuildSettings", @"-json"]]))
  {
    NSDictionary *settings = [entry objectForKey:@"buildSettings"];
    NSString     *directory = [settings objectForKey:@"TARGET_BUILD_DIR"];
    NSString     *relative = [settings objectForKey:@"EXECUTABLE_PATH"];

    if ([[entry objectForKey:@"target"] isEqual:target] && directory && relative)
    {
      executable = [directory stringByAppendingPathComponent:relative];
      [executables setObject:executable forKey:key];
      break;
    }
  }
  return executable;
}

// --- GNUstep on macOS

static BOOL IsGNUstepMakefiles(NSString *path)
{
  return [path length] && [[NSFileManager defaultManager] fileExistsAtPath:
                           [path stringByAppendingPathComponent:@"GNUstep.sh"]];
}

+ (NSString *)GNUstepMakefilesWithEnvironment:(NSDictionary *)environment
                                  toolFolders:(NSArray *)toolFolders
                              makefileFolders:(NSArray *)makefileFolders
{
  NSMutableArray *folders = [NSMutableArray array];
  NSString       *path = [environment objectForKey:@"GNUSTEP_MAKEFILES"];

  if (IsGNUstepMakefiles(path)) return path;
  [folders addObjectsFromArray:[[environment objectForKey:@"PATH"] componentsSeparatedByString:@":"]];
  [folders addObjectsFromArray:toolFolders];
  for (NSString *folder in folders)
  {
    NSString *config = [folder stringByAppendingPathComponent:@"gnustep-config"];
    NSData   *output;

    if (![folder length] || ![[NSFileManager defaultManager] isExecutableFileAtPath:config]) continue;
    output = RunTool(config, @[@"--variable=GNUSTEP_MAKEFILES"]);
    path = output ? [[[[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] autorelease]
                     stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : nil;
    if (IsGNUstepMakefiles(path)) return path;
  }
  for (path in makefileFolders)
  {
    if (IsGNUstepMakefiles(path)) return path;
  }
  return nil;
}

+ (NSString *)GNUstepMakefilesInFolder:(NSString *)path
{
  NSArray *relative = @[@"", @"share/GNUstep/Makefiles", @"System/Library/Makefiles",
                        @"Library/Makefiles", @"lib/GNUstep/Makefiles", @"GNUstep/System/Library/Makefiles"];

  path = [[path stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
          stringByExpandingTildeInPath];
  if (![path length]) return nil;
  if ([[path lastPathComponent] isEqual:@"GNUstep.sh"]) path = [path stringByDeletingLastPathComponent];
  for (NSString *folder in relative)
  {
    NSString *makefiles = [folder length] ? [path stringByAppendingPathComponent:folder] : path;

    if (IsGNUstepMakefiles(makefiles)) return [makefiles stringByStandardizingPath];
  }
  return nil;
}

+ (NSString *)chosenGNUstep
{
  NSString *chosen = [[NSUserDefaults standardUserDefaults] stringForKey:PCGNUstepDefault];

  chosen = [chosen stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  return [chosen length] ? chosen : nil;
}

+ (NSString *)foundGNUstepMakefiles
{
  static id makefiles = nil;

  if (makefiles == nil)
  {
    /* A GUI application has a short PATH, so the usual places are tried too:
     * GNUstep's own layout, Homebrew and MacPorts. */
    makefiles = [self GNUstepMakefilesWithEnvironment:[[NSProcessInfo processInfo] environment]
                                          toolFolders:@[@"/usr/GNUstep/System/Tools",
                                                        @"/usr/GNUstep/Local/Tools", @"/usr/local/bin",
                                                        @"/opt/homebrew/bin", @"/opt/local/bin"]
                                      makefileFolders:@[@"/usr/GNUstep/System/Library/Makefiles",
                                                        @"/usr/local/share/GNUstep/Makefiles",
                                                        @"/opt/homebrew/share/GNUstep/Makefiles",
                                                        @"/opt/local/GNUstep/System/Library/Makefiles",
                                                        @"/opt/local/share/GNUstep/Makefiles"]];
    makefiles = makefiles ? [makefiles retain] : [[NSNull null] retain];
  }
  return makefiles == [NSNull null] ? nil : makefiles;
}

+ (NSString *)GNUstepMakefiles
{
  NSString *chosen = [self chosenGNUstep];

  /* A chosen installation that has no GNUstep.sh is no GNUstep, rather than
   * quietly another one. */
  return chosen ? [self GNUstepMakefilesInFolder:chosen] : [self foundGNUstepMakefiles];
}

+ (NSDictionary *)GNUstepEnvironmentForMakefiles:(NSString *)makefiles
{
  NSData              *output;
  NSString            *text;
  NSMutableDictionary *environment = [NSMutableDictionary dictionary];
  NSString            *last = nil;

  if (!IsGNUstepMakefiles(makefiles)) return nil;
  /* The environment GNUstep.sh sets up, as a shell that sources it has. */
  output = RunTool(@"/bin/sh", @[@"-c", @". \"$1/GNUstep.sh\" >/dev/null 2>&1 && exec /usr/bin/env",
                                 @"sh", makefiles]);
  text = output ? [[[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] autorelease] : nil;
  for (NSString *line in [text componentsSeparatedByString:@"\n"])
  {
    NSRange equals = [line rangeOfString:@"="];
    NSString *name = equals.location == NSNotFound ? nil : [line substringToIndex:equals.location];

    if ([name length] && [name rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:
          @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"] invertedSet]].location
        == NSNotFound)
    {
      [environment setObject:[line substringFromIndex:equals.location + 1] forKey:name];
      last = name;
    }
    else if (last && [line length])
    {
      /* A value with a line break. */
      [environment setObject:[NSString stringWithFormat:@"%@\n%@", [environment objectForKey:last], line]
                      forKey:last];
    }
  }
  return [environment objectForKey:@"GNUSTEP_MAKEFILES"] ? environment : nil;
}

+ (NSDictionary *)GNUstepEnvironment
{
  static id       environment = nil;
  static NSString *environmentMakefiles = nil;
  NSString        *makefiles = [self GNUstepMakefiles];

  /* Made again when another GNUstep is chosen. */
  if (environment == nil || !(makefiles == environmentMakefiles || [makefiles isEqual:environmentMakefiles]))
  {
    [environment release];
    [environmentMakefiles release];
    environmentMakefiles = [makefiles copy];
    environment = [self GNUstepEnvironmentForMakefiles:makefiles];
    environment = environment ? [environment retain] : [[NSNull null] retain];
  }
  return environment == [NSNull null] ? nil : environment;
}

+ (NSDictionary *)buildEnvironmentForProject:(NSDictionary *)projectDict
                            baseEnvironment:(NSDictionary *)environment
{
  NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:environment];
  NSString *theme = [self themeForProject:projectDict];

  if ([theme length]) [result setObject:theme forKey:@"GNUSTEP_APPLICATION_THEME"];
  else [result removeObjectForKey:@"GNUSTEP_APPLICATION_THEME"];
  return result;
}

+ (NSDictionary *)buildEnvironmentForProject:(NSDictionary *)projectDict
{
  NSDictionary *environment = [self GNUstepBuildEnvironmentForProject:projectDict];
  if (environment == nil && [self crossToolchainForProject:projectDict] != nil)
    return nil;
  return [self buildEnvironmentForProject:projectDict
                          baseEnvironment:environment ?: [[NSProcessInfo processInfo] environment]];
}

+ (NSDictionary *)GNUstepBuildEnvironmentForProject:(NSDictionary *)projectDict
{
#ifdef _WIN32
  /* The environment that GNUstep.sh's shell prints is in MSYS2's form
   * (PATH=/usr/bin:...), which MSYS2's tools don't expect from a native parent.
   * ProjectCenter is started from a console that has sourced GNUstep.sh. */
  return nil;
#else
  NSString *toolchain = [self crossToolchainForProject:projectDict];
  if (toolchain)
  {
    NSDictionary *environment = [self GNUstepEnvironmentForMakefiles:toolchain];
    return [[environment objectForKey:@"GNUSTEP_TOOLCHAIN"] length] ? environment : nil;
  }
  return [self GNUstepEnvironment];
#endif
}

+ (BOOL)buildsWithGNUstepForProject:(NSDictionary *)projectDict
{
#ifdef GNUSTEP
  return YES;
#else
  if ([projectDict objectForKey:PCXcodeProjectMarker] == nil) return NO;
  return [[[[self buildSelectionForProject:projectDict] objectForKey:@"Destination"]
           objectForKey:@"GNUstep"] boolValue];
#endif
}

@end
