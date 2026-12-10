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

#import <AppKit/AppKit.h>

#ifndef GNUSTEP
extern void PCInstallDocumentController(void);
#elif defined(__linux__)
extern Class GSThemeProvider_GTK4Adwaita(void) __attribute__((weak));
extern Class GSThemeProvider_GTK4Wayland(void) __attribute__((weak));
#endif

int
main(int argc, const char **argv)
{
#ifndef GNUSTEP
  @autoreleasepool
  {
    PCInstallDocumentController();
  }
#elif defined(__linux__)
  @autoreleasepool
  {
    NSDictionary *environment = [[NSProcessInfo processInfo] environment];
    if ((GSThemeProvider_GTK4Adwaita != NULL || GSThemeProvider_GTK4Wayland != NULL)
        && ([[environment objectForKey: @"WAYLAND_DISPLAY"] length] > 0
            || [[environment objectForKey: @"WAYLAND_SOCKET"] length] > 0))
      {
        // The Adwaita and Wayland providers need the Wayland display server for native widgets.
        [[NSUserDefaults standardUserDefaults]
          registerDefaults: @{ @"GSBackend": @"wayland" }];
      }
  }
#endif
  return NSApplicationMain (argc, argv);
}

