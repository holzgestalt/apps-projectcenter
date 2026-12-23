/*
 PCDeploymentEditor.m

 The Deployment tab of the Xcode project editor: the platforms that
 Archive builds shippable applications for, and the settings of each.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCDeploymentEditor.h"
#import "PCToolchain.h"
#import "PCToolchainWindowController.h"
#import "PCThemesWindowController.h"
#import "PCDeployment.h"
#import "PCPackageKind.h"
#import "PCXcodeProject.h"
#import "PCXcodeTarget.h"

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectWindow.h>

/* The form's document view, filled from the top. */
@interface PCDeploymentForm : NSView
@end

@implementation PCDeploymentForm
- (BOOL)isFlipped
{
  return YES;
}
@end

static const CGFloat FormMargin = 12;
static const CGFloat FieldSpacing = 8;

@implementation PCDeploymentEditor

- (void)awakeFromNib
{
  form = [[PCDeploymentForm alloc] initWithFrame:NSZeroRect];
  [formScroll setDocumentView:form];
  [[formScroll contentView] setPostsFrameChangedNotifications:YES];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(_sizeForm)
                                               name:NSViewFrameDidChangeNotification
                                             object:[formScroll contentView]];
  controls = [[NSMutableDictionary alloc] init];
  formRows = [[NSMutableArray alloc] init];
  deployments = [[NSMutableArray alloc] init];
  [platformsTable setTarget:self];
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(_toolchainsChanged:)
                                               name:PCToolchainsDidChangeNotification
                                             object:nil];
  /* No project nor target yet: only the note. */
  [self _fillAddButton];
  [self _showSelection];
}

- (void)dealloc
{
  [NSObject cancelPreviousPerformRequestsWithTarget:self];
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  [platformsTable setDataSource:nil];
  [platformsTable setDelegate:nil];
  for (id control in [controls allValues])
  {
    if ([control isKindOfClass:[NSTextField class]]) [control setDelegate:nil];
  }
  [controls release];
  [deployments release];
  [formRows release];
  [form release];
  [target release];
  [super dealloc];
}

- (void)setProject:(PCProject *)aProject
{
  project = aProject;
}

- (void)setOwner:(id)anOwner
{
  owner = anOwner;
}

