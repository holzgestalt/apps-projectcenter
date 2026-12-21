/* The file inspector for the project window and interface editor.
 * Distributed under the GNU General Public License, version 2 or later. */
#import <ProjectCenter/PCCompat.h>
#import "PCFileInspector.h"
#import "PCXcodeProject.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface PCFileInspectorDocumentView : NSView
@end

@implementation PCFileInspectorDocumentView
- (BOOL)isFlipped { return YES; }
@end

/* One row per target for all the files: State is on when every file is a
 * member, off when none is, and mixed otherwise. A target can be changed
 * only when it can for every file. nil when a file is outside the project. */
static NSArray *MergedMembership(NSArray *files, NSString *project)
{
  NSArray *membership = [PCXcodeProject targetMembershipOfFiles:files inProjectAtPath:project];
  NSMutableArray *rows = [NSMutableArray array];
  NSMutableDictionary *rowsByTarget = [NSMutableDictionary dictionary];

  if (![membership count]) return nil;
  for (id targets in membership)
  {
    if (![targets isKindOfClass:[NSArray class]]) return nil;
    for (NSDictionary *target in targets)
    {
      NSMutableDictionary *row = rowsByTarget[target[@"Identifier"]];
      id detail = target[@"Detail"] ?: [NSNull null];
      if (!row)
      {
        row = [NSMutableDictionary dictionaryWithDictionary:@{@"Name": target[@"Name"],
                                                              @"Identifier": target[@"Identifier"],
                                                              @"Members": @0, @"Count": @0,
                                                              @"Editable": @YES, @"Detail": detail}];
        rowsByTarget[target[@"Identifier"]] = row;
        [rows addObject:row];
      }
      row[@"Count"] = @([row[@"Count"] unsignedIntegerValue] + 1);
      if ([target[@"Member"] boolValue]) row[@"Members"] = @([row[@"Members"] unsignedIntegerValue] + 1);
      if (![target[@"Editable"] boolValue]) row[@"Editable"] = @NO;
      if (![row[@"Detail"] isEqual:detail]) row[@"DetailsDiffer"] = @YES;
    }
  }
  for (NSMutableDictionary *row in rows)
  {
    NSUInteger members = [row[@"Members"] unsignedIntegerValue];
    if ([row[@"Count"] unsignedIntegerValue] != [files count]) row[@"Editable"] = @NO;
    row[@"State"] = @(members == 0 ? NSControlStateValueOff
                      : (members == [files count] ? NSControlStateValueOn : NSControlStateValueMixed));
    if ([row[@"DetailsDiffer"] boolValue])
      row[@"Detail"] = [row[@"Editable"] boolValue] ? [NSNull null] : @"Not every selected file can change";
    if (row[@"Detail"] == [NSNull null]) [row removeObjectForKey:@"Detail"];
    [row removeObjectsForKeys:@[@"Members", @"Count", @"DetailsDiffer"]];
  }
  return rows;
}

@implementation PCFileInspector

- (id)init
{
  if ((self = [super init]))
  {
    scrollView = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 300, 400)];
    [scrollView setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [scrollView setHasVerticalScroller:YES];
    [scrollView setAutohidesScrollers:YES];
    [scrollView setDrawsBackground:NO];
    form = [[PCFileInspectorDocumentView alloc] initWithFrame:[[scrollView contentView] bounds]];
    [form setAutoresizingMask:NSViewWidthSizable];
    [scrollView setDocumentView:form];
    [self reload];
  }
  return self;
}

- (void)dealloc
{
  [filePaths release]; [projectPath release]; [targets release];
  [form release]; [scrollView release];
  [super dealloc];
}

- (NSView *)view { return scrollView; }

