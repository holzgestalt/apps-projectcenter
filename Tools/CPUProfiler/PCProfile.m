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

#import "PCProfile.h"

@implementation PCProfileFrame

@synthesize symbol = _symbol, image = _image;

- (id)initWithSymbol:(NSString *)symbol image:(NSString *)image
{
  if ((self = [super init]))
  {
    _symbol = [symbol copy];
    _image = [(image ?: @"") copy];
  }
  return self;
}

- (void)dealloc
{
  [_symbol release];
  [_image release];
  [super dealloc];
}

// Frames are immutable dictionary keys. Distinguish same-named symbols in different images.
- (id)copyWithZone:(NSZone *)zone
{
  return [self retain];
}

- (NSUInteger)hash
{
  return [_symbol hash] ^ [_image hash];
}

- (BOOL)isEqual:(id)object
{
  return object == self || ([object isKindOfClass:[PCProfileFrame class]]
    && [_symbol isEqual:[object symbol]] && [_image isEqual:[object image]]);
}

@end

@interface PCProfileNode ()
- (id)initWithFrame:(PCProfileFrame *)frame parent:(PCProfileNode *)parent;
- (void)addStack:(NSArray *)stack weight:(unsigned long long)weight;
- (void)finish;
@end

@implementation PCProfileNode

@synthesize frame = _frame, children = _children, weight = _weight;
@synthesize selfWeight = _selfWeight, heaviestWeight = _heaviestWeight;

- (id)initWithFrame:(PCProfileFrame *)frame parent:(PCProfileNode *)parent
{
  if ((self = [super init]))
  {
    _frame = [frame retain];
    _parent = parent;
  }
  return self;
}

- (void)dealloc
{
  [_frame release];
  [_childrenByFrame release];
  [_children release];
  [super dealloc];
}

- (void)addStack:(NSArray *)stack weight:(unsigned long long)weight
{
  PCProfileNode *node = self;
  for (PCProfileFrame *frame in [stack reverseObjectEnumerator])
  {
    node->_weight += weight;
    if (!node->_childrenByFrame)
      node->_childrenByFrame = [[NSMutableDictionary alloc] init];
    PCProfileNode *child = [node->_childrenByFrame objectForKey:frame];
    if (!child)
    {
      child = [[[PCProfileNode alloc] initWithFrame:frame parent:node] autorelease];
      [node->_childrenByFrame setObject:child forKey:frame];
    }
    node = child;
  }
  node->_weight += weight;
  node->_selfWeight += weight;
}

- (NSComparisonResult)compare:(PCProfileNode *)other
{
  if (_weight != other->_weight)
    return _weight > other->_weight ? NSOrderedAscending : NSOrderedDescending;
  NSComparisonResult order = [[_frame symbol] compare:[[other frame] symbol]];
  return order != NSOrderedSame ? order : [[_frame image] compare:[[other frame] image]];
}

- (void)finish
{
  _children = [[[_childrenByFrame allValues] sortedArrayUsingSelector:@selector(compare:)] retain];
  [_childrenByFrame release];
  _childrenByFrame = nil;
  _heaviestWeight = _selfWeight;
  for (PCProfileNode *child in _children)
  {
    [child finish];
    // Inclusive weight can favor a branch with many distinct, individually lighter stacks.
    if ([child heaviestWeight] > _heaviestWeight)
    {
      _heaviestWeight = [child heaviestWeight];
      _heaviestChild = child;
    }
  }
}

- (NSArray *)heaviestStack
{
  NSMutableArray *stack = [NSMutableArray array];
  for (PCProfileNode *node = self; node->_frame; node = node->_parent)
    [stack addObject:node];
  NSMutableArray *result = [NSMutableArray arrayWithArray:[[stack reverseObjectEnumerator] allObjects]];
  for (PCProfileNode *node = _heaviestChild; node; node = node->_heaviestChild)
    [result addObject:node];
  return result;
}

@end

@interface PCProfile ()
- (void)addStack:(NSArray *)stack weight:(unsigned long long)weight;
@end

// xctrace emits leaf-first frames and reuses XML objects with id/ref attributes.
@interface PCTimeProfileReader : NSObject <NSXMLParserDelegate>
{
  PCProfile *_profile;
  NSMutableDictionary *_objects;
  NSMutableArray *_stack;
  NSMutableString *_text;
  NSString *_valueID;
  NSString *_stackID;
  NSString *_frameID;
  NSString *_symbol;
  NSString *_image;
  unsigned long long _weight;
  BOOL _running;
  BOOL _inRow;
}
- (id)initWithProfile:(PCProfile *)profile;
@end