/* The project the owner (the project editor) shows. */
- (NSString *)_projectPath
{
  if ([owner respondsToSelector:@selector(projectPath)])
  {
    return [owner projectPath];
  }
  return [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"];
}

- (PCXcodeTarget *)target { return target; }
- (NSArray *)deployments { return deployments; }
- (NSDictionary *)controls { return controls; }
- (NSButton *)makeToolchainButton { return makeToolchainButton; }

- (void)_toolchainsChanged:(NSNotification *)notification
{
  [self _updateForm];
}

- (void)makeToolchain:(id)sender
{
  NSInteger index = [self selectedIndex];

  if (index < 0 || index >= (NSInteger)[deployments count]) return;
  PCDeployment *deployment = [deployments objectAtIndex:index];
  [[PCToolchainWindowController sharedController] showToolchainsAtPath:
    [deployment valueForSetting:PCDeploymentSettingToolchain project:[project projectDict]]];
}

/* A GNUstep target, or a Mac application, which is also packaged for the
 * Linux distributions it lists. */
- (BOOL)_takesDistributions
{
  return [target buildsWithGNUstep] || [target isApplication];
}

- (PCDeployment *)_deploymentAtIndex:(NSInteger)index
{
  return index >= 0 && index < (NSInteger)[deployments count] ? [deployments objectAtIndex:index] : nil;
}

/* The formats of the deployments shown. */
- (NSArray *)_formats
{
  return [deployments valueForKey:@"format"];
}

- (void)setTarget:(PCXcodeTarget *)aTarget
{
  BOOL same = [[aTarget identifier] isEqual:[target identifier]];

  ASSIGN(target, aTarget);
  [self reload];
  if (!same) [self selectIndex:[deployments count] ? 0 : -1];
}

- (NSInteger)selectedIndex
{
  return [platformsTable selectedRow];
}

- (void)selectIndex:(NSInteger)index
{
  if (index >= 0 && index < (NSInteger)[deployments count])
  {
    [platformsTable selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
  }
  else
  {
    [platformsTable deselectAll:self];
  }
  [self _showSelection];
}

/* The add menu: the Linux packages the target doesn't have yet. */
- (void)_fillAddButton
{
  NSArray *present = [self _formats];

  [addButton removeAllItems];
  [addButton addItemWithTitle:@"+"];
  for (PCPackageKind *kind in [PCPackageKind kindsForOperatingSystem:PCOperatingSystemLinux])
  {
    if ([present containsObject:[kind format]]) continue;
    [addButton addItemWithTitle:[NSString stringWithFormat:@"%@ (%@)", [kind title], [kind summary]]];
    [[addButton lastItem] setRepresentedObject:[kind format]];
  }
  [addButton setHidden:![self _takesDistributions]];
  [removeButton setHidden:![self _takesDistributions]];
  [addButton setEnabled:([addButton numberOfItems] > 1)];
}

- (void)reload
{
  NSInteger       selected = [self selectedIndex];
  PCPackageFormat selectedFormat = [[self _deploymentAtIndex:selected] format];
  NSInteger       index;

  [deployments setArray:[PCDeployment deploymentsOfTarget:target]];
  [platformsTable reloadData];
  [self _fillAddButton];
  /* The same distribution stays selected; its form only takes the new
   * values, so a field being edited keeps its place. */
  index = selectedFormat ? (NSInteger)[[self _formats] indexOfObject:selectedFormat] : NSNotFound;
  if (index != NSNotFound && index == selected)
  {
    [self _updateForm];
    return;
  }
  if (index == NSNotFound) index = MIN(MAX(selected, 0), (NSInteger)[deployments count] - 1);
  [self selectIndex:index];
}

/* After an edit: the project editor reads the project again, and gives the
 * target back with its new settings. Later, as an edit may come from a
 * control the form makes again. */
- (void)_projectChanged
{
  [NSObject cancelPreviousPerformRequestsWithTarget:owner selector:@selector(reload) object:nil];
  if ([owner respondsToSelector:@selector(reload)])
  {
    [owner performSelector:@selector(reload) withObject:nil afterDelay:0];
  }
}

- (BOOL)_succeeded:(BOOL)done error:(NSString *)error
{
  if (!done)
  {
    PCRunAlert(@"Deployment", @"%@", @"OK", nil, nil, error ? error : @"The project could not be changed.");
  }
  [self _projectChanged];
  return done;
}

// --- Distributions

- (void)addPlatformOfFormat:(PCPackageFormat)format
{
  NSString *error = nil;
  BOOL     done = [PCDeployment addPackageFormat:format toTarget:target projectAtPath:[self _projectPath] error:&error];

  if (done)
  {
    /* Shown at once; the project editor's reload confirms it. */
    [deployments addObject:[PCDeployment deploymentWithFormat:format values:nil]];
    [platformsTable reloadData];
    [self selectIndex:[deployments count] - 1];
  }
  [self _succeeded:done error:error];
}

- (void)removePlatformAtIndex:(NSUInteger)index
{
  NSString *error = nil;
  BOOL     done;

  if (index >= [deployments count]) return;
  done = [PCDeployment removePackageFormat:[[deployments objectAtIndex:index] format]
                                fromTarget:target projectAtPath:[self _projectPath] error:&error];
  if (done)
  {
    [deployments removeObjectAtIndex:index];
    [platformsTable reloadData];
    [self selectIndex:MIN((NSInteger)index, (NSInteger)[deployments count] - 1)];
  }
  [self _succeeded:done error:error];
}

- (void)addPlatform:(id)sender
{
  PCPackageFormat format = [[sender selectedItem] representedObject];

  if (format) [self addPlatformOfFormat:format];
}

- (void)removePlatform:(id)sender
{
  if ([self selectedIndex] >= 0) [self removePlatformAtIndex:[self selectedIndex]];
}

- (BOOL)setValue:(NSString *)value forSetting:(PCDeploymentSetting)setting ofDeploymentAtIndex:(NSUInteger)index
{
  PCDeployment *deployment = [self _deploymentAtIndex:index];
  NSString     *old;
  NSString     *error = nil;
  BOOL         done;

  if (deployment == nil || target == nil) return NO;
  if ([setting isEqual:PCDeploymentSettingPackageFormat])
  {
    if ([value isEqual:[deployment format]]) return YES;
    done = [PCDeployment changeDeployment:deployment toFormat:value ofTarget:target
                            projectAtPath:[self _projectPath] error:&error];
    /* The reload finds another distribution in its place, and makes the
     * form again for its fields. */
    return [self _succeeded:done error:error];
  }
  value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  old = [deployment ownValueForSetting:setting];
  if ([(old ? old : @"") isEqual:(value ? value : @"")]) return YES;
  /* A value that is the default is left out, so it follows the project. */
  if ([value length] && [value isEqual:[deployment defaultValueForSetting:setting project:[project projectDict]]])
  {
    value = nil;
  }
  done = [PCDeployment setValue:value forSetting:setting ofDeployment:deployment target:target
                  projectAtPath:[self _projectPath] error:&error];
  if (done)
  {
    [deployment setOwnValue:value forSetting:setting];
    /* Architectures belong to the target: every deployment has them. */
    if ([setting isEqual:PCDeploymentSettingArchitectures])
    {
      for (PCDeployment *other in deployments)
      {
        [other setOwnValue:value forSetting:setting];
      }
    }
    [platformsTable reloadData];
    if ((NSInteger)index == [self selectedIndex]) [self _updateForm];
  }
  return [self _succeeded:done error:error];
}

// --- Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table
{
  return [deployments count];
}

- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  return [[deployments objectAtIndex:row] name];
}

- (BOOL)tableView:(NSTableView *)table shouldEditTableColumn:(NSTableColumn *)column row:(NSInteger)row
{
  return NO;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
  [self _showSelection];
}

// --- The form

- (NSTextField *)_labelWithTitle:(NSString *)title
{
  NSTextField *label = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];

  [label setStringValue:title];
  [label setEditable:NO];
  [label setSelectable:NO];
  [label setBezeled:NO];
  [label setBordered:NO];
  [label setDrawsBackground:NO];
  return label;
}

