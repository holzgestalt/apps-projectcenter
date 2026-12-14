/*
 GNUstep ProjectCenter - line number ruler for the editor.
 */

#import "PCLineNumberRulerView.h"
#import "PCEditorView.h"
#import "PCEditor.h"

#import <ProjectCenter/PCDefines.h>
#import <ProjectCenter/PCProject.h>
#import <ProjectCenter/PCProjectManager.h>

#define PCBreakpointGutterWidth 18.0
#define PCBuildIssueStripeWidth 3.0

@interface PCLineNumberRulerView (PrivateMethods)
- (void)_loadBreakpoints;
@end

@implementation PCLineNumberRulerView

- (id)initWithScrollView:(NSScrollView *)scrollView textView:(PCEditorView *)textView
{
  if ((self = [super initWithScrollView:scrollView
                            orientation:NSVerticalRuler]) != nil)
  {
    NSFont *font;
    
    _textView = textView;
    font = [NSFont userFixedPitchFontOfSize:10.0];
    _attributes = [[NSDictionary alloc]
                   initWithObjectsAndKeys:
                     font, NSFontAttributeName,
                   [NSColor secondaryLabelColor], NSForegroundColorAttributeName,
                   nil];
    _breakpoints = [[NSMutableSet alloc] init];
    _showsLineNumbers = YES;
    
    [self setClientView:textView];
    [self setRuleThickness:40.0];
    [self _loadBreakpoints];
    
    [[[scrollView contentView] superview] setPostsFrameChangedNotifications:YES];
    [[scrollView contentView] setPostsBoundsChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(invalidateLineNumbers:)
     name:NSViewBoundsDidChangeNotification
     object:[scrollView contentView]];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(invalidateLineNumbers:)
     name:NSTextDidChangeNotification
     object:textView];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(breakpointDidChange:)
     name:PCProjectBreakpointNotification
     object:nil];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(debuggerStateDidChange:)
     name:PCDebuggerStateDidChangeNotification
     object:nil];
  }
  
  return self;
}

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  RELEASE(_attributes);
  RELEASE(_breakpoints);
  [super dealloc];
}

- (NSString *)_filePath
{
  id editor;
  
  editor = [_textView editor];
  if (editor != nil && [editor respondsToSelector:@selector(path)])
  {
    return [editor path];
  }
  
  return nil;
}

- (PCProject *)_project
{
  id editor;
  id editorManager;
  
  editor = [_textView editor];
  if (editor != nil && [editor respondsToSelector:@selector(editorManager)])
  {
    editorManager = [editor editorManager];
    if (editorManager != nil &&
        [editorManager respondsToSelector:@selector(projectManager)])
    {
      return [[editorManager projectManager] activeProject];
    }
  }
  
  return nil;
}

- (void)_loadBreakpoints
{
  NSArray *items;
  NSString *path;
  PCProject *project;
  NSEnumerator *e;
  NSDictionary *dict;
  
  path = [self _filePath];
  project = [self _project];
  if (path == nil || project == nil)
  {
    return;
  }
  
  items = [project breakpoints];
  e = [items objectEnumerator];
  while ((dict = [e nextObject]) != nil)
  {
    if (![dict isKindOfClass:[NSDictionary class]])
    {
      continue;
    }
    if ([[project absolutePathForBreakpointFile:[dict objectForKey:@"File"]]
         isEqualToString:path])
    {
      NSNumber *line = [dict objectForKey:@"Line"];
      if (line != nil &&
          [project canSetBreakpointForFile:path
                                      line:[line unsignedIntegerValue]])
      {
        [_breakpoints addObject:line];
      }
    }
  }
}

- (void)_setStoredBreakpointAtLine:(NSUInteger)line enabled:(BOOL)enabled
{
  NSString *path;
  PCProject *project;
  
  path = [self _filePath];
  project = [self _project];
  if (path == nil || project == nil || line == 0)
  {
    return;
  }
  
  [project setBreakpointForFile:path line:line enabled:enabled];
}

- (NSUInteger)_lineNumberForCharacterIndex:(NSUInteger)index
{
  NSString *string;
  NSUInteger i;
  NSUInteger lineNumber;
  NSUInteger length;
  
  string = [_textView string];
  length = [string length];
  if (index > length)
  {
    index = length;
  }
  
  lineNumber = 1;
  for (i = 0; i < index; i++)
  {
    if ([string characterAtIndex:i] == '\n')
    {
      lineNumber++;
    }
  }
  
  return lineNumber;
}