@implementation PCTimeProfileReader

- (id)initWithProfile:(PCProfile *)profile
{
  if ((self = [super init]))
  {
    _profile = profile;
    _objects = [[NSMutableDictionary alloc] init];
  }
  return self;
}

- (void)dealloc
{
  [_objects release];
  [_stack release];
  [_text release];
  [_valueID release];
  [_stackID release];
  [_frameID release];
  [_symbol release];
  [_image release];
  [super dealloc];
}

- (void)setValue:(NSString *)value forElement:(NSString *)element
{
  if ([element isEqualToString:@"weight"])
    _weight = strtoull([value UTF8String] ?: "", NULL, 10);
  else
    _running = [value isEqualToString:@"Running"];
}

- (void)parser:(NSXMLParser *)parser didStartElement:(NSString *)element
  namespaceURI:(NSString *)uri qualifiedName:(NSString *)name attributes:(NSDictionary *)attributes
{
  if ([element isEqualToString:@"row"])
  {
    _inRow = YES;
    _running = YES;
    _weight = 0;
    return;
  }
  if (!_inRow)
    return;

  NSString *key = [attributes objectForKey:@"id"];
  NSString *ref = [attributes objectForKey:@"ref"];
  id value = ref ? [_objects objectForKey:ref] : nil;
  if ([element isEqualToString:@"tagged-backtrace"] || [element isEqualToString:@"backtrace"])
  {
    _stackID = [key copy];
    _stack = value ? [value mutableCopy] : [[NSMutableArray alloc] init];
  }
  else if ([element isEqualToString:@"frame"] && _stack)
  {
    if (value)
      [_stack addObject:value];
    else if (!ref)
    {
      _frameID = [key copy];
      _symbol = [([attributes objectForKey:@"name"] ?: [attributes objectForKey:@"addr"] ?: @"Unknown") copy];
    }
  }
  else if ([element isEqualToString:@"binary"])
  {
    NSString *image = value ?: [attributes objectForKey:@"path"] ?: [attributes objectForKey:@"name"];
    if (key && image)
      [_objects setObject:image forKey:key];
    if (_symbol && !_image)
      _image = [image copy];
  }
  else if ([element isEqualToString:@"weight"] || [element isEqualToString:@"thread-state"])
  {
    if (ref)
      [self setValue:value forElement:element];
    else
    {
      _valueID = [key copy];
      _text = [[NSMutableString alloc] init];
    }
  }
}

- (void)parser:(NSXMLParser *)parser foundCharacters:(NSString *)characters
{
  [_text appendString:characters];
}

