/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2001-2021 Free Software Foundation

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

#import "PCProfileRecorder.h"
#import "PCProfile.h"
#import <stdlib.h>
#import <string.h>

#ifndef GNUSTEP
#import <libproc.h>
#endif

static NSString *PCExecutablePath(NSInteger pid)
{
#ifdef GNUSTEP
  NSString *link = [NSString stringWithFormat:@"/proc/%ld/exe", (long)pid];
  return [[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:link error:NULL];
#else
  char path[PROC_PIDPATHINFO_MAXSIZE];
  if (proc_pidpath((int)pid, path, sizeof(path)) <= 0)
    return nil;
  return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:path length:strlen(path)];
#endif
}

static NSString *PCApplicationBundlePath(NSString *executable)
{
  NSString *directory = [executable stringByDeletingLastPathComponent];
  while ([directory length] > 1)
  {
    if ([[[directory pathExtension] lowercaseString] isEqualToString:@"app"])
      return directory;
    directory = [directory stringByDeletingLastPathComponent];
  }
  return nil;
}

static BOOL PCRunRecorder(NSString *executable, NSArray *arguments, NSString *output,
                          NSString *log, NSString **failure)
{
  NSFileManager *manager = [NSFileManager defaultManager];
  if (![manager createFileAtPath:log contents:nil attributes:nil] ||
      (output && ![manager createFileAtPath:output contents:nil attributes:nil]))
  {
    *failure = @"Could not create the recording files.";
    return NO;
  }
  NSFileHandle *logHandle = [NSFileHandle fileHandleForWritingAtPath:log];
  NSFileHandle *outputHandle = output ? [NSFileHandle fileHandleForWritingAtPath:output] : logHandle;
  NSTask *task = [[NSTask alloc] init];
  [task setLaunchPath:executable];
  [task setArguments:arguments];
  [task setStandardOutput:outputHandle];
  [task setStandardError:logHandle];
  [task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
  BOOL success = NO;
  @try
  {
    [task launch];
    [task waitUntilExit];
    success = [task terminationStatus] == 0;
    if (!success)
    {
      NSString *diagnostic = [NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:NULL];
      *failure = [diagnostic length] ? diagnostic :
        [NSString stringWithFormat:@"%@ exited with status %d.", [executable lastPathComponent],
          [task terminationStatus]];
    }
  }
  @catch (NSException *exception)
  {
    *failure = [exception reason];
  }
  if (output)
    [outputHandle closeFile];
  [logHandle closeFile];
  [task release];
  return success;
}

#ifndef GNUSTEP
static BOOL PCSymbolicateTrace(NSString *trace, NSString *output, NSString *executable,
                               NSString *bundle, NSString *folder)
{
  NSArray *arguments = [NSArray arrayWithObjects:@"xctrace", @"symbolicate",
    @"--input", trace, @"--output", output, nil];
  NSFileManager *manager = [NSFileManager defaultManager];
  NSString *dSYM = [bundle stringByAppendingString:@".dSYM"];
  if (!dSYM || ![manager fileExistsAtPath:dSYM])
    dSYM = [executable stringByAppendingString:@".dSYM"];

  // A symbolication issue must leave the original recording available for export.
  NSString *failure = nil;
  NSString *log = [folder stringByAppendingPathComponent:@"symbolication.log"];
  if (dSYM && [manager fileExistsAtPath:dSYM])
  {
    NSArray *explicitSymbols = [arguments arrayByAddingObjectsFromArray:
      [NSArray arrayWithObjects:@"--dsym", dSYM, nil]];
    if (PCRunRecorder(@"/usr/bin/xcrun", explicitSymbols, nil, log, &failure))
      return YES;
    [manager removeItemAtPath:output error:NULL];
  }
  return PCRunRecorder(@"/usr/bin/xcrun", arguments, nil, log, &failure);
}

static BOOL PCExportTimeProfile(NSString *trace, NSString *xml, NSString *log, NSString **failure)
{
  return PCRunRecorder(@"/usr/bin/xcrun",
    [NSArray arrayWithObjects:@"xctrace", @"export", @"--input", trace, @"--xpath",
      @"/trace-toc/run[@number=\"1\"]/data/table[@schema=\"time-profile\"]", @"--output", xml, nil],
    nil, log, failure);
}
#endif

PCProfile *PCRecordProfile(NSInteger pid, NSInteger seconds, NSString **failure)
{
  NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ProjectCenterProfiler.XXXXXX"];
  char *directory = strdup([pattern fileSystemRepresentation]);
  if (!directory || !mkdtemp(directory))
  {
    free(directory);
    *failure = @"Could not create a temporary recording directory.";
    return nil;
  }
  NSFileManager *manager = [NSFileManager defaultManager];
  NSString *folder = [manager stringWithFileSystemRepresentation:directory length:strlen(directory)];
  free(directory);

  NSString *executable = PCExecutablePath(pid);
  NSString *bundle = PCApplicationBundlePath(executable);
  NSString *process = [NSString stringWithFormat:@"%ld", (long)pid];
  NSString *duration = [NSString stringWithFormat:@"%ld", (long)seconds];
  NSString *log = [folder stringByAppendingPathComponent:@"recorder.log"];
  PCProfile *profile = nil;

#ifdef GNUSTEP
  NSString *data = [folder stringByAppendingPathComponent:@"perf.data"];
  NSString *script = [folder stringByAppendingPathComponent:@"stacks.txt"];
  if (PCRunRecorder(@"/usr/bin/env",
    [NSArray arrayWithObjects:@"perf", @"record", @"-e", @"cpu-clock:u", @"-F", @"99",
     @"--call-graph", @"dwarf", @"--pid", process, @"-o", data, @"--", @"/bin/sleep", duration, nil],
    nil, log, failure) &&
      PCRunRecorder(@"/usr/bin/env",
    [NSArray arrayWithObjects:@"perf", @"script", @"-i", data, @"-F", @"comm,tid,time,ip,sym,dso", nil],
    script, log, failure))
  {
    NSError *readError = nil;
    NSString *text = [NSString stringWithContentsOfFile:script encoding:NSUTF8StringEncoding error:&readError];
    if (text)
      profile = [PCProfile profileWithPerfScript:text];
    else
      *failure = [readError localizedDescription];
  }
#else
  NSString *trace = [folder stringByAppendingPathComponent:@"Recording.trace"];
  NSString *symbolicated = [folder stringByAppendingPathComponent:@"Symbolicated.trace"];
  NSString *xml = [folder stringByAppendingPathComponent:@"stacks.xml"];
  if (PCRunRecorder(@"/usr/bin/xcrun",
    [NSArray arrayWithObjects:@"xctrace", @"record", @"--template", @"Time Profiler", @"--no-prompt",
     @"--attach", process, @"--time-limit", [duration stringByAppendingString:@"s"], @"--output", trace, nil],
    nil, log, failure))
  {
    NSString *symbolicationFailure = nil;
    BOOL exported = PCSymbolicateTrace(trace, symbolicated, executable, bundle, folder) &&
      PCExportTimeProfile(symbolicated, xml, log, &symbolicationFailure);
    if (!exported)
    {
      [manager removeItemAtPath:xml error:NULL];
      exported = PCExportTimeProfile(trace, xml, log, failure);
    }
    if (exported)
    {
      NSError *parseError = nil;
      profile = [PCProfile profileWithTimeProfilerURL:[NSURL fileURLWithPath:xml] error:&parseError];
      if (!profile)
        *failure = [parseError localizedDescription] ?: @"Could not read the exported Time Profiler samples.";
    }
  }
#endif

  [profile setApplicationExecutable:executable bundle:bundle];
  [manager removeItemAtPath:folder error:NULL];
  return profile;
}
