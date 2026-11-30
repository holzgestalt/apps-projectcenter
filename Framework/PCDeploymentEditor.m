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
#import "PCDeployment.h"
#import "PCXcodeProject.h"

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectBuilder.h>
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
  /* Make Toolchain... is enabled while the builder is free. */
  [[NSNotificationCenter defaultCenter] addObserver:self
                                           selector:@selector(_builderChanged:)
                                               name:PCProjectBuilderDidChangeNotification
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

- (NSString *)_projectPath
{
  return [[project projectDict] objectForKey:@"XCODE_PROJECT_PATH"];
}

- (NSDictionary *)target { return target; }
- (NSArray *)deployments { return deployments; }
- (NSDictionary *)controls { return controls; }
- (NSButton *)makeToolchainButton { return makeToolchainButton; }

- (void)_builderChanged:(NSNotification *)notification
{
  if ([[notification object] respondsToSelector:@selector(project)] && [[notification object] project] == project)
  {
    /* A toolchain just made becomes the default. */
    [self _updateForm];
  }
}

- (void)makeToolchain:(id)sender
{
  NSInteger index = [self selectedIndex];

  if (index < 0 || index >= (NSInteger)[deployments count]) return;
  [[project projectBuilder] performMakeToolchainForDeployment:[deployments objectAtIndex:index]];
  if ([[project projectBuilder] isMakingToolchain])
  {
    [[project projectWindow] showProjectBuild:self];
  }
}

- (BOOL)_isLinuxTarget
{
  return target && [[PCXcodeProject platformOfTarget:target] isEqual:@"gnustep"];
}

- (void)setTarget:(NSDictionary *)aTarget
{
  BOOL same = [[aTarget objectForKey:@"Identifier"] isEqual:[target objectForKey:@"Identifier"]];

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

/* The add menu: the distributions a Linux target doesn't have yet. */
- (void)_fillAddButton
{
  NSArray *present = [deployments valueForKey:@"Kind"];

  [addButton removeAllItems];
  [addButton addItemWithTitle:@"+"];
  for (NSString *kind in [PCDeployment kindsForPlatform:@"Linux"])
  {
    NSDictionary *entry = [PCDeployment kindNamed:kind];

    if ([present containsObject:kind]) continue;
    [addButton addItemWithTitle:[NSString stringWithFormat:@"%@ (%@)", [entry objectForKey:@"Title"],
                                 [entry objectForKey:@"Summary"]]];
    [[addButton lastItem] setRepresentedObject:kind];
  }
  [addButton setHidden:![self _isLinuxTarget]];
  [removeButton setHidden:![self _isLinuxTarget]];
  [addButton setEnabled:([addButton numberOfItems] > 1)];
}

- (void)reload
{
  NSInteger selected = [self selectedIndex];
  NSString  *selectedKind = selected >= 0 && selected < (NSInteger)[deployments count]
    ? [[deployments objectAtIndex:selected] objectForKey:@"Kind"] : nil;
  NSInteger index;

  [deployments removeAllObjects];
  for (NSDictionary *deployment in [PCDeployment deploymentsOfTarget:target])
  {
    [deployments addObject:[NSMutableDictionary dictionaryWithDictionary:deployment]];
  }
  [platformsTable reloadData];
  [self _fillAddButton];
  /* The same distribution stays selected; its form only takes the new
   * values, so a field being edited keeps its place. */
  index = selectedKind ? (NSInteger)[[deployments valueForKey:@"Kind"] indexOfObject:selectedKind] : NSNotFound;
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
    NSRunAlertPanel(@"Deployment", @"%@", @"OK", nil, nil, error ? error : @"The project could not be changed.");
  }
  [self _projectChanged];
  return done;
}

// --- Distributions

- (void)addPlatformOfKind:(NSString *)kind
{
  NSString *error = nil;
  BOOL     done = [PCDeployment addDistribution:kind toTarget:target projectAtPath:[self _projectPath] error:&error];

  if (done)
  {
    /* Shown at once; the project editor's reload confirms it. */
    [deployments addObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:kind, @"Kind", @"YES", @"Enabled", nil]];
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
  done = [PCDeployment removeDistribution:[[deployments objectAtIndex:index] objectForKey:@"Kind"]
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
  NSString *kind = [[sender selectedItem] representedObject];

  if (kind) [self addPlatformOfKind:kind];
}

- (void)removePlatform:(id)sender
{
  if ([self selectedIndex] >= 0) [self removePlatformAtIndex:[self selectedIndex]];
}

- (BOOL)setValue:(NSString *)value forSetting:(NSString *)key ofDeploymentAtIndex:(NSUInteger)index
{
  NSMutableDictionary *deployment = index < [deployments count] ? [deployments objectAtIndex:index] : nil;
  NSString            *old;
  NSString            *error = nil;
  BOOL                done;

  if (deployment == nil || target == nil) return NO;
  if ([key isEqual:@"Kind"])
  {
    if ([value isEqual:[deployment objectForKey:@"Kind"]]) return YES;
    done = [PCDeployment changeDistribution:deployment toKind:value ofTarget:target
                              projectAtPath:[self _projectPath] error:&error];
    /* The reload finds another distribution in its place, and makes the
     * form again for its fields. */
    return [self _succeeded:done error:error];
  }
  value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  old = [deployment objectForKey:key];
  if ([(old ? old : @"") isEqual:(value ? value : @"")]) return YES;
  /* A value that is the default is left out, so it follows the project. */
  if ([value length] && [value isEqual:[PCDeployment defaultValueForKey:key ofDeployment:deployment
                                                                project:[project projectDict]]])
  {
    value = nil;
  }
  done = [PCDeployment setValue:value forKey:key ofDeployment:deployment target:target
                  projectAtPath:[self _projectPath] error:&error];
  if (done)
  {
    if ([value length]) [deployment setObject:value forKey:key];
    else [deployment removeObjectForKey:key];
    /* Architectures belong to the target: every distribution has them. */
    if ([key isEqual:@"Architectures"])
    {
      for (NSMutableDictionary *other in deployments)
      {
        [other setObject:(value ? value : @"") forKey:key];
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
  return [PCDeployment valueForKey:@"Name" ofDeployment:[deployments objectAtIndex:row]
                           project:[project projectDict]];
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

- (void)_showSelection
{
  NSInteger    index = [self selectedIndex];
  NSDictionary *deployment = index >= 0 && index < (NSInteger)[deployments count]
  ? [deployments objectAtIndex:index] : nil;
  NSArray      *fields = deployment ? [PCDeployment fieldsForKind:[deployment objectForKey:@"Kind"]] : nil;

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
  [removeButton setEnabled:(deployment != nil)];

  if (deployment == nil)
  {
    NSString    *text = (target == nil
                         ? @"Select a target to see its deployment. A Mac target has the architectures "
                           @"it is built for; a GNUstep target (SDKROOT = gnustep) the distributions it is "
                           @"packaged for."
                         : [self _isLinuxTarget]
                         ? ([deployments count] ? @"Select a distribution to see its settings."
                            : @"Add a distribution with + for each system Archive packages the application for.")
                         : @"This target is not built for macOS or Linux.");
    NSTextField *note = [self _labelWithTitle:text];
    [[note cell] setWraps:YES];
    [form addSubview:note];
    [formRows addObject:@[note]];
  }
  for (NSDictionary *field in fields)
  {
    NSString *section = [field objectForKey:@"Section"];
    NSString *type = [field objectForKey:@"Type"];
    NSString *key = [field objectForKey:@"Key"];
    id       control;

    if (section)
    {
      NSTextField *title;
      NSBox       *separator;

      title = [self _labelWithTitle:section];
      [title setFont:[NSFont boldSystemFontOfSize:[NSFont systemFontSize]]];
      [form addSubview:title];
      separator = [[[NSBox alloc] initWithFrame:NSZeroRect] autorelease];
      [separator setBoxType:NSBoxSeparator];
      [form addSubview:separator];
      [formRows addObject:@[title, separator]];
      continue;
    }
    if ([type isEqual:@"Choice"] || [type isEqual:@"Theme"])
    {
      control = [[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] autorelease];
      /* The Theme menu is filled with the installed themes by -_updateForm. */
      for (NSArray *choice in [field objectForKey:@"Choices"])
      {
        [control addItemWithTitle:[choice objectAtIndex:0]];
        [[control lastItem] setRepresentedObject:[choice objectAtIndex:1]];
      }
      [control setAction:@selector(_choiceChanged:)];
    }
    else if ([type isEqual:@"Check"])
    {
      control = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
      [control setButtonType:NSSwitchButton];
      [control setTitle:@""];
      [control setAction:@selector(_checkChanged:)];
    }
    else
    {
      control = [[[NSTextField alloc] initWithFrame:NSZeroRect] autorelease];
      [(NSTextField *)control setDelegate:(id)self];
      [control setAction:@selector(_textChanged:)];
    }
    [control setTarget:self];
    [control setToolTip:[field objectForKey:@"Help"]];
    [form addSubview:control];
    [controls setObject:control forKey:key];

    NSTextField *label = [self _labelWithTitle:[field objectForKey:@"Title"]];
    [label setToolTip:[field objectForKey:@"Help"]];
    [form addSubview:label];
    if ([key isEqual:@"Toolchain"])
    {
      makeToolchainButton = [[[NSButton alloc] initWithFrame:NSZeroRect] autorelease];
      [makeToolchainButton setButtonType:NSMomentaryPushInButton];
      [makeToolchainButton setBezelStyle:NSRoundedBezelStyle];
      [makeToolchainButton setTitle:@"Make Toolchain…"];
      [makeToolchainButton setTarget:self];
      [makeToolchainButton setAction:@selector(makeToolchain:)];
      [makeToolchainButton setToolTip:@"Makes a GNUstep cross toolchain for this platform in "
                           @"~/gnustep-toolchains (make-toolchain.sh): Debian's or Fedora's packages and "
                           @"GNUstep built for them, without Docker."];
      [form addSubview:makeToolchainButton];
      [formRows addObject:@[label, control, makeToolchainButton]];
    }
    else
    {
      [formRows addObject:@[label, control]];
    }
  }
  [self _updateForm];
  [self _sizeForm];
  [[formScroll contentView] scrollToPoint:NSZeroPoint];
  [formScroll reflectScrolledClipView:[formScroll contentView]];
}

/* Application Default (empty: no theme), then the themes the platform's
 * GNUstep has (+[PCDeployment themesForDeployment:project:]), and the
 * selected one if it isn't there. */
- (void)_fillThemePopUp:(NSPopUpButton *)popUp
               selected:(NSString *)theme
             deployment:(NSDictionary *)deployment
{
  NSArray   *installed = [PCDeployment themesForDeployment:deployment project:[project projectDict]];
  NSInteger item;

  [popUp removeAllItems];
  [popUp addItemWithTitle:@"Application Default"];
  [[popUp lastItem] setRepresentedObject:@""];
  [[popUp menu] addItem:[NSMenuItem separatorItem]];
  for (NSString *name in installed)
  {
    [popUp addItemWithTitle:name];
    [[popUp lastItem] setRepresentedObject:name];
  }
  if ([theme length] && ![installed containsObject:theme])
  {
    /* nil: an image whose themes ProjectCenter doesn't know. */
    [popUp addItemWithTitle:(installed ? [NSString stringWithFormat:@"%@ (not installed)", theme] : theme)];
    [[popUp lastItem] setRepresentedObject:theme];
  }
  item = [popUp indexOfItemWithRepresentedObject:[theme length] ? theme : @""];
  [popUp selectItemAtIndex:item >= 0 ? item : 0];
}

/* The values, defaults and status of the selected platform, in the controls
 * that are there; a field being edited keeps what is typed. */
- (void)_updateForm
{
  NSInteger    index = [self selectedIndex];
  NSDictionary *deployment = index >= 0 && index < (NSInteger)[deployments count]
  ? [deployments objectAtIndex:index] : nil;
  NSDictionary *projectDict = [project projectDict];
  NSSet        *unused = [PCDeployment unusedKeysOfDeployment:deployment];
  NSArray      *problems;

  for (NSString *key in controls)
  {
    id       control = [controls objectForKey:key];
    NSString *value = [PCDeployment valueForKey:key ofDeployment:deployment project:projectDict];

    if ([key isEqual:@"Theme"] && [control isKindOfClass:[NSPopUpButton class]])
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
      if ([control currentEditor] == nil)
      {
        [control setStringValue:[[deployment objectForKey:key] isKindOfClass:[NSString class]]
         ? [deployment objectForKey:key] : @""];
      }
      [[control cell] setPlaceholderString:[PCDeployment defaultValueForKey:key ofDeployment:deployment
                                                                   project:projectDict]];
    }
    else
    {
      [control setState:[value boolValue] ? NSOnState : NSOffState];
    }
    [control setEnabled:![unused containsObject:key]];
  }
  if (makeToolchainButton)
  {
    PCProjectBuilder *builder = [project projectBuilder];

    /* Also while Build is Container: a platform whose Build is the default
     * builds with the toolchain once it is made. */
    [makeToolchainButton setEnabled:deployment != nil
     && [PCDeployment makeToolchainArgumentsForDeployment:deployment project:projectDict] != nil
     && ![builder isBuilding] && ![builder isCleaning]];
  }

  if (deployment == nil)
  {
    [statusField setStringValue:@""];
    [statusField setToolTip:nil];
    return;
  }
  problems = [PCDeployment problemsWithDeployment:deployment project:projectDict];
  if ([problems count] == 0)
  {
    [statusField setStringValue:[NSString stringWithFormat:@"Ready: Archive makes %@.",
                                 [PCDeployment fileNameOfDeployment:deployment project:projectDict]]];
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
  for (NSArray *row in formRows)
  {
    NSTextField *label = [row objectAtIndex:0];
    CGFloat labelHeight = MAX(17, ceil([[label cell] cellSize].height));

    if ([row count] == 1)
    {
      NSRect text = [[label attributedStringValue] boundingRectWithSize:NSMakeSize(MAX(1, width - 4), CGFLOAT_MAX)
                                                               options:NSStringDrawingUsesLineFragmentOrigin];
      labelHeight = MAX(labelHeight, ceil(NSHeight(text)) + 4);
      [label setFrame:NSMakeRect(FormMargin, y, width, labelHeight)];
      y += labelHeight;
      continue;
    }

    NSView *part = [row objectAtIndex:1];
    if ([part isKindOfClass:[NSBox class]])
    {
      if (y > FormMargin) y += FieldSpacing;
      [label setFrame:NSMakeRect(FormMargin, y, width, labelHeight)];
      [part setFrame:NSMakeRect(FormMargin, y + labelHeight + 3, width, 1)];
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
    [label setAlignment:stacked ? NSLeftTextAlignment : NSRightTextAlignment];
    [label setFrame:NSMakeRect(FormMargin, stacked ? y : y + floor((rowHeight - labelHeight) / 2),
                               stacked ? width : labelWidth, labelHeight)];
    if (stacked) y += labelHeight + 2;
    [control setFrame:NSMakeRect(fieldX, y + floor((rowHeight - fieldHeight) / 2),
                                 inlineButton ? fieldWidth - buttonWidth - FieldSpacing : fieldWidth, fieldHeight)];
    if (button)
    {
      [button setFrame:NSMakeRect(inlineButton ? fieldX + fieldWidth - buttonWidth : fieldX,
                                  inlineButton ? y + floor((rowHeight - buttonHeight) / 2) : y + rowHeight + FieldSpacing,
                                  buttonWidth, buttonHeight)];
      if (!inlineButton) rowHeight += FieldSpacing + buttonHeight;
    }
    y += rowHeight + FieldSpacing;
  }
  [form setFrameSize:NSMakeSize(viewport.width, MAX(y + FormMargin, viewport.height))];
}

- (NSString *)_keyOfControl:(id)control
{
  for (NSString *key in controls)
  {
    if ([controls objectForKey:key] == control) return key;
  }
  return nil;
}

- (void)_textChanged:(id)sender
{
  NSString *key = [self _keyOfControl:sender];

  if (key && [self selectedIndex] >= 0)
  {
    [self setValue:[sender stringValue] forSetting:key ofDeploymentAtIndex:[self selectedIndex]];
  }
}

- (void)controlTextDidEndEditing:(NSNotification *)notification
{
  [self _textChanged:[notification object]];
}

- (void)_choiceChanged:(id)sender
{
  NSString *key = [self _keyOfControl:sender];

  if (key && [self selectedIndex] >= 0)
  {
    [self setValue:[[sender selectedItem] representedObject] forSetting:key
ofDeploymentAtIndex:[self selectedIndex]];
  }
}

- (void)_checkChanged:(id)sender
{
  NSString *key = [self _keyOfControl:sender];

  if (key && [self selectedIndex] >= 0)
  {
    [self setValue:[sender state] == NSOnState ? @"YES" : @"NO" forSetting:key
ofDeploymentAtIndex:[self selectedIndex]];
  }
}

@end
