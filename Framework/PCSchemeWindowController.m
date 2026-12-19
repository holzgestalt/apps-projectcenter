/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import "PCSchemeWindowController.h"
#import "PCXcodeProject.h"
#import <ProjectCenter/PCCompat.h>
#import <ProjectCenter/PCProjectWindow.h>

@interface PCSchemeTargetPicker : NSView <NSSearchFieldDelegate>
{
  NSArray *groups;
  NSPopUpButton *targets;
}
- (instancetype)initWithGroups:(NSArray *)groups;
- (NSDictionary *)selectedTarget;
@end

@implementation PCSchemeTargetPicker

- (instancetype)initWithGroups:(NSArray *)entries
{
  if ((self = [super initWithFrame:NSMakeRect(0, 0, 365, 66)]))
  {
    groups = [entries copy];
    NSSearchField *search = [[[NSSearchField alloc] initWithFrame:NSMakeRect(0, 36, 365, 26)] autorelease];
    [[search cell] setPlaceholderString:@"Filter projects and targets"];
    [search setDelegate:self];
    [self addSubview:search];
    targets = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 1, 365, 29) pullsDown:NO] autorelease];
    [[targets menu] setAutoenablesItems:NO];
    [self addSubview:targets];
    [self _fill:@""];
  }
  return self;
}

- (void)dealloc
{
  [groups release];
  [super dealloc];
}

- (void)_fill:(NSString *)query
{
  [targets removeAllItems];
  NSMenuItem *first = nil;
  for (NSDictionary *group in groups)
  {
    NSString *name = [group objectForKey:@"Name"];
    BOOL started = NO;
    for (NSDictionary *target in [group objectForKey:@"Targets"])
    {
      NSString *title = [target objectForKey:@"Name"];
      if ([query length] && [title rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound
          && [name rangeOfString:query options:NSCaseInsensitiveSearch].location == NSNotFound)
        continue;
      if (!started)
      {
        if ([targets numberOfItems]) [[targets menu] addItem:[NSMenuItem separatorItem]];
        [targets addItemWithTitle:name];
        [[targets lastItem] setEnabled:NO];
        started = YES;
      }
      /* The project name also identifies the selection while the popup is closed. */
      [targets addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", [name lastPathComponent], title]];
      NSMenuItem *item = [targets lastItem];
      [item setRepresentedObject:target];
      if (first == nil) first = item;
    }
  }
  if (first) [targets selectItem:first];
  else [targets addItemWithTitle:@"No matching targets"];
  [targets setEnabled:first != nil];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
  [self _fill:[[notification object] stringValue]];
}

- (NSDictionary *)selectedTarget
{
  return [[targets selectedItem] representedObject];
}
@end

@interface PCSchemeWindowController () <NSTableViewDataSource, NSTableViewDelegate>
{
  NSDictionary *metadata;
  PCProjectWindow *projectWindow;
  NSArray *schemes;
  NSTableView *table;
  NSButton *renameButton;
  NSButton *removeButton;
}
@end

@implementation PCSchemeWindowController

- (void)dealloc
{
  [table setDelegate:nil];
  [table setDataSource:nil];
  [metadata release];
  [schemes release];
  [super dealloc];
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
  NSPanel *window = [[[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 660, 360)
      styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO] autorelease];
  [window setHidesOnDeactivate:NO];
  [window setMinSize:NSMakeSize(470, 240)];
  [window setReleasedWhenClosed:NO];
  [self setWindow:window];
  [window center];
  NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12, 49, 636, 299)] autorelease];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [scroll setHasVerticalScroller:YES];
  [scroll setBorderType:NSBezelBorder];
  table = [[[NSTableView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
  for (NSArray *spec in @[@[@"Visible", @"Show", @60], @[@"Name", @"Scheme", @230],
                           @[@"Target", @"Build Target", @310]])
  {
    NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:[spec objectAtIndex:0]] autorelease];
    [[column headerCell] setStringValue:[spec objectAtIndex:1]];
    [column setWidth:[[spec objectAtIndex:2] doubleValue]];
    BOOL check = [[column identifier] isEqual:@"Visible"];
    if (check)
    {
      NSButtonCell *cell = [[[NSButtonCell alloc] initTextCell:@""] autorelease];
      [cell setButtonType:NSButtonTypeSwitch];
      [column setDataCell:cell];
      [column setResizingMask:NSTableColumnNoResizing];
    }
    [column setEditable:check];
    [table addTableColumn:column];
  }
  [table setAllowsEmptySelection:YES];
  [table setDelegate:self];
  [table setDataSource:self];
  [scroll setDocumentView:table];
  [[window contentView] addSubview:scroll];
  [self _button:@"Add Target…" action:@selector(_add:) x:12 width:108];
  renameButton = [self _button:@"Rename…" action:@selector(_rename:) x:122 width:96];
  removeButton = [self _button:@"Remove" action:@selector(_remove:) x:220 width:90];
}

