/*
   GNUstep ProjectCenter
   Copyright (C) 2026 Free Software Foundation, Inc.
   This file is distributed under the GNU General Public License, version 2
   of the License, or (at your option) any later version.
*/

#import "PCThemesWindowController.h"
#import "PCToolchainWindowController.h"
#import "PCToolchain.h"
#import "PCDeployment.h"
#import "PCScriptRunner.h"
#import <ProjectCenter/PCCompat.h>

/* Themes that every toolchain and the container image have: GTK4Native,
 * which make-toolchain.sh builds unless --no-theme, and libs-gui's own. */
static NSArray *IncludedThemes(void)
{
  return @[@[@"GTK4Native", @"Included in every toolchain"],
           @[@"Default", @"Part of libs-gui"],
           @[@"Classic", @"Part of libs-gui"]];
}

@interface PCThemesWindowController () <NSTableViewDataSource, NSTableViewDelegate>
{
  NSTableView *table;
  NSButton *removeButton;
  NSPopUpButton *installations;
  NSTextField *status;
  NSTextView *logView;
  NSButton *installButton;
  NSButton *stopButton;
  NSArray *rows;
  NSArray *installedThemes;
  PCScriptRunner *task;
  NSString *jobFolder;
}
@end

@implementation PCThemesWindowController

+ (instancetype)sharedController
{
  static PCThemesWindowController *controller;
  if (controller == nil) controller = [self new];
  return controller;
}

- (NSButton *)_button:(NSString *)title action:(SEL)action frame:(NSRect)frame mask:(NSUInteger)mask
{
  NSButton *button = [[[NSButton alloc] initWithFrame:frame] autorelease];
  [button setTitle:title];
  [button setBezelStyle:NSBezelStyleRounded];
  [button setTarget:self];
  [button setAction:action];
  [button setAutoresizingMask:mask];
  [[[self window] contentView] addSubview:button];
  return button;
}

- (NSTableColumn *)_column:(NSString *)identifier title:(NSString *)title width:(CGFloat)width
{
  NSTableColumn *column = [[[NSTableColumn alloc] initWithIdentifier:identifier] autorelease];
  [[column headerCell] setStringValue:title];
  [column setWidth:width];
  [column setEditable:NO];
  [table addTableColumn:column];
  return column;
}

