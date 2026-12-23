/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import "PCToolchain.h"
#import "PCDeployment.h"
#import "PCXcodeProject.h"

NSString * const PCToolchainsDidChangeNotification = @"PCToolchainsDidChangeNotification";

static NSString * const RegisteredToolchains = @"PCRegisteredToolchains";
static NSCountedSet *builds;
static NSMutableSet *setups;

static NSString *CanonicalPath(NSString *path)
{
  return [[[path stringByExpandingTildeInPath] stringByStandardizingPath] stringByResolvingSymlinksInPath];
}

@implementation PCToolchain

+ (void)initialize
{
  if (self == [PCToolchain class])
  {
    builds = [NSCountedSet new];
    setups = [NSMutableSet new];
  }
}

+ (NSString *)defaultFolder
{
  return [PCDeployment toolchainsFolder];
}

+ (NSString *)standardPathForDistribution:(NSString *)distribution
                                  release:(NSString *)release
                             architecture:(NSString *)architecture
{
  return [[self defaultFolder] stringByAppendingPathComponent:
          [NSString stringWithFormat:@"%@-%@-%@", distribution, release, architecture]];
}

+ (NSDictionary *)installationAtPath:(NSString *)path
{
  path = CanonicalPath(path);
  if (![path isAbsolutePath]) return nil;
  NSFileManager *files = [NSFileManager defaultManager];
  NSString *environment = [path stringByAppendingPathComponent:@"GNUstep.sh"];

  if (![files isReadableFileAtPath:environment]
      || ![files isExecutableFileAtPath:[path stringByAppendingPathComponent:@"bin/clang"]]
      || ![files isExecutableFileAtPath:[path stringByAppendingPathComponent:@"bin/gnustep-config"]]
      || ![files fileExistsAtPath:[path stringByAppendingPathComponent:@"sysroot/opt/gnustep/lib/libgnustep-gui.so"]])
  {
    return nil;
  }

  NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfFile:
                              [path stringByAppendingPathComponent:@"Toolchain.plist"]];
  NSString *distribution = [metadata objectForKey:@"Distribution"];
  NSString *release = [metadata objectForKey:@"Release"];
  NSString *arch = [metadata objectForKey:@"Architecture"];

  if (metadata == nil)
  {
    /* Older installers describe the target in the generated script header.
     * A folder renamed since installation still has the same target. */
    NSString *contents = [NSString stringWithContentsOfFile:environment encoding:NSUTF8StringEncoding error:NULL];
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:
                                    @"(?m)^# to build for (debian|fedora) ([^ ]+) ([^ ]+) \\("
                                    options:NSRegularExpressionCaseInsensitive error:NULL];
    NSTextCheckingResult *match = [pattern firstMatchInString:contents ?: @"" options:0
                                                        range:NSMakeRange(0, [contents length])];
    if (match)
    {
      distribution = [[contents substringWithRange:[match rangeAtIndex:1]] lowercaseString];
      release = [contents substringWithRange:[match rangeAtIndex:2]];
      arch = [contents substringWithRange:[match rangeAtIndex:3]];
    }
  }

  if (!([distribution isEqual:@"debian"] || [distribution isEqual:@"fedora"])
      || ![release isKindOfClass:[NSString class]] || [release length] == 0
      || ![@[@"arm64", @"amd64", @"aarch64", @"x86_64"] containsObject:arch ?: @""])
  {
    return nil;
  }
  NSString *cpu = ([arch isEqual:@"arm64"] || [arch isEqual:@"aarch64"]) ? @"arm64" : @"x86_64";
  NSString *name = [NSString stringWithFormat:@"%@ %@ · %@", [distribution capitalizedString], release, cpu];
  return @{@"Path":path, @"Name":name, @"Distribution":distribution, @"Release":release,
           @"Architecture":arch, @"CPU":cpu,
           @"Swift":@([files isExecutableFileAtPath:[path stringByAppendingPathComponent:@"bin/swiftc"]])};
}

+ (NSArray *)installations
{
  NSString *root = [self defaultFolder];
  NSArray *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:NULL];
  NSMutableSet *paths = [NSMutableSet set];
  NSMutableDictionary *results = [NSMutableDictionary dictionary];

  for (NSString *entry in entries)
    [paths addObject:[root stringByAppendingPathComponent:entry]];
  for (id path in [[NSUserDefaults standardUserDefaults] arrayForKey:RegisteredToolchains])
    if ([path isKindOfClass:[NSString class]]) [paths addObject:path];
  for (NSString *path in paths)
  {
    NSDictionary *installation = [self installationAtPath:path];
    if (installation) [results setObject:installation forKey:[installation objectForKey:@"Path"]];
  }
  return [[results allValues] sortedArrayUsingDescriptors:@[
    [NSSortDescriptor sortDescriptorWithKey:@"Name" ascending:YES],
    [NSSortDescriptor sortDescriptorWithKey:@"Path" ascending:YES]]];
}