/* A section's title and its rule, as a row of the form. */
- (void)_addSectionTitle:(NSString *)title
{
  NSTextField *label = [self _labelWithTitle:title];
  NSBox       *separator = [[[NSBox alloc] initWithFrame:NSZeroRect] autorelease];

  [label setFont:[NSFont boldSystemFontOfSize:[NSFont systemFontSize]]];
  [form addSubview:label];
  [separator setBoxType:NSBoxSeparator];
  [form addSubview:separator];
  [formRows addObject:@[label, separator]];
}

/* The control of a field; -_sizeForm places it. */
- (id)_controlForField:(PCDeploymentField *)field
{
  id control;

  switch ([field type])
  {
    case PCDeploymentFieldTheme:
    case PCDeploymentFieldChoice:
      /* The Theme menu is filled with the installed themes by -_updateForm. */
      control = [[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
      for (PCDeploymentChoice *choice in [field choices])
      {
        [control addItemWithTitle:[choice title]];
        [[control lastItem] setRepresentedObject:[choice value]];
      }
      [control setAction:@selector(_choiceChanged:)];
      return control;
    case PCDeploymentFieldCheck:
      control = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
      [control setButtonType:NSButtonTypeSwitch];
      [control setTitle:@""];
      [control setAction:@selector(_checkChanged:)];
      return control;
    case PCDeploymentFieldText:
    default:
      control = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
      [(NSTextField *)control setDelegate:(id)self];
      [control setAction:@selector(_textChanged:)];
      return control;
  }
}

/* Open the application-wide catalog from the Archive Target field. */
- (NSButton *)_makeToolchainButton
{
  NSButton *button = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];

  [button setButtonType:NSButtonTypeMomentaryPushIn];
  [button setBezelStyle:NSBezelStylePush];
  [button setTitle:@"Toolchains…"];
  [button setTarget:self];
  [button setAction:@selector(makeToolchain:)];
  [button setToolTip:@"Open the shared toolchain manager."];
  return button;
}

- (void)_showSelection
{
  PCDeployment *deployment = [self _deploymentAtIndex:[self selectedIndex]];

  for (id control in [controls allValues])
  {
    if ([control isKindOfClass:[NSTextField class]]) [control setDelegate:nil];
  }
  [controls removeAllObjects];
  [formRows removeAllObjects];
  makeToolchainButton = nil;
  while ([[form subviews] count])
  {
    [[[form subviews] lastObject] removeFromSuperview];
  }
  /* A Mac target's macOS stays. */
  [removeButton setEnabled:(deployment != nil && [[deployment kind] buildsWithGNUstep])];

  if (deployment == nil)
  {
    NSString    *text = (target == nil
                         ? @"Select a target to see its deployment: macOS for a Mac target, and the Linux "
                           @"distributions an application or a GNUstep target (SDKROOT = gnustep) is "
                           @"packaged for."
                         : [self _takesDistributions]
                         ? ([deployments count] ? @"Select a distribution to see its settings."
                            : @"Add a distribution with + for each system Archive packages the application for.")
                         : @"This target is not built for macOS or Linux.");
    NSTextField *note = [self _labelWithTitle:text];

    [[note cell] setWraps:YES];
    [form addSubview:note];
    [formRows addObject:@[note]];
  }
  for (PCDeploymentSection *section in [[deployment kind] sections])
  {
    [self _addSectionTitle:[section title]];
    for (PCDeploymentField *field in [section fields])
    {
      /* Kept in the model for existing projects and Archive scripts. */
      if ([[field setting] isEqual:PCDeploymentSettingToolchain]) continue;
      id          control = [self _controlForField:field];
      NSTextField *label = [self _labelWithTitle:[field title]];
      NSString    *help = [field help];

      [control setTarget:self];
      [control setToolTip:help];
      [form addSubview:control];
      [controls setObject:control forKey:[field setting]];
      [label setToolTip:help];
      [form addSubview:label];
      if ([[field setting] isEqual:PCDeploymentSettingPackageFormat])
      {
        makeToolchainButton = [self _makeToolchainButton];
        [form addSubview:makeToolchainButton];
        [formRows addObject:@[label, control, makeToolchainButton]];
      }
      else
      {
        [formRows addObject:@[label, control]];
      }
    }
  }
  [self _updateForm];
  [self _sizeForm];
  [[formScroll contentView] scrollToPoint:NSZeroPoint];
  [formScroll reflectScrolledClipView:[formScroll contentView]];
}

static NSMenuItem *AddArchiveTarget(NSPopUpButton *popUp, NSString *title, PCPackageFormat format, NSString *folder)
{
  [popUp addItemWithTitle:title];
  NSMenuItem *item = [popUp lastItem];
  [item setRepresentedObject:@{@"Format":format, @"Toolchain":folder}];
  if ([folder length]) [item setToolTip:folder];
  return item;
}

- (void)_fillArchiveTargets:(NSPopUpButton *)popUp deployment:(PCDeployment *)deployment
{
  NSArray *toolchains = [PCToolchain installations];
  PCPackageFormat currentFormat = [deployment format];
  NSString *ownFolder = [deployment ownValueForSetting:PCDeploymentSettingToolchain];
  NSString *selectedPath = [[[ownFolder stringByExpandingTildeInPath] stringByStandardizingPath]
                             stringByResolvingSymlinksInPath];
  NSMenuItem *selected = nil;

  [popUp removeAllItems];
  for (PCPackageKind *kind in [PCPackageKind kindsForOperatingSystem:[[deployment kind] operatingSystem]])
  {
    PCPackageFormat format = [kind format];
    BOOL current = [format isEqual:currentFormat];
    if (!current && [[self _formats] containsObject:format]) continue;

    NSString *extension = [[[kind summary] componentsSeparatedByString:@" "] firstObject];
    if ([popUp numberOfItems]) [[popUp menu] addItem:[NSMenuItem separatorItem]];
    NSMenuItem *automatic = AddArchiveTarget(popUp,
      [NSString stringWithFormat:@"%@ (%@) — Automatic", [kind title], extension], format, @"");
    if (current && ![ownFolder length]) selected = automatic;

    for (NSDictionary *installation in toolchains)
    {
      if (![kind acceptsToolchainDistribution:[installation objectForKey:@"Distribution"]]) continue;
      NSString *path = [installation objectForKey:@"Path"];
      NSString *title = [NSString stringWithFormat:@"%@ (%@)", [installation objectForKey:@"Name"], extension];
      if ([popUp indexOfItemWithTitle:title] >= 0)
        title = [NSString stringWithFormat:@"%@ — %@", title, [path stringByAbbreviatingWithTildeInPath]];
      NSMenuItem *item = AddArchiveTarget(popUp, title, format, path);
      if (current && [path isEqual:selectedPath]) selected = item;
    }

    /* A manually configured path stays selected even on another machine. */
    if (current && selected == nil && [ownFolder length])
      selected = AddArchiveTarget(popUp, [NSString stringWithFormat:@"%@ (%@) — %@",
                                   [kind title], extension, [ownFolder lastPathComponent]], format, ownFolder);
  }
  [[popUp menu] addItem:[NSMenuItem separatorItem]];
  [popUp addItemWithTitle:@"Other Toolchain Folder…"];
  [[popUp lastItem] setRepresentedObject:[NSNull null]];
  if (selected) [popUp selectItem:selected];
}

/* The tag of the Theme menu's item that opens the Themes window. */
static const NSInteger InstallThemesTag = 1;

/* Application Default (empty: no theme), then the themes the deployment's
 * GNUstep has (-[PCDeployment themesForProject:]), and the selected one if
 * it isn't there. A cross toolchain also shows the themes of the Themes
 * window that it doesn't have yet, which can't be chosen, and an item that
 * opens the Themes window to install them. */
- (void)_fillThemePopUp:(NSPopUpButton *)popUp
               selected:(NSString *)theme
             deployment:(PCDeployment *)deployment
{
  NSArray   *installed = [deployment themesForProject:[project projectDict]];
  BOOL      toolchain = [[deployment buildMethodForProject:[project projectDict]] isEqual:PCBuildMethodToolchain];
  NSInteger item;

  [popUp removeAllItems];
  [popUp setAutoenablesItems:NO];
  [popUp addItemWithTitle:@"Application Default"];
  [[popUp lastItem] setRepresentedObject:@""];
  [[popUp menu] addItem:[NSMenuItem separatorItem]];
  for (NSString *themeName in installed)
  {
    [popUp addItemWithTitle:themeName];
    [[popUp lastItem] setRepresentedObject:themeName];
  }
  if ([theme length] && ![installed containsObject:theme])
  {
    /* nil: an image whose themes ProjectCenter doesn't know. */
    [popUp addItemWithTitle:(installed ? [NSString stringWithFormat:@"%@ (not installed)", theme] : theme)];
    [[popUp lastItem] setRepresentedObject:theme];
  }
  if (toolchain)
  {
    for (NSString *source in [PCDeployment themeSources])
    {
      NSString *name = [PCDeployment nameOfThemeSource:source];

      if (![name length] || [installed containsObject:name] || [name isEqual:theme]) continue;
      [popUp addItemWithTitle:[NSString stringWithFormat:@"%@ (not in toolchain)", name]];
      [[popUp lastItem] setEnabled:NO];
    }
    [[popUp menu] addItem:[NSMenuItem separatorItem]];
    [popUp addItemWithTitle:@"Install Themes in Toolchain…"];
    [[popUp lastItem] setTag:InstallThemesTag];
  }
  item = [popUp indexOfItemWithRepresentedObject:[theme length] ? theme : @""];
  [popUp selectItemAtIndex:item >= 0 ? item : 0];
}

/* The values, defaults and status of the selected deployment, in the
 * controls that are there; a field being edited keeps what is typed. */
- (void)_updateForm
{
  PCDeployment *deployment = [self _deploymentAtIndex:[self selectedIndex]];
  NSDictionary *projectDict = [project projectDict];
  NSSet        *unused = [deployment unusedSettings];
  NSArray      *problems;

  for (PCDeploymentSetting setting in controls)
  {
    id       control = [controls objectForKey:setting];
    NSString *value = [setting isEqual:PCDeploymentSettingPackageFormat] ? [deployment format]
                    : [deployment valueForSetting:setting project:projectDict];

    if ([setting isEqual:PCDeploymentSettingPackageFormat])
    {
      [self _fillArchiveTargets:control deployment:deployment];
    }
    else if ([setting isEqual:PCDeploymentSettingTheme] && [control isKindOfClass:[NSPopUpButton class]])
    {
      [self _fillThemePopUp:control selected:value deployment:deployment];
    }
    else if ([control isKindOfClass:[NSPopUpButton class]])
    {
      NSInteger item = [control indexOfItemWithRepresentedObject:value];

      [control selectItemAtIndex:item >= 0 ? item : 0];
    }
    else if ([control isKindOfClass:[NSTextField class]])
    {
      NSString *own = [deployment ownValueForSetting:setting];

      if ([control currentEditor] == nil) [control setStringValue:own ? own : @""];
      [[control cell] setPlaceholderString:[deployment defaultValueForSetting:setting project:projectDict]];
    }
    else
    {
      [control setState:[value boolValue] ? NSControlStateValueOn : NSControlStateValueOff];
    }
    [control setEnabled:![unused containsObject:setting]];
  }
  if (makeToolchainButton)
  {
    [makeToolchainButton setEnabled:deployment != nil];
  }

  if (deployment == nil)
  {
    [statusField setStringValue:@""];
    [statusField setToolTip:nil];
    return;
  }
  problems = [deployment problemsForProject:projectDict];
  if ([problems count] == 0)
  {
    [statusField setStringValue:[NSString stringWithFormat:@"Ready: Archive makes %@.",
                                 [deployment fileNameForProject:projectDict]]];
    [statusField setTextColor:[NSColor disabledControlTextColor]];
    [statusField setToolTip:[statusField stringValue]];
  }
  else
  {
    [statusField setStringValue:[problems objectAtIndex:0]];
    [statusField setTextColor:[NSColor redColor]];
    [statusField setToolTip:[problems componentsJoinedByString:@"\n"]];
  }
}

/* Gives a view of the form its frame and autoresizing mask. A view that
 * already has its frame is left alone: while the form keeps its layout, its
 * own resizing has moved and sized its views by their masks already. */
static void PCPlaceFormView(NSView *view, NSRect frame, NSUInteger mask)
{
  NSRect current = [view frame];

  if ([view autoresizingMask] != mask) [view setAutoresizingMask:mask];
  if (fabs(NSMinX(current) - NSMinX(frame)) > 0.25 || fabs(NSMinY(current) - NSMinY(frame)) > 0.25
      || fabs(NSWidth(current) - NSWidth(frame)) > 0.25 || fabs(NSHeight(current) - NSHeight(frame)) > 0.25)
  {
    [view setFrame:frame];
  }
}

/* Lays out the form for the width of the scroll view. Fields get wider with
 * the form and an inline button moves with its right edge, by their
 * autoresizing masks, so resizing the form moves them; frames are set here
 * only where the layout changes, when labels move above their fields, a
 * button below its field or a note wraps differently. */
- (void)_sizeForm
{
  NSSize  viewport = [formScroll contentSize];
  CGFloat width = MAX(0, viewport.width - 2 * FormMargin);
  CGFloat labelWidth = 0;
  CGFloat preferredFieldWidth = 155;
  CGFloat y = FormMargin;

  for (NSArray *row in formRows)
  {
    if ([row count] < 2) continue;
    NSTextField *label = [row objectAtIndex:0];
    NSView *part = [row objectAtIndex:1];

    if ([part isKindOfClass:[NSControl class]])
      labelWidth = MAX(labelWidth, ceil([[label cell] cellSize].width));
    if ([part isKindOfClass:[NSPopUpButton class]])
      preferredFieldWidth = MAX(preferredFieldWidth, MIN(250, ceil([[(NSPopUpButton *)part cell] cellSize].width)));
  }
  BOOL stacked = width - labelWidth - FieldSpacing < preferredFieldWidth;

  [form setFrameSize:NSMakeSize(viewport.width, NSHeight([form frame]))];
  for (NSArray *row in formRows)
  {
    NSTextField *label = [row objectAtIndex:0];
    CGFloat labelHeight = MAX(17, ceil([[label cell] cellSize].height));

    if ([row count] == 1)
    {
      NSRect text = [[label attributedStringValue] boundingRectWithSize:NSMakeSize(MAX(1, width - 4), CGFLOAT_MAX)
                                                               options:NSStringDrawingUsesLineFragmentOrigin];
      labelHeight = MAX(labelHeight, ceil(NSHeight(text)) + 4);
      PCPlaceFormView(label, NSMakeRect(FormMargin, y, width, labelHeight), NSViewWidthSizable);
      y += labelHeight;
      continue;
    }

    NSView *part = [row objectAtIndex:1];
    if ([part isKindOfClass:[NSBox class]])
    {
      if (y > FormMargin) y += FieldSpacing;
      PCPlaceFormView(label, NSMakeRect(FormMargin, y, width, labelHeight), NSViewWidthSizable);
      PCPlaceFormView(part, NSMakeRect(FormMargin, y + labelHeight + 3, width, 1), NSViewWidthSizable);
      y += labelHeight + 12;
      continue;
    }

    NSControl *control = (NSControl *)part;
    CGFloat fieldX = stacked ? FormMargin : FormMargin + labelWidth + FieldSpacing;
    CGFloat fieldWidth = stacked ? width : width - labelWidth - FieldSpacing;
    CGFloat fieldHeight = MAX(22, ceil([[control cell] cellSize].height));
    NSButton *button = [row count] == 3 ? [row objectAtIndex:2] : nil;
    NSSize buttonSize = button ? [[button cell] cellSize] : NSZeroSize;
    CGFloat buttonWidth = MIN(fieldWidth, MAX(140, ceil(buttonSize.width)));
    BOOL inlineButton = button && fieldWidth >= buttonWidth + FieldSpacing + 128;
    CGFloat buttonHeight = MAX(28, ceil(buttonSize.height));
    CGFloat rowHeight = inlineButton ? MAX(fieldHeight, buttonHeight) : fieldHeight;

    if (!stacked) rowHeight = MAX(rowHeight, labelHeight);
    if ([label alignment] != (stacked ? NSTextAlignmentLeft : NSTextAlignmentRight))
    {
      [label setAlignment:stacked ? NSTextAlignmentLeft : NSTextAlignmentRight];
    }
    PCPlaceFormView(label,
                    NSMakeRect(FormMargin, stacked ? y : y + floor((rowHeight - labelHeight) / 2),
                               stacked ? width : labelWidth, labelHeight),
                    stacked ? NSViewWidthSizable : NSViewNotSizable);
    if (stacked) y += labelHeight + 2;
    PCPlaceFormView(control,
                    NSMakeRect(fieldX, y + floor((rowHeight - fieldHeight) / 2),
                               inlineButton ? fieldWidth - buttonWidth - FieldSpacing : fieldWidth, fieldHeight),
                    NSViewWidthSizable);
    if (button)
    {
      PCPlaceFormView(button,
                      NSMakeRect(inlineButton ? fieldX + fieldWidth - buttonWidth : fieldX,
                                 inlineButton ? y + floor((rowHeight - buttonHeight) / 2) : y + rowHeight + FieldSpacing,
                                 buttonWidth, buttonHeight),
                      inlineButton ? NSViewMinXMargin : NSViewNotSizable);
      if (!inlineButton) rowHeight += FieldSpacing + buttonHeight;
    }
    y += rowHeight + FieldSpacing;
  }
  [form setFrameSize:NSMakeSize(viewport.width, MAX(y + FormMargin, viewport.height))];
}

- (PCDeploymentSetting)_settingOfControl:(id)control
{
  for (PCDeploymentSetting setting in controls)
  {
    if ([controls objectForKey:setting] == control) return setting;
  }
  return nil;
}

- (void)_textChanged:(id)sender
{
  PCDeploymentSetting setting = [self _settingOfControl:sender];

  if (setting && [self selectedIndex] >= 0)
  {
    [self setValue:[sender stringValue] forSetting:setting ofDeploymentAtIndex:[self selectedIndex]];
  }
}

- (void)controlTextDidEndEditing:(NSNotification *)notification
{
  [self _textChanged:[notification object]];
}

- (void)_selectArchiveTarget:(id)choice
{
  PCDeployment *deployment = [self _deploymentAtIndex:[self selectedIndex]];
  PCPackageFormat format;
  NSString *folder;
  NSString *error = nil;

  if (choice == nil || deployment == nil) return;
  if (choice == [NSNull null])
  {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setCanChooseFiles:NO];
    [panel setCanChooseDirectories:YES];
    [panel setMessage:@"Choose the folder containing the toolchain's GNUstep.sh."];
    if ([panel runModal] != NSModalResponseOK)
    {
      [self _updateForm];
      return;
    }
    format = [deployment format];
    folder = [[[panel URLs] firstObject] path];
  }
  else
  {
    format = [choice objectForKey:@"Format"];
    folder = [choice objectForKey:@"Toolchain"];
  }
  BOOL saved = [PCDeployment selectArchiveTargetForDeployment:deployment format:format toolchain:folder
                                  target:target projectAtPath:[self _projectPath] error:&error];
  if (saved)
  {
    ASSIGN(target, [target reloadedFromProjectAtPath:[self _projectPath]]);
    [self reload];
  }
  else
  {
    [self _updateForm];
  }
  [self _succeeded:saved error:error];
}