- (NSString *)_projectPath
{
  return [metadata objectForKey:@"XCODE_PROJECT_PATH"];
}

- (void)showForProject:(NSDictionary *)projectDict owner:(PCProjectWindow *)owner
{
  ASSIGN(metadata, projectDict);
  projectWindow = owner;
  if (table == nil) [self loadWindow];
  [[self window] setTitle:[NSString stringWithFormat:@"Schemes — %@", [metadata objectForKey:@"PROJECT_NAME"]]];
  [self _reloadSelecting:nil];
  [self showWindow:self];
  [[self window] makeKeyAndOrderFront:self];
}

- (void)_reloadSelecting:(NSString *)key
{
  ASSIGN(schemes, [PCXcodeProject managedSchemesAtPath:[self _projectPath]]);
  [table reloadData];
  for (NSUInteger i = 0; i < [schemes count]; i++)
    if ([[[schemes objectAtIndex:i] objectForKey:@"Identifier"] isEqual:key])
    { [table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO]; break; }
  [self _refreshActions];
  [projectWindow updateBuildSelection];
}

- (NSDictionary *)_selection
{
  NSInteger row = [table selectedRow];
  return row >= 0 && row < [schemes count] ? [schemes objectAtIndex:row] : nil;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return [schemes count]; }

- (id)tableView:(NSTableView *)view objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  NSDictionary *scheme = [schemes objectAtIndex:row];
  if (![[column identifier] isEqual:@"Target"]) return [scheme objectForKey:[column identifier]];
  if ([[scheme objectForKey:@"Unavailable"] boolValue]) return @"Target unavailable";
  NSDictionary *target = [scheme objectForKey:@"Target"];
  if (target)
    return [NSString stringWithFormat:@"%@ / %@", [[target objectForKey:@"Project"] lastPathComponent],
            [[scheme objectForKey:@"Targets"] firstObject]];
  return [[scheme objectForKey:@"Targets"] componentsJoinedByString:@", "];
}

- (void)tableView:(NSTableView *)view setObjectValue:(id)value forTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  if (![[column identifier] isEqual:@"Visible"]) return;
  NSDictionary *scheme = [schemes objectAtIndex:row];
  NSString *key = [scheme objectForKey:@"Identifier"];
  [PCXcodeProject setScheme:scheme visible:[value boolValue] atPath:[self _projectPath]];
  [self _reloadSelecting:key];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
  [self _refreshActions];
}

- (void)_refreshActions
{
  BOOL custom = [[[self _selection] objectForKey:@"ProjectCenter"] boolValue];
  [renameButton setEnabled:custom];
  [removeButton setEnabled:custom];
}

- (NSString *)_askForName:(NSString *)name target:(NSDictionary *)target identifier:(NSString *)identifier
{
  NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 280, 24)] autorelease];
  [field setStringValue:name];
  NSString *title = identifier ? @"Rename Scheme" : @"Name the Scheme";
  NSString *message = nil;

  while (PCRunFormPanel(title, message, field, @"Save"))
  {
    NSString *key = [PCXcodeProject saveSchemeNamed:[field stringValue] target:target
                                        identifier:identifier atPath:[self _projectPath]];
    if (key) return key;
    message = @"Enter a nonempty name that no other scheme uses.";
  }
  return nil;
}

- (void)_add:(id)sender
{
  PCSchemeTargetPicker *picker = [[[PCSchemeTargetPicker alloc]
    initWithGroups:[PCXcodeProject schemeTargetGroupsAtPath:[self _projectPath]]] autorelease];
  if (!PCRunFormPanel(@"Choose a Build Target", nil, picker, @"Continue")) return;
  NSDictionary *target = [picker selectedTarget];
  if (target == nil) return;
  NSString *key = [self _askForName:[target objectForKey:@"Name"] target:target identifier:nil];
  if (key)
  {
    [PCXcodeProject selectScheme:key configuration:nil destination:nil forProject:metadata];
    [self _reloadSelecting:key];
  }
}

- (void)_rename:(id)sender
{
  NSDictionary *scheme = [self _selection];
  if (![[scheme objectForKey:@"ProjectCenter"] boolValue]) return;
  NSString *key = [self _askForName:[scheme objectForKey:@"Name"] target:[scheme objectForKey:@"Target"]
                          identifier:[scheme objectForKey:@"Identifier"]];
  if (key) [self _reloadSelecting:key];
}

- (void)_remove:(id)sender
{
  [PCXcodeProject removeManagedScheme:[self _selection] atPath:[self _projectPath]];
  [self _reloadSelecting:nil];
}
@end