- (void)addView:(NSView *)view height:(CGFloat)height
{
  [view setFrame:NSMakeRect(12, top, MAX(0, NSWidth([form bounds]) - 24), height)];
  [view setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  [form addSubview:view];
  top += height;
}

- (void)addLabel:(NSString *)text heading:(BOOL)heading detail:(BOOL)detail
{
  CGFloat height = 19;
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
  [label setEditable:NO];
  [label setSelectable:!heading];
  [label setBezeled:NO];
  [label setDrawsBackground:NO];
  [label setFont:heading ? [NSFont boldSystemFontOfSize:12] : [NSFont systemFontOfSize:11]];
  [label setTextColor:detail ? [NSColor secondaryLabelColor] : [NSColor labelColor]];
  [[label cell] setUsesSingleLineMode:YES];
  [[label cell] setLineBreakMode:NSLineBreakByTruncatingMiddle];
  [label setStringValue:text];
  [label setToolTip:heading ? nil : text];
  [self addView:label height:height];
}

- (void)setFilePath:(NSString *)file projectPath:(NSString *)project
{
  [self setFilePaths:[file length] ? @[file] : nil projectPath:project];
}

- (void)setFilePaths:(NSArray *)files projectPath:(NSString *)project
{
  if (![files count]) files = nil;
  if ((filePaths == files || [filePaths isEqual:files]) &&
      (projectPath == project || [projectPath isEqual:project])) return;
  ASSIGNCOPY(filePaths, files);
  ASSIGNCOPY(projectPath, project);
  [[scrollView contentView] scrollToPoint:NSZeroPoint];
  [self reload];
}

- (void)reload
{
  while ([[form subviews] count]) [[[form subviews] lastObject] removeFromSuperview];
  ASSIGN(targets, [projectPath length] ? MergedMembership(filePaths, projectPath) : nil);
  top = 10;

  if (![filePaths count])
  {
    [self addLabel:@"Select a file" heading:NO detail:YES];
  }
  else
  {
    NSUInteger count = [filePaths count];
    NSMutableSet *types = [NSMutableSet set];
    for (NSString *file in filePaths)
    {
      NSString *extension = [file pathExtension];
      NSString *type = [extension length] ? [[UTType typeWithFilenameExtension:extension] localizedDescription] : nil;
      [types addObject:type ?: ([extension length] ? [extension uppercaseString] : @"File")];
    }
    [self addLabel:@"Identity and Type" heading:YES detail:NO];
    if (count == 1)
    {
      [self addLabel:[filePaths[0] lastPathComponent] heading:NO detail:NO];
      [self addLabel:[types anyObject] heading:NO detail:YES];
      [self addLabel:filePaths[0] heading:NO detail:YES];
    }
    else
    {
      NSUInteger shown = count > 8 ? 7 : count;
      [self addLabel:[NSString stringWithFormat:@"%lu Files", (unsigned long)count] heading:NO detail:NO];
      [self addLabel:[types count] == 1 ? [types anyObject] : @"Multiple Types" heading:NO detail:YES];
      for (NSUInteger i = 0; i < shown; i++)
        [self addLabel:[filePaths[i] lastPathComponent] heading:NO detail:YES];
      if (shown < count)
        [self addLabel:[NSString stringWithFormat:@"and %lu more", (unsigned long)(count - shown)] heading:NO detail:YES];
    }
    NSButton *reveal = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
    [reveal setTitle:@"Reveal in File Manager"];
    [reveal setBezelStyle:NSBezelStyleRounded];
    [[reveal cell] setControlSize:NSControlSizeSmall];
    [reveal setTarget:self];
    [reveal setAction:@selector(revealFile:)];
    [self addView:reveal height:24];

    if ([projectPath length])
    {
      top += 12;
      [self addLabel:@"Target Membership" heading:YES detail:NO];
      if (![targets count])
        [self addLabel:count == 1 ? @"Membership is unavailable for this file"
                                  : @"Membership is unavailable for these files" heading:NO detail:YES];
      for (NSUInteger i = 0; i < [targets count]; i++)
      {
        NSDictionary *target = targets[i];
        NSButton *check = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
        [check setButtonType:NSButtonTypeSwitch];
        [check setTitle:target[@"Name"]];
        [[check cell] setControlSize:NSControlSizeSmall];
        [check setFont:[NSFont systemFontOfSize:11]];
        NSControlStateValue state = [target[@"State"] integerValue];
        [check setAllowsMixedState:state == NSControlStateValueMixed];
        [check setState:state];
        [check setEnabled:[target[@"Editable"] boolValue]];
        [check setTarget:self];
        [check setAction:@selector(changeMembership:)];
        [check setTag:i];
        [check setToolTip:target[@"Detail"] ?: target[@"Name"]];
        [self addView:check height:21];
        if (target[@"Detail"]) [self addLabel:target[@"Detail"] heading:NO detail:YES];
      }
    }
  }
  [form setFrameSize:NSMakeSize(NSWidth([[scrollView contentView] bounds]), top + 12)];
  [scrollView reflectScrolledClipView:[scrollView contentView]];
}

- (void)revealFile:(id)sender
{
  if ([filePaths count] == 1)
  {
    NSString *file = filePaths[0];
    [[NSWorkspace sharedWorkspace] selectFile:file inFileViewerRootedAtPath:[file stringByDeletingLastPathComponent]];
    return;
  }
  NSMutableArray *urls = [NSMutableArray array];
  for (NSString *file in filePaths) [urls addObject:[NSURL fileURLWithPath:file]];
  [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:urls];
}

- (void)changeMembership:(NSButton *)sender
{
  NSInteger index = [sender tag];
  if (index < 0 || (NSUInteger)index >= [targets count]) return;
  /* A click on a mixed or unchecked box adds every file, as in Xcode; the
   * box's own next state is not used, as it cycles through mixed. */
  BOOL member = [targets[index][@"State"] integerValue] != NSControlStateValueOn;
  NSString *error = nil;
  BOOL saved = [PCXcodeProject setFiles:filePaths member:member
                              ofTarget:targets[index][@"Identifier"] inProjectAtPath:projectPath error:&error];
  if (!saved) PCRunAlert(@"Target Membership", @"%@", @"OK", nil, nil, error ?: @"The project could not be updated.");
  [self reload];
}

@end
