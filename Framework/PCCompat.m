/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2026 Free Software Foundation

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

#import <AppKit/AppKit.h>
#import <ProjectCenter/PCCompat.h>
#include <stdarg.h>

NSImage *PCSymbolImage(NSString *symbol, NSString *label, NSString *fallback)
{
  SEL selector = @selector(imageWithSystemSymbolName:accessibilityDescription:);
  NSImage *image = nil;
  if (symbol && [NSImage respondsToSelector:selector])
    image = [NSImage performSelector:selector withObject:symbol withObject:label];
  return image ?: [NSImage imageNamed:fallback];
}

#ifndef GNUSTEP
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@implementation NSFont (PCCompat)

- (CGFloat)widthOfString:(NSString *)string
{
  NSDictionary *attributes = [NSDictionary dictionaryWithObject:self forKey:NSFontAttributeName];

  return [string sizeWithAttributes:attributes].width;
}

@end

/* Name Cocoa images after the GNUstep theme images that ProjectCenter asks
 * for, so +[NSImage imageNamed:] finds them on both platforms. */
__attribute__((constructor))
static void PCRegisterGNUstepImageNames(void)
{
  @autoreleasepool
  {
    NSDictionary *names = @{
      @"common_Folder": [NSImage imageNamed:NSImageNameFolder],
      @"common_Unknown": [[NSWorkspace sharedWorkspace]
                          iconForContentType:UTTypeData],
      @"common_ArrowUp": [NSImage imageWithSystemSymbolName:@"chevron.up"
                                   accessibilityDescription:@"Up"],
      @"common_ArrowDown": [NSImage imageWithSystemSymbolName:@"chevron.down"
                                     accessibilityDescription:@"Down"],
    };

    for (NSString *name in names)
    {
      NSImage *image = [[names objectForKey:name] copy];

      if ([NSImage imageNamed:name] == nil && [image setName:name] == NO)
      {
        NSLog(@"PCCompat: could not register image %@", name);
      }
      /* A named image stays registered; the name table keeps it. */
    }
  }
}

@implementation NSString (PCCompat)

- (NSString *)stringByTrimmingSpaces
{
  return [self stringByTrimmingCharactersInSet:
          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@end

@implementation NSUserDefaults (PCCompat)

+ (NSArray *)userLanguages
{
  NSLocale       *english = [NSLocale localeWithLocaleIdentifier:@"en"];
  NSMutableArray *languages = [NSMutableArray array];

  for (NSString *identifier in [NSLocale preferredLanguages])
  {
    NSString *code = [[NSLocale componentsFromLocaleIdentifier:identifier]
                      objectForKey:NSLocaleLanguageCode];
    NSString *name = [english displayNameForKey:NSLocaleLanguageCode
                                          value:code];

    if (name != nil && [languages containsObject:name] == NO)
    {
      [languages addObject:name];
    }
  }
  if ([languages containsObject:@"English"] == NO)
  {
    [languages addObject:@"English"];
  }
  return languages;
}

@end

@implementation NSWorkspace (PCCompat)

- (NSString *)getBestAppInRole:(NSString *)role
                  forExtension:(NSString *)extension
{
  UTType *type;
  NSURL  *app;

  if ([extension length] == 0)
  {
    return nil;
  }
  type = [UTType typeWithFilenameExtension:extension];
  app = type ? [self URLForApplicationToOpenContentType:type] : nil;
  return [app path];
}

@end

@implementation NSText (PCCompat)

- (void)setText:(NSString *)string
{
  [self setString:string];
}

@end

@implementation NSTextField (PCCompat)

- (void)setNextText:(id)anObject
{
  [self setNextKeyView:anObject];
}

@end

#endif // GNUSTEP

NSInteger PCRunAlert(NSString *title, NSString *format,
                     NSString *firstButton, NSString *secondButton,
                     NSString *thirdButton, ...)
{
  va_list arguments;
  va_start(arguments, thirdButton);
  NSString *message = format ? [[[NSString alloc] initWithFormat:format
                                                       arguments:arguments] autorelease] : @"";
  va_end(arguments);

  NSAlert *alert = [[NSAlert alloc] init];
  [alert setMessageText:title ?: @""];
  [alert setInformativeText:message];
  [alert addButtonWithTitle:firstButton ?: NSLocalizedString(@"OK", nil)];
  if (secondButton != nil)
  {
    [alert addButtonWithTitle:secondButton];
  }
  if (thirdButton != nil)
  {
    [alert addButtonWithTitle:thirdButton];
  }
  NSInteger result = [alert runModal];
  [alert release];
  return result;
}

BOOL PCRunFormPanel(NSString *title, NSString *message, NSView *form, NSString *confirmTitle)
{
  NSSize size = [form frame].size;
  CGFloat width = MAX(290, size.width);
  CGFloat height = 68 + size.height + (message.length ? 44 : 0);
  NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, width + 32, height)
      styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  [panel setTitle:title];
  [panel setReleasedWhenClosed:NO];
  NSView *content = [panel contentView];

  if ([message length])
  {
    NSTextField *label = [NSTextField labelWithString:message];
    [label setFrame:NSMakeRect(16, 51 + size.height, width, 42)];
    [[label cell] setWraps:YES];
    [content addSubview:label];
  }
  [form setFrameOrigin:NSMakePoint(16, 51)];
  [content addSubview:form];
  if ([form acceptsFirstResponder]) [panel setInitialFirstResponder:form];

  NSButton *accept = [[[NSButton alloc] initWithFrame:NSMakeRect(width - 124, 12, 140, 27)] autorelease];
  [accept setTitle:confirmTitle];
  [accept setBezelStyle:NSBezelStyleRounded];
  [accept setKeyEquivalent:@"\r"];
  [accept setTarget:NSApp];
  [accept setAction:@selector(stopModal)];
  [content addSubview:accept];
  NSButton *cancel = [[[NSButton alloc] initWithFrame:NSMakeRect(width - 211, 12, 82, 27)] autorelease];
  [cancel setTitle:@"Cancel"];
  [cancel setBezelStyle:NSBezelStyleRounded];
  [cancel setKeyEquivalent:@"\e"];
  [cancel setTarget:NSApp];
  [cancel setAction:@selector(abortModal)];
  [content addSubview:cancel];
  [panel center];
  BOOL accepted = [NSApp runModalForWindow:panel] == NSModalResponseStop;
  [panel orderOut:nil];
  [form removeFromSuperview];
  [panel release];
  return accepted;
}

BOOL PCLoadNib(NSString *name, id owner)
{
  NSBundle *bundle = [NSBundle bundleForClass:[owner class]];
  NSArray *objects = nil;
  BOOL loaded = [bundle loadNibNamed:name owner:owner topLevelObjects:&objects];
  if (!loaded && bundle != [NSBundle mainBundle])
  {
    loaded = [[NSBundle mainBundle] loadNibNamed:name owner:owner topLevelObjects:&objects];
  }
  if (loaded)
  {
    // Match the ownership of the former class method for callers' outlets.
    for (id object in objects)
    {
      [object retain];
    }
  }
  return loaded;
}