- (NSUInteger)_lineCount
{
  NSString *string;
  NSUInteger i;
  NSUInteger count;
  
  string = [_textView string];
  count = 1;
  for (i = 0; i < [string length]; i++)
  {
    if ([string characterAtIndex:i] == '\n')
    {
      count++;
    }
  }
  
  return count;
}

- (void)_updateRuleThickness
{
  NSUInteger lineCount;
  NSUInteger digits;
  CGFloat width;
  
  if (!_showsLineNumbers)
  {
    width = PCBreakpointGutterWidth;
    if ([self ruleThickness] != width)
    {
      [self setRuleThickness:width];
    }
    return;
  }
  
  lineCount = [self _lineCount];
  digits = 1;
  while (lineCount >= 10)
  {
    digits++;
    lineCount /= 10;
  }
  
  width = PCBreakpointGutterWidth + 8.0
  + digits * [[NSFont userFixedPitchFontOfSize:10.0] widthOfString:@"8"];
  if (width < 44.0)
  {
    width = 44.0;
  }
  
  if ([self ruleThickness] != width)
  {
    [self setRuleThickness:width];
  }
}

- (void)setShowsLineNumbers:(BOOL)flag
{
  if (_showsLineNumbers == flag)
  {
    return;
  }
  
  _showsLineNumbers = flag;
  [self _updateRuleThickness];
  [self setNeedsDisplay:YES];
}

- (BOOL)showsLineNumbers
{
  return _showsLineNumbers;
}

- (void)invalidateLineNumbers:(NSNotification *)notification
{
  [self _updateRuleThickness];
  [self setNeedsDisplay:YES];
}

- (void)breakpointDidChange:(NSNotification *)notification
{
  NSDictionary *info;
  NSString *path;
  NSNumber *line;
  NSNumber *enabled;
  
  info = [notification object];
  if (![info isKindOfClass:[NSDictionary class]])
  {
    return;
  }
  
  path = [info objectForKey:@"File"];
  line = [info objectForKey:@"Line"];
  enabled = [info objectForKey:@"Enabled"];
  if (path == nil || line == nil || ![path isEqualToString:[self _filePath]])
  {
    return;
  }
  
  if (enabled == nil || [enabled boolValue])
  {
    [_breakpoints addObject:line];
  }
  else
  {
    [_breakpoints removeObject:line];
  }
  
  [self setNeedsDisplay:YES];
}

- (NSUInteger)executionLine
{
  return _executionLine;
}

/* The debugger's current frame is marked in its file, as in Xcode. */
- (void)debuggerStateDidChange:(NSNotification *)notification
{
  NSDictionary *info = [notification userInfo];
  NSString *file = [info objectForKey:@"File"];
  NSString *path = [self _filePath];
  NSUInteger line = 0;
  
  if ([[info objectForKey:@"State"] isEqual:PCDebuggerStateStopped]
      && file != nil && path != nil
      && [[file stringByStandardizingPath] isEqual:[path stringByStandardizingPath]])
  {
    line = [[info objectForKey:@"Line"] unsignedIntegerValue];
  }
  if (line != _executionLine)
  {
    _executionLine = line;
    [self setNeedsDisplay:YES];
  }
}

static void PCDrawBreakpointTag(NSRect rect, NSColor *fill)
{
  NSBezierPath *tag = [NSBezierPath bezierPath];
  CGFloat tip = NSHeight(rect) / 2.0;
  
  [tag moveToPoint:NSMakePoint(NSMinX(rect), NSMinY(rect))];
  [tag lineToPoint:NSMakePoint(NSMaxX(rect) - tip, NSMinY(rect))];
  [tag lineToPoint:NSMakePoint(NSMaxX(rect), NSMidY(rect))];
  [tag lineToPoint:NSMakePoint(NSMaxX(rect) - tip, NSMaxY(rect))];
  [tag lineToPoint:NSMakePoint(NSMinX(rect), NSMaxY(rect))];
  [tag closePath];
  [fill set];
  [tag fill];
}

