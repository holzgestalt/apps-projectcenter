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
  [filePath release]; [projectPath release]; [targets release];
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
  if ((filePath == file || [filePath isEqual:file]) &&
      (projectPath == project || [projectPath isEqual:project])) return;
  ASSIGNCOPY(filePath, file);
  ASSIGNCOPY(projectPath, project);
  [[scrollView contentView] scrollToPoint:NSZeroPoint];
  [self reload];
}

- (void)reload
{
  while ([[form subviews] count]) [[[form subviews] lastObject] removeFromSuperview];
  ASSIGN(targets, [PCXcodeProject targetMembershipOfFile:filePath inProjectAtPath:projectPath]);
  top = 10;

  if (![filePath length])
  {
    [self addLabel:@"Select a file" heading:NO detail:YES];
  }
  else
  {
    NSString *extension = [filePath pathExtension];
    NSString *type = [extension length] ? [[UTType typeWithFilenameExtension:extension] localizedDescription] : nil;
    [self addLabel:@"Identity and Type" heading:YES detail:NO];
    [self addLabel:[filePath lastPathComponent] heading:NO detail:NO];
    [self addLabel:type ?: ([extension length] ? [extension uppercaseString] : @"File") heading:NO detail:YES];
    [self addLabel:filePath heading:NO detail:YES];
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
        [self addLabel:@"Membership is unavailable for this file" heading:NO detail:YES];
      for (NSUInteger i = 0; i < [targets count]; i++)
      {
        NSDictionary *target = targets[i];
        NSButton *check = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
        [check setButtonType:NSButtonTypeSwitch];
        [check setTitle:target[@"Name"]];
        [[check cell] setControlSize:NSControlSizeSmall];
        [check setFont:[NSFont systemFontOfSize:11]];
        [check setState:[target[@"Member"] boolValue] ? NSControlStateValueOn : NSControlStateValueOff];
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
  [[NSWorkspace sharedWorkspace] selectFile:filePath inFileViewerRootedAtPath:[filePath stringByDeletingLastPathComponent]];
}

- (void)changeMembership:(NSButton *)sender
{
  NSInteger index = [sender tag];
  if (index < 0 || (NSUInteger)index >= [targets count]) return;
  NSString *error = nil;
  BOOL saved = [PCXcodeProject setFile:filePath member:[sender state] == NSControlStateValueOn
                             ofTarget:targets[index][@"Identifier"] inProjectAtPath:projectPath error:&error];
  if (!saved) PCRunAlert(@"Target Membership", @"%@", @"OK", nil, nil, error ?: @"The project could not be updated.");
  [self reload];
}

@end