- (void)loadWindow
{
  /* A panel, as the Toolchains window. */
  NSPanel *window = [[[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 660, 500)
      styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered defer:NO] autorelease];
  [window setHidesOnDeactivate:NO];
  [window setTitle:@"GNUstep Themes"];
  [window setReleasedWhenClosed:NO];
  [window setMinSize:NSMakeSize(560, 420)];
  [self setWindow:window];
  [window center];
  NSView *content = [window contentView];

  NSTextField *intro = [NSTextField labelWithString:
    @"Themes that new cross toolchains and ProjectCenter's container image are built with."];
  [intro setFrame:NSMakeRect(16, 468, 628, 20)];
  [intro setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [content addSubview:intro];

  NSScrollView *tableScroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12, 270, 636, 192)] autorelease];
  [tableScroll setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [tableScroll setBorderType:NSBezelBorder];
  [tableScroll setHasVerticalScroller:YES];
  table = [[[NSTableView alloc] initWithFrame:[[tableScroll contentView] bounds]] autorelease];
  [self _column:@"Name" title:@"Theme" width:140];
  [[self _column:@"Source" title:@"Source" width:356] setResizingMask:NSTableColumnAutoresizingMask];
  [self _column:@"Toolchain" title:@"In Toolchain" width:110];
  [table setColumnAutoresizingStyle:NSTableViewLastColumnOnlyAutoresizingStyle];
  [table setAllowsMultipleSelection:YES];
  [table setDataSource:self];
  [table setDelegate:self];
  [tableScroll setDocumentView:table];
  [content addSubview:tableScroll];

  [self _button:@"Add Folder…" action:@selector(_addFolder:) frame:NSMakeRect(12, 234, 116, 28)
           mask:NSViewMaxXMargin | NSViewMinYMargin];
  [self _button:@"Add Git URL…" action:@selector(_addURL:) frame:NSMakeRect(130, 234, 124, 28)
           mask:NSViewMaxXMargin | NSViewMinYMargin];
  removeButton = [self _button:@"Remove" action:@selector(_remove:) frame:NSMakeRect(256, 234, 86, 28)
                          mask:NSViewMaxXMargin | NSViewMinYMargin];

  NSTextField *label = [NSTextField labelWithString:@"Toolchain:"];
  [label setFrame:NSMakeRect(16, 200, 74, 20)];
  [label setAutoresizingMask:NSViewMaxXMargin | NSViewMinYMargin];
  [content addSubview:label];
  installations = [[[NSPopUpButton alloc] initWithFrame:NSMakeRect(92, 196, 556, 28) pullsDown:NO] autorelease];
  [installations setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
  [installations setTarget:self];
  [installations setAction:@selector(_selectInstallation:)];
  [content addSubview:installations];

  NSScrollView *scroll = [[[NSScrollView alloc] initWithFrame:NSMakeRect(12, 68, 636, 120)] autorelease];
  [scroll setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
  [scroll setBorderType:NSBezelBorder];
  [scroll setHasVerticalScroller:YES];
  logView = [[[NSTextView alloc] initWithFrame:[[scroll contentView] bounds]] autorelease];
  [logView setEditable:NO];
  [logView setRichText:NO];
  [logView setFont:[NSFont userFixedPitchFontOfSize:11]];
  [logView setAutoresizingMask:NSViewWidthSizable];
  [[logView textContainer] setWidthTracksTextView:YES];
  [logView setVerticallyResizable:YES];
  [logView setMaxSize:NSMakeSize(1e7, 1e7)];
  [scroll setDocumentView:logView];
  [content addSubview:scroll];

  status = [NSTextField labelWithString:@""];
  [status setAutoresizingMask:NSViewWidthSizable | NSViewMaxYMargin];
  [status setFrame:NSMakeRect(16, 44, 628, 18)];
  [content addSubview:status];
  installButton = [self _button:@"Install in Toolchain" action:@selector(_install:)
                          frame:NSMakeRect(12, 10, 160, 28) mask:NSViewMaxXMargin | NSViewMaxYMargin];
  stopButton = [self _button:@"Stop" action:@selector(_stop:)
                       frame:NSMakeRect(174, 10, 68, 28) mask:NSViewMaxXMargin | NSViewMaxYMargin];
  [stopButton setEnabled:NO];

  [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_installationsChanged:)
                                               name:PCToolchainsDidChangeNotification object:nil];
  [self _reloadThemes];
  [self _refreshSelecting:nil];
}

- (void)showThemesForToolchainAtPath:(NSString *)path
{
  if (table == nil) [self loadWindow];
  [self showWindow:self];
  [self _refreshSelecting:[[PCToolchain installationAtPath:path] objectForKey:@"Path"]];
  [[self window] makeKeyAndOrderFront:self];
}

// --- The list of themes

- (void)_reloadThemes
{
  NSMutableArray *list = [NSMutableArray array];

  for (NSArray *included in IncludedThemes())
  {
    [list addObject:@{@"Name": [included objectAtIndex:0], @"Source": [included objectAtIndex:1]}];
  }
  for (NSString *source in [PCDeployment themeSources])
  {
    NSString *shown = [source rangeOfString:@"://"].location == NSNotFound && ![source hasPrefix:@"git@"]
      ? [source stringByAbbreviatingWithTildeInPath] : source;
    [list addObject:@{@"Name": [PCDeployment nameOfThemeSource:source] ?: @"", @"Source": shown,
                      @"Path": source}];
  }
  ASSIGN(rows, list);
  [table reloadData];
  [self _updateButtons];
}

- (void)_setThemeSources:(NSArray *)sources
{
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

  if ([sources count]) [defaults setObject:sources forKey:@"GNUstepThemes"];
  else [defaults removeObjectForKey:@"GNUstepThemes"];
  [defaults synchronize];
  [self _reloadThemes];
  /* What toolchains and the image are built with changed: Deployment's
   * Theme menus show it. */
  [PCToolchain postChange];
}

- (void)_addSource:(NSString *)source
{
  NSMutableArray *sources = [NSMutableArray arrayWithArray:[PCDeployment themeSources]];

  if ([sources containsObject:source])
  {
    [status setStringValue:@"That theme is in the list already."];
    return;
  }
  [sources addObject:source];
  [self _setThemeSources:sources];
  [status setStringValue:[NSString stringWithFormat:@"Added %@. Install it in a toolchain to use it there.",
                          [PCDeployment nameOfThemeSource:source]]];
}

- (void)_addFolder:(id)sender
{
  NSOpenPanel *panel = [NSOpenPanel openPanel];
  NSString *path;

  [panel setCanChooseDirectories:YES];
  [panel setCanChooseFiles:NO];
  [panel setMessage:@"Choose the source folder of a theme, with its GNUmakefile."];
  if ([panel runModal] != NSModalResponseOK) return;
  path = [[[panel URLs] firstObject] path];
  if (![[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"GNUmakefile"]])
  {
    [status setStringValue:@"That folder has no GNUmakefile, so it can't be built as a theme."];
    return;
  }
  [self _addSource:path];
}

- (void)_addURL:(id)sender
{
  NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(0, 4, 400, 24)] autorelease];
  NSString *url;

  [field setPlaceholderString:@"https://github.com/holzgestalt/GTK4Adwaita.git"];
  if (!PCRunFormPanel(@"Add Theme", @"The address of the theme's git repository. It is cloned each time "
                      @"a toolchain is made or its themes are installed.", field, @"Add Theme")) return;
  url = [[field stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if (![url length]) return;
  if ([url rangeOfString:@"://"].location == NSNotFound && ![url hasPrefix:@"git@"])
  {
    [status setStringValue:@"That is not a git URL (https://… or git@…)."];
    return;
  }
  [self _addSource:url];
}

- (void)_remove:(id)sender
{
  NSMutableArray *sources = [NSMutableArray arrayWithArray:[PCDeployment themeSources]];
  NSIndexSet *selected = [table selectedRowIndexes];
  NSUInteger row;

  for (row = [selected firstIndex]; row != NSNotFound; row = [selected indexGreaterThanIndex:row])
  {
    NSString *path = [[rows objectAtIndex:row] objectForKey:@"Path"];
    if (path) [sources removeObject:path];
  }
  [self _setThemeSources:sources];
  [table deselectAll:self];
  [status setStringValue:@"Removed. Toolchains keep the themes already built into them."];
}

- (void)_updateButtons
{
  NSIndexSet *selected = [table selectedRowIndexes];
  BOOL removable = [selected count] > 0;
  NSUInteger row;

  for (row = [selected firstIndex]; row != NSNotFound; row = [selected indexGreaterThanIndex:row])
  {
    if ([[rows objectAtIndex:row] objectForKey:@"Path"] == nil) removable = NO;
  }
  [removeButton setEnabled:removable && task == nil];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
  return [rows count];
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  NSDictionary *theme = [rows objectAtIndex:row];
  NSString *name = [theme objectForKey:@"Name"];

  if ([[column identifier] isEqual:@"Toolchain"])
  {
    if ([[installations selectedItem] representedObject] == nil) return @"";
    return [installedThemes containsObject:name] ? @"Installed" : @"Not installed";
  }
  return [theme objectForKey:[column identifier]];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
  [self _updateButtons];
}

// --- Toolchains

- (void)_refreshSelecting:(NSString *)path
{
  if (path == nil) path = [[[installations selectedItem] representedObject] objectForKey:@"Path"];
  [installations removeAllItems];
  for (NSDictionary *installation in [PCToolchain installations])
  {
    NSString *folder = [installation objectForKey:@"Path"];
    [installations addItemWithTitle:[NSString stringWithFormat:@"%@ — %@", [installation objectForKey:@"Name"],
                                     [folder stringByAbbreviatingWithTildeInPath]]];
    [[installations lastItem] setRepresentedObject:installation];
    if ([folder isEqual:path]) [installations selectItem:[installations lastItem]];
  }
  if ([installations numberOfItems] == 0) [installations addItemWithTitle:@"No installed cross toolchains"];
  [self _selectInstallation:self];
}

- (void)_installationsChanged:(NSNotification *)notification
{
  [self _refreshSelecting:nil];
}

- (void)_selectInstallation:(id)sender
{
  NSString *folder = [[[installations selectedItem] representedObject] objectForKey:@"Path"];

  ASSIGN(installedThemes, [PCToolchain themesAtPath:folder]);
  [table reloadData];
  [installButton setEnabled:folder != nil && task == nil && ![PCToolchain isSettingUpAtPath:folder]];
  [self _updateButtons];
}

- (void)_install:(id)sender
{
  NSDictionary *installation = [[installations selectedItem] representedObject];
  NSString *folder = [installation objectForKey:@"Path"];
  NSArray *arguments = [PCToolchain themeArgumentsForInstallation:installation];
  NSString *error = nil;

  if (folder == nil || task || jobFolder) return;
  if (arguments == nil)
  {
    [status setStringValue:@"ProjectCenter's toolchain setup script is missing."];
    return;
  }
  if (![PCToolchain beginSetupAtPath:folder])
  {
    [status setStringValue:@"This toolchain is already building or being updated."];
    return;
  }
  jobFolder = [folder copy];
  [logView setString:@""];
  [status setStringValue:[NSString stringWithFormat:@"Installing the themes in %@…", [folder lastPathComponent]]];
  task = [[PCScriptRunner runShellArguments:arguments
                                     output:^(NSString *text) { PCAppendLog(logView, text); }
                                 completion:^(int result, BOOL stopped)
    {
      [self _finish:stopped ? @"Stopped." : result == 0 ? @"The themes are installed."
                   : [NSString stringWithFormat:@"Installing the themes failed (exit %d). See the log.", result]];
    }
                                      error:&error] retain];
  if (task == nil)
  {
    [self _finish:error ?: @"The setup script could not start."];
    return;
  }
  [stopButton setEnabled:YES];
  [self _selectInstallation:self];
}

- (void)_finish:(NSString *)message
{
  NSString *folder = [jobFolder autorelease];

  jobFolder = nil;
  DESTROY(task);
  [PCToolchain endSetupAtPath:folder];
  [status setStringValue:message];
  [stopButton setEnabled:NO];
  [self _refreshSelecting:folder];
}

- (void)_stop:(id)sender
{
  if (![task isRunning]) return;
  [stopButton setEnabled:NO];
  [status setStringValue:@"Stopping…"];
  [task stop];
}

@end
