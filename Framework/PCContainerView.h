/*
 PCContainerView.h

 A plain view that shows one content view at a time, filling its bounds.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#ifndef _PCContainerView_h_
#define _PCContainerView_h_

#import <AppKit/NSView.h>

/* Holds the view that an area of the project window currently shows: the
 * editor, the project editor, or the build or run output. Unlike NSBox, it
 * draws nothing, so a theme gives it no frame. */
@interface PCContainerView : NSView
{
  NSView *_contentView;
}

- (NSView *)contentView;
/* Replaces the content view, which is resized with the receiver. */
- (void)setContentView:(NSView *)view;

@end

#endif