- (void)_choiceChanged:(id)sender
{
  PCDeploymentSetting setting = [self _settingOfControl:sender];

  if (setting && [self selectedIndex] >= 0)
  {
    id choice = [[sender selectedItem] representedObject];
    if ([setting isEqual:PCDeploymentSettingTheme] && [[sender selectedItem] tag] == InstallThemesTag)
    {
      PCDeployment *deployment = [self _deploymentAtIndex:[self selectedIndex]];

      /* The theme stays; the menu shows it again. */
      [self _updateForm];
      [[PCThemesWindowController sharedController] showThemesForToolchainAtPath:
        [deployment valueForSetting:PCDeploymentSettingToolchain project:[project projectDict]]];
      return;
    }
    if ([setting isEqual:PCDeploymentSettingPackageFormat])
      [self _selectArchiveTarget:choice];
    else [self setValue:choice forSetting:setting
ofDeploymentAtIndex:[self selectedIndex]];
  }
}

- (void)_checkChanged:(id)sender
{
  PCDeploymentSetting setting = [self _settingOfControl:sender];

  if (setting && [self selectedIndex] >= 0)
  {
    [self setValue:[sender state] == NSControlStateValueOn ? @"YES" : @"NO" forSetting:setting
ofDeploymentAtIndex:[self selectedIndex]];
  }
}

@end
