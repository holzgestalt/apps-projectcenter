/*
 GNUstep ProjectCenter - http://www.gnustep.org/experience/ProjectCenter.html

 Copyright (C) 2001-2021 Free Software Foundation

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

#import <Foundation/Foundation.h>

@interface PCProfileFrame : NSObject <NSCopying>
{
@private
  NSString *_symbol;
  NSString *_image;
}

- (id)initWithSymbol:(NSString *)symbol image:(NSString *)image;
@property (readonly) NSString *symbol;
@property (readonly) NSString *image;

@end

@interface PCProfileNode : NSObject
{
@private
  PCProfileFrame *_frame;
  PCProfileNode *_parent;
  NSMutableDictionary *_childrenByFrame;
  NSArray *_children;
  unsigned long long _weight;
  unsigned long long _selfWeight;
  unsigned long long _heaviestWeight;
  PCProfileNode *_heaviestChild;
}

@property (readonly) PCProfileFrame *frame;
@property (readonly) NSArray *children;
@property (readonly) unsigned long long weight;
@property (readonly) unsigned long long selfWeight;
@property (readonly) unsigned long long heaviestWeight;

// Returns the complete stack containing the receiver, from the caller to the sampled frame.
- (NSArray *)heaviestStack;

@end

@interface PCProfile : NSObject
{
@private
  PCProfileNode *_root;
  NSUInteger _sampleCount;
  BOOL _timeWeighted;
  NSString *_applicationExecutable;
  NSString *_applicationBundlePrefix;
  NSMutableDictionary *_applicationImages;
}

@property (readonly) PCProfileNode *root;
@property (readonly) NSUInteger sampleCount;
- (NSString *)displayWeight:(unsigned long long)weight;
- (void)setApplicationExecutable:(NSString *)executable bundle:(NSString *)bundle;
- (BOOL)isApplicationFrame:(PCProfileFrame *)frame;

+ (PCProfile *)profileWithTimeProfilerURL:(NSURL *)url error:(NSError **)error;
+ (PCProfile *)profileWithPerfScript:(NSString *)script;

@end