- (void)parser:(NSXMLParser *)parser didEndElement:(NSString *)element
  namespaceURI:(NSString *)uri qualifiedName:(NSString *)name
{
  if ([element isEqualToString:@"frame"] && _symbol)
  {
    PCProfileFrame *frame = [[PCProfileFrame alloc] initWithSymbol:_symbol image:_image];
    [_stack addObject:frame];
    if (_frameID)
      [_objects setObject:frame forKey:_frameID];
    [frame release];
    [_symbol release];
    _symbol = nil;
    [_image release];
    _image = nil;
    [_frameID release];
    _frameID = nil;
  }
  else if ([element isEqualToString:@"tagged-backtrace"] || [element isEqualToString:@"backtrace"])
  {
    if (_stackID)
      [_objects setObject:_stack forKey:_stackID];
    [_stackID release];
    _stackID = nil;
  }
  else if (_text && ([element isEqualToString:@"weight"] || [element isEqualToString:@"thread-state"]))
  {
    NSString *value = [_text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [self setValue:value forElement:element];
    if (_valueID)
      [_objects setObject:value forKey:_valueID];
    [_text release];
    _text = nil;
    [_valueID release];
    _valueID = nil;
  }
  else if ([element isEqualToString:@"row"])
  {
    if (_running)
      [_profile addStack:_stack weight:_weight];
    [_stack release];
    _stack = nil;
    _inRow = NO;
  }
}

@end

@implementation PCProfile

@synthesize root = _root, sampleCount = _sampleCount;

- (id)init
{
  if ((self = [super init]))
    _root = [[PCProfileNode alloc] initWithFrame:nil parent:nil];
  return self;
}

- (void)dealloc
{
  [_root release];
  [_applicationExecutable release];
  [_applicationBundlePrefix release];
  [_applicationImages release];
  [super dealloc];
}

- (void)setApplicationExecutable:(NSString *)executable bundle:(NSString *)bundle
{
  NSString *path = [[executable stringByResolvingSymlinksInPath] copy];
  NSString *prefix = [[[bundle stringByStandardizingPath] stringByAppendingString:@"/"] copy];
  [_applicationExecutable release];
  _applicationExecutable = path;
  [_applicationBundlePrefix release];
  _applicationBundlePrefix = prefix;
  [_applicationImages release];
  _applicationImages = [[NSMutableDictionary alloc] init];
}

- (BOOL)isApplicationFrame:(PCProfileFrame *)frame
{
  NSString *image = [frame image];
  if (![image isAbsolutePath] || !_applicationExecutable)
    return NO;

  NSNumber *cached = [_applicationImages objectForKey:image];
  if (cached)
    return [cached boolValue];

  NSString *path = [image stringByStandardizingPath];
  if (![path isEqualToString:_applicationExecutable] &&
      !(_applicationBundlePrefix && [path hasPrefix:_applicationBundlePrefix]))
    path = [path stringByResolvingSymlinksInPath];
  BOOL applicationCode = [path isEqualToString:_applicationExecutable] ||
    (_applicationBundlePrefix && [path hasPrefix:_applicationBundlePrefix]);
  [_applicationImages setObject:[NSNumber numberWithBool:applicationCode] forKey:image];
  return applicationCode;
}

- (void)addStack:(NSArray *)stack weight:(unsigned long long)weight
{
  if ([stack count] && weight)
  {
    [_root addStack:stack weight:weight];
    _sampleCount++;
  }
}

- (NSString *)displayWeight:(unsigned long long)weight
{
  if (_timeWeighted)
    return [NSString stringWithFormat:@"%.2f ms", weight / 1000000.0];
  return [NSString stringWithFormat:@"%llu", weight];
}

+ (PCProfile *)profileWithTimeProfilerURL:(NSURL *)url error:(NSError **)error
{
  PCProfile *profile = [[[self alloc] init] autorelease];
  profile->_timeWeighted = YES;
  NSXMLParser *parser = [[NSXMLParser alloc] initWithContentsOfURL:url];
  PCTimeProfileReader *reader = [[PCTimeProfileReader alloc] initWithProfile:profile];
  [parser setDelegate:reader];
  BOOL success = [parser parse];
  if (!success && error)
    *error = [parser parserError];
  [reader release];
  [parser release];
  if (!success)
    return nil;
  [profile->_root finish];
  return profile;
}

+ (PCProfile *)profileWithPerfScript:(NSString *)script
{
  PCProfile *profile = [[[self alloc] init] autorelease];
  NSMutableArray *stack = [NSMutableArray array];
  NSRegularExpression *framePattern = [NSRegularExpression
    regularExpressionWithPattern:@"^[ \\t]+([[:xdigit:]]+)[ \\t]+(.+)[ \\t]+\\((.*)\\)[ \\t]*$"
    options:0 error:NULL];
  // Each sample has an unindented header and/or a blank line separating its frame list.
  NSUInteger location = 0;
  while (location < [script length])
  {
    NSRange lineRange = [script lineRangeForRange:NSMakeRange(location, 0)];
    NSString *line = [[script substringWithRange:lineRange]
      stringByTrimmingCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    location = NSMaxRange(lineRange);
    NSTextCheckingResult *match = [framePattern firstMatchInString:line options:0 range:NSMakeRange(0, [line length])];
    if (!match)
    {
      [profile addStack:stack weight:1];
      [stack removeAllObjects];
      continue;
    }
    NSString *symbol = [line substringWithRange:[match rangeAtIndex:2]];
    if ([symbol isEqualToString:@"[unknown]"])
      symbol = [@"0x" stringByAppendingString:[line substringWithRange:[match rangeAtIndex:1]]];
    PCProfileFrame *frame = [[PCProfileFrame alloc] initWithSymbol:symbol
      image:[line substringWithRange:[match rangeAtIndex:3]]];
    [stack addObject:frame];
    [frame release];
  }
  [profile addStack:stack weight:1];
  [profile->_root finish];
  return profile;
}

@end
