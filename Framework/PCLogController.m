/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2001 Free Software Foundation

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

#import <ProjectCenter/PCCompat.h>

#import <ProjectCenter/PCLogController.h>

/* A message color: the one given in a light appearance, the lighter one in
 * a dark one (macOS's dark mode). GNUstep themes have no dark appearance. */
static NSColor *PCLogColor(CGFloat r, CGFloat g, CGFloat b,
                           CGFloat darkR, CGFloat darkG, CGFloat darkB)
{
  NSColor *light = [NSColor colorWithCalibratedRed:r green:g blue:b alpha:1.0];
#ifndef GNUSTEP
  NSColor *dark = [NSColor colorWithCalibratedRed:darkR green:darkG blue:darkB alpha:1.0];

  return [NSColor colorWithName:nil
                dynamicProvider:^NSColor *(NSAppearance *appearance) {
    NSAppearanceName name = [appearance bestMatchFromAppearancesWithNames:
                             [NSArray arrayWithObjects:NSAppearanceNameAqua,
                              NSAppearanceNameDarkAqua, nil]];

    return [name isEqualToString:NSAppearanceNameDarkAqua] ? dark : light;
  }];
#else
  return light;
#endif
}

void
PCLog(id sender, int tag, NSString* format, va_list args)
{
  NSString *message;

  // +stringWithFormat:arguments: is GNUstep only.
  message = [[NSString alloc] initWithFormat:format arguments:args];
  [[PCLogController sharedLogController] logMessage:message
                                            withTag:tag
                                             sender:sender];
  RELEASE(message);
}

void
PCLogInfo(id sender, NSString* format, ...)
{
  va_list ap;

  va_start(ap, format);
  PCLog(sender, INFO, format, ap);
  va_end(ap);
}

void
PCLogStatus(id sender, NSString* format, ...)
{
  va_list ap;

  va_start(ap, format);
  PCLog(sender, STATUS, format, ap);
  va_end(ap);
}

void
PCLogWarning(id sender, NSString* format, ...)
{
  va_list ap;

  va_start(ap, format);
  PCLog(sender, WARNING, format, ap);
  va_end(ap);
}

void
PCLogError(id sender, NSString* format, ...)
{
  va_list ap;

  va_start(ap, format);
  PCLog(sender, ERROR, format, ap);
  va_end(ap);
}

@implementation PCLogController

// ===========================================================================
// ==== Class methods
// ===========================================================================

static PCLogController *_logCtrllr = nil;

+ (PCLogController *)sharedLogController
{
  if (!_logCtrllr)
  {
    _logCtrllr = [[PCLogController alloc] init];
  }

  return _logCtrllr;
}

// ===========================================================================
// ==== Init and free
// ===========================================================================

- (id)init
{
  NSFont *font = nil;

  if (!(self = [super init]))
  {
    return nil;
  }

  if (PCLoadNib(@"LogPanel", self) == NO)
  {
    NSLog(@"PCLogController[init]: error loading NIB file!");
    return nil;
  }

  [panel setFrameAutosaveName:@"LogPanel"];
  if (![panel setFrameUsingName: @"LogPanel"])
  {
    [panel center];
  }

  font = [NSFont userFixedPitchFontOfSize:[NSFont systemFontSize]];
  textAttributes =
  [NSMutableDictionary dictionaryWithObject:font forKey:NSFontAttributeName];
  [textAttributes retain];

  return self;
}

- (void)dealloc
{
#ifdef DEVELOPMENT
  NSLog(@"PCLogController: dealloc");
#endif
  RELEASE(textAttributes);

  [super dealloc];
}

- (void)showPanel
{
  [panel makeKeyAndOrderFront:self];
}

- (void)logMessage:(NSString *)text withTag:(int)tag sender:(id)sender;
{
  NSString           *messageText = nil;
  NSAttributedString *message = nil;

  messageText =
  [NSString stringWithFormat:@" %@: %@\n",[sender className],text];

  switch (tag)
  {
    case INFO:
      [textAttributes setObject:[NSColor textColor]
                         forKey:NSForegroundColorAttributeName];
      break;
    case STATUS:
      [textAttributes setObject:PCLogColor(.0, .35, .0, .40, .80, .45)
                         forKey:NSForegroundColorAttributeName];
      break;

    case WARNING:
      [textAttributes setObject:PCLogColor(.56, .45, .0, .95, .80, .30)
                         forKey:NSForegroundColorAttributeName];
      break;

    case ERROR:
      [textAttributes setObject:PCLogColor(.63, .0, .0, 1.0, .45, .42)
                         forKey:NSForegroundColorAttributeName];
      break;

    default:
      break;
  }

  message = [[NSAttributedString alloc] initWithString:messageText
                                            attributes:textAttributes];
  [self putMessageOnScreen:message];
}

- (void)putMessageOnScreen:(NSAttributedString *)message
{
  [[textView textStorage] appendAttributedString:message];
  [textView scrollRangeToVisible:NSMakeRange([[textView string] length], 0)];
}

@end