- (void)drawHashMarksAndLabelsInRect:(NSRect)rect
{
  NSLayoutManager *layoutManager;
  NSTextContainer *textContainer;
  NSString *string;
  NSRange glyphRange;
  NSRange charRange;
  NSUInteger glyphIndex;
  NSUInteger lineNumber;
  NSRect bounds;
  NSRect visibleRect;
  NSSize inset;
  NSRect containerVisibleRect;
  NSUInteger stringLength;
  NSUInteger glyphLimit;
  
  [self _updateRuleThickness];
  
  bounds = [self bounds];
  if (NSIsEmptyRect(bounds))
  {
    return;
  }
  
  /* The gutter is part of the editor: the text view's background, with no
   * shading or lines of its own. */
  [([_textView drawsBackground] && [_textView backgroundColor]
    ? [_textView backgroundColor] : [NSColor textBackgroundColor]) set];
  NSRectFill(bounds);
  
  layoutManager = [_textView layoutManager];
  textContainer = [_textView textContainer];
  string = [_textView string];
  stringLength = [string length];
  if (layoutManager == nil || textContainer == nil || stringLength == 0)
  {
    return;
  }
  
  inset = [_textView textContainerInset];
  visibleRect = [_textView visibleRect];
  containerVisibleRect = visibleRect;
  containerVisibleRect.origin.x -= inset.width;
  containerVisibleRect.origin.y -= inset.height;
  
  glyphRange = [layoutManager glyphRangeForBoundingRect:containerVisibleRect
                                        inTextContainer:textContainer];
  charRange = [layoutManager characterRangeForGlyphRange:glyphRange
                                        actualGlyphRange:NULL];
  if (charRange.location == NSNotFound)
  {
    return;
  }
  
  lineNumber = [self _lineNumberForCharacterIndex:charRange.location];
  glyphLimit = NSMaxRange(glyphRange);
  if (glyphLimit > [layoutManager numberOfGlyphs])
  {
    glyphLimit = [layoutManager numberOfGlyphs];
  }
  
  for (glyphIndex = glyphRange.location;
       glyphIndex < glyphLimit;
       glyphIndex++)
  {
    NSRect glyphRect;
    NSRange lineRange;
    NSString *label;
    NSSize labelSize;
    NSPoint point;
    CGFloat markerY;
    NSColor *issueColor;
    
    charRange = [layoutManager characterRangeForGlyphRange:NSMakeRange(glyphIndex, 1)
                                          actualGlyphRange:NULL];
    if (charRange.location == NSNotFound || charRange.location >= stringLength)
    {
      continue;
    }
    
    lineRange = [string lineRangeForRange:NSMakeRange(charRange.location, 0)];
    if (charRange.location != lineRange.location)
    {
      NSRange nextGlyphRange;
      
      nextGlyphRange = [layoutManager glyphRangeForCharacterRange:lineRange
                                             actualCharacterRange:NULL];
      if (NSMaxRange(nextGlyphRange) > glyphIndex)
      {
        if (glyphIndex == glyphRange.location)
        {
          lineNumber++;
        }
        glyphIndex = NSMaxRange(nextGlyphRange) - 1;
      }
      continue;
    }
    
    glyphRect = [layoutManager boundingRectForGlyphRange:NSMakeRange(glyphIndex, 1)
                                         inTextContainer:textContainer];
    markerY = NSMinY(glyphRect) + inset.height - NSMinY(visibleRect);
    issueColor = [_textView buildIssueColorAtLineStart:lineRange.location];
    if (issueColor != nil)
    {
      [[issueColor colorWithAlphaComponent:0.10] setFill];
      NSRectFillUsingOperation(NSMakeRect(NSMinX(bounds), markerY,
                                         NSWidth(bounds), NSHeight(glyphRect)),
                               NSCompositingOperationSourceOver);
    }
    if (_showsLineNumbers)
    {
      label = [NSString stringWithFormat:@"%lu", (unsigned long)lineNumber];
      labelSize = [label sizeWithAttributes:_attributes];
      point = NSMakePoint(NSMaxX(bounds) - labelSize.width - 5.0,
                          NSMinY(glyphRect) + inset.height
                          - NSMinY(visibleRect));
      [label drawAtPoint:point withAttributes:_attributes];
    }
    
    /* Xcode: a blue tag across the gutter for a breakpoint, a green one
     * for the line where the program is paused. */
    if ([_breakpoints containsObject:[NSNumber numberWithUnsignedInteger:lineNumber]])
    {
      PCDrawBreakpointTag(NSMakeRect(1.0, markerY + 1.0, NSMaxX(bounds) - 2.0,
                                     NSHeight(glyphRect) - 2.0),
                          [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.85 alpha:1.0]);
      if (_showsLineNumbers)
      {
        NSMutableDictionary *white = [[_attributes mutableCopy] autorelease];
        NSString *number = [NSString stringWithFormat:@"%lu", (unsigned long)lineNumber];
        NSSize size;
        
        [white setObject:[NSColor whiteColor] forKey:NSForegroundColorAttributeName];
        size = [number sizeWithAttributes:white];
        [number drawAtPoint:NSMakePoint(NSMaxX(bounds) - size.width - 5.0,
                                        NSMinY(glyphRect) + inset.height - NSMinY(visibleRect))
             withAttributes:white];
      }
    }
    if (lineNumber == _executionLine)
    {
      PCDrawBreakpointTag(NSMakeRect(1.0, markerY + 3.0, PCBreakpointGutterWidth - 2.0,
                                     MAX(4.0, NSHeight(glyphRect) - 6.0)),
                          [NSColor colorWithCalibratedRed:0.30 green:0.70 blue:0.30 alpha:1.0]);
    }
    if (issueColor != nil)
    {
      [issueColor setFill];
      NSRectFill(NSMakeRect(NSMaxX(bounds) - PCBuildIssueStripeWidth, markerY,
                            PCBuildIssueStripeWidth, NSHeight(glyphRect)));
    }
    
    lineNumber++;
  }
}