+ (BOOL)registerInstallationAtPath:(NSString *)path
{
  NSString *folder = [[self installationAtPath:path] objectForKey:@"Path"];
  if (folder == nil) return NO;
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSMutableArray *paths = [NSMutableArray arrayWithArray:[defaults arrayForKey:RegisteredToolchains] ?: @[]];

  if (![paths containsObject:folder])
  {
    [paths addObject:folder];
    [defaults setObject:paths forKey:RegisteredToolchains];
    [self postChange];
  }
  return YES;
}

+ (void)postChange
{
  [[NSNotificationCenter defaultCenter] postNotificationName:PCToolchainsDidChangeNotification object:self];
}

+ (NSArray *)setupArgumentsForDistribution:(NSString *)distribution release:(NSString *)release
                              architecture:(NSString *)architecture folder:(NSString *)folder
{
  NSString *script = [PCDeployment pathOfResource:@"make-toolchain.sh"];
  if (!distribution.length || !release.length || !architecture.length || !folder.length || !script)
    return nil;
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSString *sources = [[defaults stringForKey:@"GNUstepSources"] stringByExpandingTildeInPath];
  NSString *compiler = [[defaults stringForKey:@"GNUstepSwiftCompiler"] stringByExpandingTildeInPath];
  NSString *resources = [[defaults stringForKey:@"GNUstepSwiftResources"] stringByExpandingTildeInPath];
  NSMutableArray *args = [NSMutableArray arrayWithArray:@[script, @"--distribution", distribution,
                         @"--arch", architecture, @"--release", release]];

  if (sources.length) [args addObjectsFromArray:@[@"--sources", sources]];
  if ([defaults objectForKey:@"GNUstepSwift"] == nil || [defaults boolForKey:@"GNUstepSwift"])
    [args addObject:@"--swift"];
  if (compiler.length) [args addObjectsFromArray:@[@"--swift-compiler", compiler]];
  if (resources.length) [args addObjectsFromArray:@[@"--swift-resources", resources]];
  if ([defaults objectForKey:@"GNUstepSwiftObjCInterop"] && ![defaults boolForKey:@"GNUstepSwiftObjCInterop"])
    [args addObject:@"--no-swift-objc-interop"];
  for (NSString *theme in [PCDeployment themeSources])
    [args addObjectsFromArray:@[@"--theme", theme]];
  [args addObject:[folder stringByExpandingTildeInPath]];
  return args;
}

+ (NSArray *)themeArgumentsForInstallation:(NSDictionary *)installation
{
  NSString       *folder = [installation objectForKey:@"Path"];
  NSMutableArray *args = [[[self setupArgumentsForDistribution:[installation objectForKey:@"Distribution"]
                                                       release:[installation objectForKey:@"Release"]
                                                  architecture:[installation objectForKey:@"Architecture"]
                                                        folder:folder] mutableCopy] autorelease];

  if (args == nil) return nil;
  [args insertObjects:@[@"--only", @"theme"] atIndexes:[NSIndexSet indexSetWithIndexesInRange:
                                                        NSMakeRange([args count] - 1, 2)]];
  return args;
}

+ (NSArray *)themesAtPath:(NSString *)path
{
  path = [path stringByExpandingTildeInPath];
  if (![path length]) return [NSArray array];
  return [PCXcodeProject themesInPkgConfigFolders:
          @[[path stringByAppendingPathComponent:@"sysroot/opt/gnustep/lib/pkgconfig"],
            [path stringByAppendingPathComponent:@"lib/pkgconfig"]]];
}

+ (BOOL)beginSetupAtPath:(NSString *)path
{
  path = CanonicalPath(path);
  if ([setups containsObject:path] || [builds containsObject:path]) return NO;
  [setups addObject:path];
  [self postChange];
  return YES;
}

+ (void)endSetupAtPath:(NSString *)path
{
  [setups removeObject:CanonicalPath(path)];
  [self postChange];
}

+ (BOOL)isSettingUpAtPath:(NSString *)path
{
  return path != nil && [setups containsObject:CanonicalPath(path)];
}

+ (BOOL)beginBuildAtPath:(NSString *)path
{
  path = CanonicalPath(path);
  if ([setups containsObject:path]) return NO;
  [builds addObject:path];
  return YES;
}

+ (void)endBuildAtPath:(NSString *)path
{
  [builds removeObject:CanonicalPath(path)];
}

@end
