/*
 PCContainerView.m

 A plain view that shows one content view at a time, filling its bounds.

 This file is part of GNUstep ProjectCenter.

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.
 */

#import "PCContainerView.h"
#import <ProjectCenter/PCDefines.h>

@implementation PCContainerView

- (void)dealloc
{
  RELEASE(_contentView);
  [super dealloc];
}

- (NSView *)contentView
{
  return _contentView;
}

- (void)setContentView:(NSView *)view
{
  if (view == _contentView)
  {
    return;
  }
  [_contentView removeFromSuperview];
  ASSIGN(_contentView, view);
  if (view)
  {
    [view setTranslatesAutoresizingMaskIntoConstraints:YES];
    [view setFrame:[self bounds]];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [self addSubview:view];
  }
}

@end