- (void)drawRect:(NSRect)rect
{
  [self drawHashMarksAndLabelsInRect:rect];
}

- (NSUInteger)_characterIndexForPoint:(NSPoint)point
{
  NSLayoutManager *layoutManager;
  NSTextContainer *textContainer;
  NSString *string;
  NSRect visibleRect;
  NSPoint origin;
  NSPoint containerPoint;
  NSUInteger glyphIndex, glyphCount;
  NSRange charRange;
  
  string = [_textView string];
  if ([string length] == 0)
  {
    return 0;
  }
  
  layoutManager = [_textView layoutManager];
  textContainer = [_textView textContainer];
  visibleRect = [_textView visibleRect];
  origin = [_textView textContainerOrigin];
  containerPoint = NSMakePoint([textContainer lineFragmentPadding],
                               NSMinY(visibleRect) + point.y - origin.y);
  
  glyphIndex = [layoutManager glyphIndexForPoint:containerPoint
                                 inTextContainer:textContainer];
  glyphCount = [layoutManager numberOfGlyphs];
  if (glyphCount == 0)
  {
    return 0;
  }
  glyphIndex = MIN(glyphIndex, glyphCount - 1);
  
  charRange = [layoutManager characterRangeForGlyphRange:NSMakeRange(glyphIndex, 1)
                                        actualGlyphRange:NULL];
  return charRange.location;
}

- (void)mouseDown:(NSEvent *)event
{
  NSPoint point;
  NSUInteger index;
  NSUInteger line;
  NSNumber *lineNumber;
  NSString *path;
  PCProject *project;
  BOOL enabled;
  BOOL hasBreakpoint;
  
  point = [self convertPoint:[event locationInWindow] fromView:nil];
  index = [self _characterIndexForPoint:point];
  if (point.x >= NSMaxX([self bounds]) - PCBuildIssueStripeWidth)
  {
    NSUInteger start;
    NSString *string = [_textView string];

    [string getLineStart:&start end:NULL contentsEnd:NULL
                forRange:NSMakeRange(MIN(index, [string length]), 0)];
    if ([_textView buildIssueColorAtLineStart:start] != nil)
    {
      [_textView showBuildIssuesAtLineStart:start forEvent:event inView:self];
      return;
    }
  }
  if (point.x >= PCBreakpointGutterWidth)
  {
    return;
  }
  line = [self _lineNumberForCharacterIndex:index];
  lineNumber = [NSNumber numberWithUnsignedInteger:line];
  path = [self _filePath];
  project = [self _project];
  
  if (path == nil || project == nil)
  {
    return;
  }
  
  if (![project canSetBreakpointForFile:path line:line])
  {
    return;
  }
  
  hasBreakpoint = [_breakpoints containsObject:lineNumber];
  if (hasBreakpoint)
  {
    [_breakpoints removeObject:lineNumber];
    enabled = NO;
  }
  else if (!hasBreakpoint)
  {
    [_breakpoints addObject:lineNumber];
    enabled = YES;
  }
  else
  {
    return;
  }
  
  [self _setStoredBreakpointAtLine:line enabled:enabled];
  [[NSNotificationCenter defaultCenter]
   postNotificationName:PCProjectBreakpointNotification
   object:[NSDictionary dictionaryWithObjectsAndKeys:
           path, @"File",
           lineNumber, @"Line",
           [NSNumber numberWithBool:enabled], @"Enabled",
           nil]];
  
  [self setNeedsDisplay:YES];
}

@end
