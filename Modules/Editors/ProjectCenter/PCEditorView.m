/*
 PCEditorView.m

 Implementation of the PCEditorView class for the
 ProjectManager application.

 Copyright (C) 2005-2021 Free Software Foundation
 Saso Kiselkov
 Serg Stoyan
 Riccardo Mottola

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License as published by
 the Free Software Foundation; either version 2 of the License, or
 (at your option) any later version.

 This program is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with this program; if not, write to the Free Software
 Foundation, Inc., 31 Milk Street #960789 Boston, MA 02196 USA
 */

#import "PCEditorView.h"

#import <Foundation/NSString.h>
#import <Foundation/NSUserDefaults.h>
#import <Foundation/NSArchiver.h>
#import <Foundation/NSFileManager.h>

#ifdef GNUSTEP
#import <AppKit/PSOperators.h>
#endif
#import <AppKit/NSColor.h>
#import <AppKit/NSEvent.h>
#import <AppKit/NSWindow.h>
#import <AppKit/NSCursor.h>
#import <AppKit/NSLayoutManager.h>
#import <AppKit/NSFont.h>
#import <AppKit/NSParagraphStyle.h>
#import <AppKit/NSScrollView.h>
#import <AppKit/NSRulerView.h>

#import <ctype.h>

#import <ProjectCenter/PCProjectManager.h>

#import "PCEditor.h"
#import "SyntaxHighlighter.h"
#import "LineJumper.h"
#import "Modules/Preferences/EditorFSC/PCEditorFSCPrefs.h"

#define SYNTAX_HL_DELAY 0.05
#define EDITOR_TAB_WIDTH 2

static BOOL IsOpeningDelimiter(unichar c)
{
  return c == '{' || c == '[' || c == '(';
}

static BOOL IsClosingDelimiter(unichar c)
{
  return c == '}' || c == ']' || c == ')';
}

static unichar OpeningDelimiterForClosingDelimiter(unichar c)
{
  if (c == '}')
  {
    return '{';
  }
  if (c == ']')
  {
    return '[';
  }
  if (c == ')')
  {
    return '(';
  }

  return 0;
}

@interface PCEditorView ()
- (void)_drawInvisiblesInRect:(NSRect)rect;
- (void)insertEditorText:(NSString *)text;
@end

NSString *const PCBuildIssueEditorRangeKey = @"EditorRange";

@interface PCEditorView (Private)

- (void)insertSpaceFillAlignedAtTabsOfSize:(NSUInteger)tabSize;
- (void)performIndentation;
- (NSUInteger)editorTabWidth;
- (NSUInteger)editorIndentWidth;
- (BOOL)editorUsesTabs;
- (void)loadIndentSettingsIfNeeded;
- (NSString *)clangFormatPathForFilePath:(NSString *)filePath;
- (void)loadIndentSettingsFromClangFormatAtPath:(NSString *)path;
- (NSString *)indentStringForColumnCount:(NSUInteger)columns;
- (NSInteger)indentationColumnsOfLineAtIndex:(NSInteger)index
                                   forString:(NSString *)string;
- (NSInteger)indentForLineAtIndex:(NSInteger)index
                        forString:(NSString *)string;
- (NSInteger)indentAfterNewlineAtIndex:(NSInteger)index
                             forString:(NSString *)string;
- (NSInteger)indentForClosingDelimiterAtIndex:(NSInteger)index
                                    forString:(NSString *)string;
- (BOOL)lineBeforeIndexIsControlStatement:(NSInteger)index
                                forString:(NSString *)string;
- (NSInteger)lineStartIndexForIndex:(NSInteger)index forString:(NSString *)string;
- (NSInteger)lineEndIndexForIndex:(NSInteger)index forString:(NSString *)string;
- (void)shiftSelectedLinesForward:(BOOL)forward;
- (NSUInteger)indexByMovingSelectionEdge:(NSUInteger)index
                               direction:(NSInteger)direction
                                inString:(NSString *)string;
- (NSRange)selectionRangeWithAnchor:(NSUInteger)anchor
                              point:(NSUInteger)point;
- (NSUInteger)movementOriginForSelection;
- (NSUInteger)movementEndForSelection;
- (void)setSelectionWithAnchor:(NSUInteger)anchor
                         point:(NSUInteger)point;

@end

@implementation PCEditorView (Private)

- (NSUInteger)editorTabWidth
{
  [self loadIndentSettingsIfNeeded];

  return editorTabWidth;
}

- (NSUInteger)editorIndentWidth
{
  [self loadIndentSettingsIfNeeded];

  return editorIndentWidth;
}

- (BOOL)editorUsesTabs
{
  [self loadIndentSettingsIfNeeded];

  return editorUsesTabs;
}

- (void)loadIndentSettingsIfNeeded
{
  NSString *filePath;
  NSString *clangFormatPath;
  NSDictionary *projectIndentation;
  NSNumber *setting;

  if (editorIndentSettingsLoaded)
  {
    return;
  }

  editorIndentSettingsLoaded = YES;
  editorIndentWidth = EDITOR_TAB_WIDTH;
  editorTabWidth = EDITOR_TAB_WIDTH;
  editorUsesTabs = NO;

  filePath = [editor filePath];
  if (filePath == nil)
  {
    return;
  }

  clangFormatPath = [self clangFormatPathForFilePath:filePath];
  if (clangFormatPath != nil)
  {
    [self loadIndentSettingsFromClangFormatAtPath:clangFormatPath];
  }

  // Xcode's explicit settings for this file override the formatting defaults.
  projectIndentation = [editor projectIndentation];
  setting = [projectIndentation objectForKey:@"indentWidth"];
  if (setting != nil)
  {
    editorIndentWidth = [setting unsignedIntegerValue];
  }
  setting = [projectIndentation objectForKey:@"tabWidth"];
  if (setting != nil)
  {
    editorTabWidth = [setting unsignedIntegerValue];
  }
  setting = [projectIndentation objectForKey:@"usesTabs"];
  if (setting != nil)
  {
    editorUsesTabs = [setting boolValue];
  }
}

- (NSString *)clangFormatPathForFilePath:(NSString *)filePath
{
  NSFileManager *fm;
  NSString *directory;

  fm = [NSFileManager defaultManager];
  directory = [filePath stringByDeletingLastPathComponent];
  while ([directory length] > 0)
  {
    NSString *candidate;
    NSString *parent;

    candidate = [directory stringByAppendingPathComponent:@".clang-format"];
    if ([fm isReadableFileAtPath:candidate])
    {
      return candidate;
    }

    parent = [directory stringByDeletingLastPathComponent];
    if ([parent isEqualToString:directory])
    {
      break;
    }
    directory = parent;
  }

  return nil;
}

- (void)loadIndentSettingsFromClangFormatAtPath:(NSString *)path
{
  NSString *contents;
  NSArray *lines;
  NSEnumerator *e;
  NSString *line;

  contents = [NSString stringWithContentsOfFile:path
                                       encoding:NSUTF8StringEncoding
                                          error:NULL];
  if (contents == nil)
  {
    return;
  }

  lines = [contents componentsSeparatedByString:@"\n"];
  e = [lines objectEnumerator];
  while ((line = [e nextObject]) != nil)
  {
    NSRange commentRange;
    NSRange separatorRange;
    NSString *key;
    NSString *value;
    NSInteger number;

    commentRange = [line rangeOfString:@"#"];
    if (commentRange.location != NSNotFound)
    {
      line = [line substringToIndex:commentRange.location];
    }

    separatorRange = [line rangeOfString:@":"];
    if (separatorRange.location == NSNotFound)
    {
      continue;
    }

    key = [[line substringToIndex:separatorRange.location]
           stringByTrimmingCharactersInSet:
             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    value = [[line substringFromIndex:NSMaxRange(separatorRange)]
             stringByTrimmingCharactersInSet:
               [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([value hasPrefix:@"\""] && [value hasSuffix:@"\""]
        && [value length] >= 2)
    {
      value = [value substringWithRange:NSMakeRange(1, [value length] - 2)];
    }

    number = [value integerValue];
    if ([key isEqualToString:@"IndentWidth"] && number > 0)
    {
      editorIndentWidth = number;
    }
    else if ([key isEqualToString:@"TabWidth"] && number > 0)
    {
      editorTabWidth = number;
    }
    else if ([key isEqualToString:@"UseTab"])
    {
      editorUsesTabs =
      !([value caseInsensitiveCompare:@"Never"] == NSOrderedSame
        || [value caseInsensitiveCompare:@"false"] == NSOrderedSame
        || [value caseInsensitiveCompare:@"No"] == NSOrderedSame);
    }
  }
}

- (NSString *)indentStringForColumnCount:(NSUInteger)columns
{
  NSMutableString *indentString;
  NSUInteger tabWidth;

  indentString = [NSMutableString string];
  tabWidth = [self editorTabWidth];
  if (tabWidth == 0)
  {
    tabWidth = EDITOR_TAB_WIDTH;
  }

  if ([self editorUsesTabs])
  {
    while (columns >= tabWidth)
    {
      [indentString appendString:@"\t"];
      columns -= tabWidth;
    }
  }
  while (columns > 0)
  {
    [indentString appendString:@" "];
    columns--;
  }

  return indentString;
}

- (NSInteger)indentationColumnsOfLineAtIndex:(NSInteger)index
                                   forString:(NSString *)string
{
  NSInteger line_start = [self lineStartIndexForIndex:index forString:string];
  NSInteger string_length = [string length];
  NSInteger tab_width = [self editorTabWidth];
  NSInteger columns = 0;

  for (NSInteger offset = line_start; offset < string_length; offset++)
  {
    unichar c = [string characterAtIndex:offset];

    if (c == '\t')
    {
      columns += tab_width - (columns % tab_width);
    }
    else if (c == ' ')
    {
      columns++;
    }
    else
    {
      break;
    }
  }

  return columns;
}

- (NSInteger)indentForLineAtIndex:(NSInteger)index
                        forString:(NSString *)string
{
  NSInteger offset;
  NSInteger brace_level = 0;
  NSInteger bracket_level = 0;
  NSInteger paren_level = 0;
  NSInteger string_length = [string length];

  if (string_length == 0)
  {
    return 0;
  }

  if (index <= 0)
  {
    return 0;
  }

  if (index > string_length)
  {
    index = string_length;
  }

  for (offset = index - 1; offset >= 0; offset--)
  {
    unichar c = [string characterAtIndex:offset];

    if (c == '}')
    {
      brace_level++;
    }
    else if (c == ']')
    {
      bracket_level++;
    }
    else if (c == ')')
    {
      paren_level++;
    }
    else if (c == '{')
    {
      if (brace_level == 0)
      {
        NSInteger indent;
        NSInteger line_start;
        NSInteger cur_line_start;

        indent = [self indentationColumnsOfLineAtIndex:offset forString:string];
        line_start = [self lineStartIndexForIndex:offset
                                        forString:string];
        cur_line_start = [self lineStartIndexForIndex:index
                                            forString:string];

        if (line_start == cur_line_start)
        {
          return indent;
        }

        return indent + [self editorIndentWidth];
      }
      else
      {
        brace_level--;
      }
    }
    else if (c == '[')
    {
      if (bracket_level == 0)
      {
        NSInteger indent;
        NSInteger line_start;
        NSInteger cur_line_start;

        indent = [self indentationColumnsOfLineAtIndex:offset forString:string];
        line_start = [self lineStartIndexForIndex:offset
                                        forString:string];
        cur_line_start = [self lineStartIndexForIndex:index
                                            forString:string];

        if (line_start == cur_line_start)
        {
          return indent;
        }

        return indent + [self editorIndentWidth];
      }
      else
      {
        bracket_level--;
      }
    }
    else if (c == '(')
    {
      if (paren_level == 0)
      {
        NSInteger indent;
        NSInteger line_start;
        NSInteger cur_line_start;

        indent = [self indentationColumnsOfLineAtIndex:offset forString:string];
        line_start = [self lineStartIndexForIndex:offset
                                        forString:string];
        cur_line_start = [self lineStartIndexForIndex:index
                                            forString:string];

        if (line_start == cur_line_start)
        {
          return indent;
        }

        return indent + [self editorIndentWidth];
      }
      else
      {
        paren_level--;
      }
    }
  }

  NSCharacterSet *nonWhitespace = [[NSCharacterSet whitespaceAndNewlineCharacterSet] invertedSet];
  NSRange previousText = [string rangeOfCharacterFromSet:nonWhitespace
                                                options:NSBackwardsSearch
                                                  range:NSMakeRange(0, index)];
  return previousText.location == NSNotFound ? 0
    : [self indentationColumnsOfLineAtIndex:previousText.location forString:string];
}

- (NSInteger)indentAfterNewlineAtIndex:(NSInteger)index
                             forString:(NSString *)string
{
  NSInteger offset;

  offset = [self indentForLineAtIndex:index forString:string];
  if (index > 0 && index <= [string length]
      && IsOpeningDelimiter([string characterAtIndex:index - 1]))
  {
    offset += [self editorIndentWidth];
  }
  else if ([self lineBeforeIndexIsControlStatement:index forString:string])
  {
    offset += [self editorIndentWidth];
  }

  return offset;
}

- (NSInteger)indentForClosingDelimiterAtIndex:(NSInteger)index
                                    forString:(NSString *)string
{
  NSInteger offset;
  NSInteger level;
  NSInteger string_length;
  unichar closing_delimiter;
  unichar opening_delimiter;

  string_length = [string length];
  if (string_length == 0 || index < 0 || index >= string_length)
  {
    return 0;
  }

  closing_delimiter = [string characterAtIndex:index];
  opening_delimiter = OpeningDelimiterForClosingDelimiter(closing_delimiter);
  if (opening_delimiter == 0)
  {
    return 0;
  }

  level = 0;
  for (offset = index - 1; offset >= 0; offset--)
  {
    unichar c = [string characterAtIndex:offset];

    if (c == closing_delimiter)
    {
      level++;
    }
    else if (c == opening_delimiter)
    {
      if (level == 0)
      {
        return [self indentationColumnsOfLineAtIndex:offset forString:string];
      }
      level--;
    }
    else if (IsClosingDelimiter(c))
    {
      unichar other_opening_delimiter;

      other_opening_delimiter = OpeningDelimiterForClosingDelimiter(c);
      while (offset > 0)
      {
        offset--;
        c = [string characterAtIndex:offset];
        if (c == other_opening_delimiter)
        {
          break;
        }
      }
    }
  }

  return 0;
}

- (BOOL)lineBeforeIndexIsControlStatement:(NSInteger)index
                                forString:(NSString *)string
{
  NSArray *keywords;
  NSInteger line_start;
  NSInteger line_end;
  NSInteger string_length;
  NSInteger target_index;
  NSString *line;
  NSString *keyword;
  NSEnumerator *e;

  string_length = [string length];
  if (string_length == 0 || index <= 0)
  {
    return NO;
  }

  if (index > string_length)
  {
    index = string_length;
  }

  target_index = index - 1;
  if (target_index < 0)
  {
    return NO;
  }

  line_start = [self lineStartIndexForIndex:target_index forString:string];
  line_end = [self lineEndIndexForIndex:target_index forString:string];
  if (index < line_end)
  {
    line_end = index;
  }
  if (line_end <= line_start)
  {
    return NO;
  }

  line = [[string substringWithRange:NSMakeRange(line_start,
                                                 line_end - line_start)]
          stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
  if ([line length] == 0 || [line hasSuffix:@";"] || [line hasSuffix:@"{"])
  {
    return NO;
  }

  keywords = [NSArray arrayWithObjects:@"if", @"else", @"while", @"for",
              @"switch", @"do", @"@try", @"@catch",
              @"@finally", @"@synchronized", nil];
  e = [keywords objectEnumerator];
  while ((keyword = [e nextObject]) != nil)
  {
    NSUInteger length = [keyword length];

    if ([line isEqualToString:keyword])
    {
      return YES;
    }
    if ([line hasPrefix:[keyword stringByAppendingString:@" "]])
    {
      return YES;
    }
    if ([line length] > length
        && [line hasPrefix:keyword]
        && [line characterAtIndex:length] == '(')
    {
      return YES;
    }
  }

  return NO;
}

- (void)shiftSelectedLinesForward:(BOOL)forward
{
  NSString *string;
  NSRange selected_range;
  NSUInteger line_start;
  NSUInteger line_end;
  NSUInteger contents_end;
  NSUInteger edit_end_index;
  NSRange edit_range;
  NSMutableString *replacement;
  NSUInteger cursor;
  NSUInteger tab_width;

  selected_range = [self selectedRange];
  if (selected_range.length == 0)
  {
    if (forward)
    {
      string = [self string];
      if ([string length] == 0)
      {
        [self insertSpaceFillAlignedAtTabsOfSize:[self editorTabWidth]];
      }
      else
      {
        [self performIndentation];
      }
    }
    return;
  }

  string = [self string];
  if ([string length] == 0)
  {
    return;
  }

  [string getLineStart:&line_start
                   end:NULL
           contentsEnd:NULL
              forRange:NSMakeRange(selected_range.location, 0)];

  edit_end_index = NSMaxRange(selected_range);
  if (edit_end_index > selected_range.location
      && edit_end_index <= [string length]
      && [string characterAtIndex:edit_end_index - 1] == '\n')
  {
    edit_end_index--;
  }
  if (edit_end_index > [string length])
  {
    edit_end_index = [string length];
  }

  [string getLineStart:NULL
                   end:&line_end
           contentsEnd:NULL
              forRange:NSMakeRange(edit_end_index, 0)];
  edit_range = NSMakeRange(line_start, line_end - line_start);
  replacement = [[NSMutableString alloc]
                 initWithCapacity:edit_range.length + [self editorIndentWidth]];
  tab_width = [self editorIndentWidth];

  cursor = line_start;
  while (cursor < line_end)
  {
    NSUInteger next_line_start;
    NSUInteger line_length;

    [string getLineStart:NULL
                     end:&next_line_start
             contentsEnd:&contents_end
                forRange:NSMakeRange(cursor, 0)];
    if (next_line_start <= cursor)
    {
      break;
    }
    line_length = next_line_start - cursor;

    if (forward)
    {
      [replacement appendString:[self indentStringForColumnCount:tab_width]];
      [replacement appendString:
       [string substringWithRange:NSMakeRange(cursor,
                                              line_length)]];
    }
    else
    {
      NSUInteger remove_count;

      remove_count = 0;
      if (cursor < contents_end
          && [string characterAtIndex:cursor] == '\t')
      {
        remove_count = 1;
      }
      else
      {
        while (remove_count < tab_width
               && cursor + remove_count < contents_end
               && [string characterAtIndex:cursor + remove_count] == ' ')
        {
          remove_count++;
        }
      }

      [replacement appendString:
       [string substringWithRange:
        NSMakeRange(cursor + remove_count,
                    line_length - remove_count)]];
    }

    cursor = next_line_start;
  }

  if ([self shouldChangeTextInRange:edit_range replacementString:replacement])
  {
    [[self textStorage] replaceCharactersInRange:edit_range
                                      withString:replacement];
    [self setSelectedRange:NSMakeRange(line_start, [replacement length])];
  }

  [replacement release];
}

- (NSUInteger)indexByMovingSelectionEdge:(NSUInteger)index
                               direction:(NSInteger)direction
                                inString:(NSString *)string
{
  NSUInteger string_length;
  NSUInteger line_start;
  NSUInteger line_end;
  NSUInteger target_line_start;
  NSUInteger target_contents_end;
  NSUInteger column;

  string_length = [string length];
  if (string_length == 0)
  {
    return 0;
  }

  if (index > string_length)
  {
    index = string_length;
  }

  [string getLineStart:&line_start
                   end:&line_end
           contentsEnd:NULL
              forRange:NSMakeRange(index, 0)];
  column = index - line_start;

  if (direction < 0)
  {
    if (line_start == 0)
    {
      return index;
    }

    [string getLineStart:&target_line_start
                     end:NULL
             contentsEnd:&target_contents_end
                forRange:NSMakeRange(line_start - 1, 0)];
  }
  else
  {
    if (line_end >= string_length)
    {
      return index;
    }

    [string getLineStart:&target_line_start
                     end:NULL
             contentsEnd:&target_contents_end
                forRange:NSMakeRange(line_end, 0)];
  }

  if (column > target_contents_end - target_line_start)
  {
    column = target_contents_end - target_line_start;
  }

  return target_line_start + column;
}

- (NSRange)selectionRangeWithAnchor:(NSUInteger)anchor
                              point:(NSUInteger)point
{
  if (point < anchor)
  {
    return NSMakeRange(point, anchor - point);
  }

  return NSMakeRange(anchor, point - anchor);
}

- (NSUInteger)movementOriginForSelection
{
  NSRange range = [self selectedRange];

  if ([self selectionAffinity] == NSSelectionAffinityUpstream)
  {
    return range.location;
  }

  return NSMaxRange(range);
}

- (NSUInteger)movementEndForSelection
{
  NSRange range = [self selectedRange];

  if ([self selectionAffinity] == NSSelectionAffinityDownstream)
  {
    return range.location;
  }

  return NSMaxRange(range);
}

- (void)setSelectionWithAnchor:(NSUInteger)anchor
                         point:(NSUInteger)point
{
  NSSelectionAffinity affinity;
  NSRange range;

  range = [self selectionRangeWithAnchor:anchor point:point];
  affinity = (anchor < point)
  ? NSSelectionAffinityDownstream
  : NSSelectionAffinityUpstream;

  [self setSelectedRange:range affinity:affinity stillSelecting:YES];
  [self scrollRangeToVisible:NSMakeRange(point, 0)];
}

/**
 * Makes the receiver insert as many spaces at the current insertion
 * location as are required to reach the nearest tab-character boundary.
 *
 * @argument tabSize Specifies how many spaces represent one tab.
 */
- (void)insertSpaceFillAlignedAtTabsOfSize:(NSUInteger)tabSize
{
  char buf[tabSize];
  NSString * string = [self string];
  NSUInteger lineLength;
  NSUInteger tabWidth;
  SEL sel = @selector(characterAtIndex:);
  unichar (* charAtIndex)(NSString*, SEL, NSUInteger) =
  (unichar (*)(NSString*, SEL, NSUInteger))
  [string methodForSelector: sel];
  NSInteger i;
  NSUInteger skip;

  tabWidth = [self editorTabWidth];
  if (tabWidth == 0)
  {
    tabWidth = EDITOR_TAB_WIDTH;
  }

  // computes the column width of the current line
  for (i = (NSInteger)[self selectedRange].location - 1;
       i >= 0 && charAtIndex(string, sel, i) != '\n';
       i--)
  {
  }
  for (i++, lineLength = 0;
       i < [self selectedRange].location;
       i++)
  {
    if (charAtIndex(string, sel, i) == '\t')
    {
      lineLength += tabWidth - (lineLength % tabWidth);
    }
    else
    {
      lineLength++;
    }
  }

  skip = tabSize - (lineLength % tabSize);
  if (skip == 0)
  {
    skip = tabSize;
  }

  if ([self editorUsesTabs] && skip == tabSize)
  {
    [self insertEditorText:@"\t"];
  }
  else
  {
    memset(buf, ' ', skip);
    NSString *spaces = [[[NSString alloc] initWithBytes:buf length:skip
                                              encoding:NSASCIIStringEncoding] autorelease];
    [self insertEditorText:spaces];
  }
}

// Go backward to first '\n' char or start of file
- (NSInteger)lineStartIndexForIndex:(NSInteger)index forString:(NSString *)string
{
  NSInteger line_start = MAX(0, MIN(index, (NSInteger)[string length]));
  while (line_start > 0 && [string characterAtIndex:line_start - 1] != '\n')
  {
    line_start--;
  }
  return line_start;
}

- (NSInteger)lineEndIndexForIndex:(NSInteger)index forString:(NSString *)string
{
  NSInteger line_end;
  NSInteger string_length = [string length];

  if (string_length == 0)
  {
    return 0;
  }
  if (index >= string_length)
  {
    index = string_length - 1;
  }
  if (index < 0)
  {
    return 0;
  }

  // Get line start index moving from index backwards
  for (line_end = index;line_end < string_length;line_end++)
  {
    if ([string characterAtIndex:line_end] == '\n')
    {
      break;
    }
  }

  return line_end < string_length ? line_end : string_length;
}

- (void)performIndentation
{
  NSString *string = [self string];
  NSInteger location = [self selectedRange].location;
  NSInteger line_start = [self lineStartIndexForIndex:location forString:string];
  NSInteger first_char_index = line_start;
  NSInteger string_length = [string length];
  NSCharacterSet *whitespace = [NSCharacterSet whitespaceCharacterSet];
  unichar first_char = 0;

  for (; first_char_index < string_length; first_char_index++)
  {
    first_char = [string characterAtIndex:first_char_index];
    if (first_char == '\n' || ![whitespace characterIsMember:first_char])
    {
      break;
    }
  }

  NSInteger columns;
  if (IsClosingDelimiter(first_char))
  {
    columns = [self indentForClosingDelimiterAtIndex:first_char_index forString:string];
  }
  else
  {
    columns = [self indentForLineAtIndex:location forString:string];
    if (first_char == '{' && [self lineBeforeIndexIsControlStatement:location forString:string])
    {
      columns += [self editorIndentWidth];
    }
  }

  NSRange whitespace_range = NSMakeRange(line_start, first_char_index - line_start);
  NSString *indent = [self indentStringForColumnCount:columns];
  if ([self shouldChangeTextInRange:whitespace_range replacementString:indent])
  {
    [[self textStorage] replaceCharactersInRange:whitespace_range withString:indent];
  }
}

@end

@implementation PCEditorView

- (void)_updateScrollViewNotifications
{
  NSScrollView *scrollView;
  NSClipView *clipView;

  [[NSNotificationCenter defaultCenter] removeObserver:self
                                                  name:NSViewBoundsDidChangeNotification
                                                object:nil];
  [[NSNotificationCenter defaultCenter] removeObserver:self
                                                  name:NSViewFrameDidChangeNotification
                                                object:self];

  scrollView = [self enclosingScrollView];
  clipView = [scrollView contentView];
  if (clipView != nil)
  {
    [clipView setPostsBoundsChangedNotifications:YES];
    [self setPostsFrameChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(invalidateVisibleText:)
     name:NSViewBoundsDidChangeNotification
     object:clipView];
    [[NSNotificationCenter defaultCenter]
     addObserver:self
     selector:@selector(invalidateVisibleText:)
     name:NSViewFrameDidChangeNotification
     object:self];
  }
}

- (void)viewDidMoveToSuperview
{
  [super viewDidMoveToSuperview];
  [self _updateScrollViewNotifications];
}

+ (NSFont *)defaultEditorFont
{
  NSFont         *font = nil;

  font = [NSFont userFixedPitchFontOfSize:0];
  return font;
}

+ (NSFont *)defaultEditorBoldFont
{
  NSFont *font = [self defaultEditorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSBoldFontMask];
}

+ (NSFont *)defaultEditorItalicFont
{
  NSFont *font = [self defaultEditorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSItalicFontMask];
}

+ (NSFont *)defaultEditorBoldItalicFont
{
  NSFont *font = [self defaultEditorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSBoldFontMask |
          NSItalicFontMask];
}

- (NSFont *)editorFont
{
  id <PCPreferences> prefs;
  NSString          *fontName;
  CGFloat            fontSize;
  NSFont            *font = nil;

  prefs = [[[editor editorManager] projectManager] prefController];

  fontName = [prefs stringForKey:EditorTextFont];
  fontSize = [prefs floatForKey:EditorTextFontSize];

  font = [NSFont fontWithName:fontName size:fontSize];
  if (font == nil)
    font = [NSFont userFixedPitchFontOfSize:0];

  return font;
}

- (NSFont *)editorBoldFont
{
  NSFont *font = [self editorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSBoldFontMask];
}

- (NSFont *)editorItalicFont
{
  NSFont *font = [self editorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSItalicFontMask];
}

- (NSFont *)editorBoldItalicFont
{
  NSFont *font = [self editorFont];

  return [[NSFontManager sharedFontManager] convertFont:font
                                            toHaveTrait:NSBoldFontMask |
          NSItalicFontMask];
}

- (CGFloat)editorCharacterWidth
{
  CGFloat width;

  width = [[self editorFont] widthOfString:@"8"];
  if (width <= 0.0)
  {
    width = [[NSFont userFixedPitchFontOfSize:0.0] widthOfString:@"8"];
  }
  if (width <= 0.0)
  {
    width = 8.0;
  }

  return width;
}

- (NSParagraphStyle *)editorParagraphStyle
{
  NSMutableParagraphStyle *style;

  style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy]
           autorelease];
  [style setLineSpacing:2.0];
  [style setTabStops:[NSArray array]];
  [style setDefaultTabInterval:[self editorCharacterWidth] *
   [self editorTabWidth]];

  return style;
}

- (void)updateEditorParagraphStyle
{
  NSParagraphStyle *style;
  NSMutableDictionary *typingAttributes;
  NSTextStorage *storage;
  NSUInteger length;

  style = [self editorParagraphStyle];
  [self setDefaultParagraphStyle:style];

  typingAttributes = [[[self typingAttributes] mutableCopy] autorelease];
  if (typingAttributes == nil)
  {
    typingAttributes = [NSMutableDictionary dictionary];
  }
  [typingAttributes setObject:style forKey:NSParagraphStyleAttributeName];
  [self setTypingAttributes:typingAttributes];

  storage = [self textStorage];
  length = [storage length];
  if (length > 0)
  {
    [storage addAttribute:NSParagraphStyleAttributeName
                    value:style
                    range:NSMakeRange(0, length)];
  }
}

// ---
- (BOOL)becomeFirstResponder
{
  return [editor becomeFirstResponder:self];
}

- (BOOL)resignFirstResponder
{
  return [editor resignFirstResponder:self];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)theEvent
{
  return YES;
}
// ---

- (void)dealloc
{
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  TEST_RELEASE(highlighter);
  RELEASE(buildIssueLines);
  RELEASE(buildIssueRanges);
  RELEASE(buildIssueBadges);

  [super dealloc];
}

- (void)setEditor:(NSObject <CodeEditor> *)anEditor
{
  editor = (PCEditor *)anEditor;
}

- (NSObject <CodeEditor> *)editor
{
  return editor;
}

- (void)drawRect:(NSRect)r
{
  if (highlighter)
  {
    NSRange drawnRange;
    NSValue *timerInfo;

    drawnRange = [[self layoutManager]
                  glyphRangeForBoundingRect:r inTextContainer:[self textContainer]];
    drawnRange = [[self layoutManager] characterRangeForGlyphRange:drawnRange
                                                  actualGlyphRange:NULL];

    timerInfo = [NSValue valueWithRange:drawnRange];

    if (nil != hlTimer)
    {
      [hlTimer invalidate];
      hlTimer = nil;
    }

    hlTimer = [NSTimer scheduledTimerWithTimeInterval:SYNTAX_HL_DELAY
                                               target:self
                                             selector:@selector(highlightRangeFromTimer:)
                                             userInfo:timerInfo
                                              repeats:NO];
  }

  [super drawRect:r];
  [self _drawBuildIssuesInRect:r background:NO];
  if (showsInvisibles)
  {
    [self _drawInvisiblesInRect:r];
  }
}

- (void)drawViewBackgroundInRect:(NSRect)rect
{
  [super drawViewBackgroundInRect:rect];
  [self _drawBuildIssuesInRect:rect background:YES];
}

- (void)invalidateVisibleText:(NSNotification *)notification
{
  [buildIssueBadges removeAllObjects];
  [self setNeedsDisplayInRect:[self visibleRect]];
}

- (void)highlightRangeFromTimer:(NSTimer *)t
{
  NSRange range;

  range = [(NSValue *)[t userInfo] rangeValue];
  hlTimer = nil;
  [highlighter highlightRange:range];
}

- (void)createSyntaxHighlighterForFileType:(NSString *)fileType
{
  ASSIGN(highlighter,
         [[[SyntaxHighlighter alloc] initWithFileType:fileType
                                          textStorage:[self textStorage]]
          autorelease]);
  [highlighter setNormalFont: [self editorFont]];
  [highlighter setBoldFont: [self editorBoldFont]];
  [highlighter setItalicFont: [self editorItalicFont]];
  [highlighter setBoldItalicFont: [self editorBoldItalicFont]];
  [highlighter setTextColor: [self textColor]];
  [highlighter setConditionalCompilationSettings:[editor conditionalCompilationSettings]];
}

- (void)setConditionalCompilationSettings:(NSDictionary *)settings
{
  [highlighter setConditionalCompilationSettings:settings];
  [self setNeedsDisplay:YES];
}

- (void) cancelOperation: (id)sender
{
  // ignore ESC char
}

- (void) insertNewline: (id)sender
{
  NSInteger location = [self selectedRange].location;
  NSInteger  offset = [self indentAfterNewlineAtIndex:location
                                      forString:[self string]];
  NSMutableString *replacement;

  replacement = [NSMutableString stringWithString:@"\n"];
  [replacement appendString:[self indentStringForColumnCount:offset]];
  [self insertEditorText:replacement];
}

- (void)insertEditorText:(NSString *)text
{
  NSRange range = [self selectedRange];
  if ([self shouldChangeTextInRange:range replacementString:text])
  {
    [[self textStorage] replaceCharactersInRange:range withString:text];
    [self setSelectedRange:NSMakeRange(range.location + [text length], 0)];
    [self didChangeText];
  }
}

#ifdef GNUSTEP
- (void)insertText:(id)insertString
#else
- (void)insertText:(id)insertString replacementRange:(NSRange)replacementRange
#endif
{
  NSString *text;
  NSString *string;
  NSRange selected_range;
  NSInteger line_start;
  NSInteger offset;
  BOOL should_indent;

  text = nil;
  if ([insertString isKindOfClass:[NSString class]])
  {
    text = insertString;
  }
  else if ([insertString respondsToSelector:@selector(string)])
  {
    text = [insertString string];
  }

  selected_range = [self selectedRange];
#ifndef GNUSTEP
  if (replacementRange.location != NSNotFound)
  {
    selected_range = replacementRange;
  }
  else if ([self hasMarkedText])
  {
    selected_range = [self markedRange];
  }
#endif
  should_indent = NO;
  if (text != nil && [text length] == 1
      && IsClosingDelimiter([text characterAtIndex:0]))
  {
    string = [self string];
    line_start = [self lineStartIndexForIndex:selected_range.location
                                    forString:string];
    should_indent = YES;
    for (offset = line_start; offset < selected_range.location; offset++)
    {
      if (!isspace([string characterAtIndex:offset]))
      {
        should_indent = NO;
        break;
      }
    }
  }

#ifdef GNUSTEP
  [super insertText:insertString];
#else
  [super insertText:insertString replacementRange:replacementRange];
#endif

  if (should_indent)
  {
    [self performIndentation];
  }
}

- (void) insertTab: (id)sender
{
  [self shiftSelectedLinesForward:YES];
}

- (void) insertBacktab: (id)sender
{
  [self shiftSelectedLinesForward:NO];
}

- (void)moveUpAndModifySelection:(id)sender
{
  NSString *string;
  NSUInteger anchor;
  NSUInteger point;

  string = [self string];
  anchor = [self movementEndForSelection];
  point = [self indexByMovingSelectionEdge:[self movementOriginForSelection]
                                 direction:-1
                                  inString:string];
  [self setSelectionWithAnchor:anchor point:point];
}

- (void)moveDownAndModifySelection:(id)sender
{
  NSString *string;
  NSUInteger anchor;
  NSUInteger point;

  string = [self string];
  anchor = [self movementEndForSelection];
  point = [self indexByMovingSelectionEdge:[self movementOriginForSelection]
                                 direction:1
                                  inString:string];
  [self setSelectionWithAnchor:anchor point:point];
}

- (void)moveBackwardAndModifySelection:(id)sender
{
  NSUInteger anchor;
  NSUInteger point;

  anchor = [self movementEndForSelection];
  point = [self movementOriginForSelection];
  if (point > 0)
  {
    point--;
  }

  [self setSelectionWithAnchor:anchor point:point];
}

- (void)moveForwardAndModifySelection:(id)sender
{
  NSUInteger anchor;
  NSUInteger point;
  NSUInteger length;

  anchor = [self movementEndForSelection];
  point = [self movementOriginForSelection];
  length = [[self string] length];
  if (point < length)
  {
    point++;
  }

  [self setSelectionWithAnchor:anchor point:point];
}

- (void)moveLeftAndModifySelection:(id)sender
{
  [self moveBackwardAndModifySelection:sender];
}

- (void)moveRightAndModifySelection:(id)sender
{
  [self moveForwardAndModifySelection:sender];
}

/* This extra change tracking is required in order to inform the document
 * that the text is changing _before_ it actually changes. This is required
 * so that the document can un-highlight any highlit characters before the
 * change occurs and after the change recompute any new highlighting.
 */
- (void)keyDown:(NSEvent *)ev
{
  [editor editorTextViewWillPressKey:self];
  [super keyDown:ev];
  [editor editorTextViewDidPressKey:self];
}

- (void)paste:sender
{
  [editor editorTextViewWillPressKey:self];
  [super paste:sender];
  [editor editorTextViewDidPressKey:self];
}

- (void)mouseDown:(NSEvent *)ev
{
  NSPoint point = [self convertPoint:[ev locationInWindow] fromView:nil];

  for (NSNumber *start in buildIssueBadges)
  {
    if (NSPointInRect(point, [[buildIssueBadges objectForKey:start] rectValue]))
    {
      [self showBuildIssuesAtLineStart:[start unsignedIntegerValue] forEvent:ev inView:self];
      return;
    }
  }
  [editor editorTextViewWillPressKey:self];
  [super mouseDown:ev];
  [editor editorTextViewDidPressKey:self];
}

- (NSRect)selectionRect
{
#ifdef GNUSTEP
  return _insertionPointRect;
#else
  NSLayoutManager *layoutManager = [self layoutManager];
  NSRange glyphRange = [layoutManager glyphRangeForCharacterRange:[self selectedRange] actualCharacterRange:NULL];
  NSRect rect = [layoutManager boundingRectForGlyphRange:glyphRange inTextContainer:[self textContainer]];
  NSPoint origin = [self textContainerOrigin];

  return NSOffsetRect(rect, origin.x, origin.y);
#endif
}

- (BOOL)usesFindPanel
{
  return YES;
}

- (void)performGoToLinePanelAction:(id)sender
{
  LineJumper *lj;

  lj = [LineJumper sharedInstance];
  [lj orderFrontLinePanel:self];
}

- (void)goToLineNumber:(NSUInteger)lineNumber
{
  NSUInteger   offset;
  NSUInteger   i;
  NSString     *line;
  NSEnumerator *e;
  NSArray      *lines;
  NSRange      range;

  lines = [[self string] componentsSeparatedByString: @"\n"];
  e = [lines objectEnumerator];

  for (offset = 0, i = 1;
       (line = [e nextObject]) != nil && i < lineNumber;
       i++, offset += [line length] + 1);

  if (line != nil)
  {
    range = NSMakeRange(offset, [line length]);
  }
  else
  {
    range = NSMakeRange([[self string] length], 0);
  }
  [self setSelectedRange:range];
  [self scrollRangeToVisible:range];
}

// ===========================================================================
// ==== Invisibles
// ===========================================================================

- (BOOL)showsInvisibles
{
  return showsInvisibles;
}

- (void)setShowsInvisibles:(BOOL)flag
{
  if (showsInvisibles != flag)
  {
    showsInvisibles = flag;
    [self setNeedsDisplay:YES];
  }
}

/* Edit → Show Invisibles: the preference, for every editor. */
- (void)toggleInvisibles:(id)sender
{
  [editor setShowsInvisibles:!showsInvisibles];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem
{
  if ([menuItem action] == @selector(toggleInvisibles:))
  {
    [menuItem setState:(showsInvisibles ? NSControlStateValueOn : NSControlStateValueOff)];
    return YES;
  }
  if ([menuItem action] == @selector(_copyBuildIssue:))
  {
    return YES;
  }
  if ([NSTextView instancesRespondToSelector:@selector(validateMenuItem:)])
  {
    return [super validateMenuItem:menuItem];
  }
  return YES;
}

/* A middle dot for each space, an arrow head at the start of each tab's
 * column and a not sign at each line end of the text in rect, in the text
 * color, faint. */
- (void)_drawInvisiblesInRect:(NSRect)rect
{
  NSLayoutManager *layoutManager = [self layoutManager];
  NSTextContainer *container = [self textContainer];
  NSString        *string = [[self textStorage] string];
  NSPoint         origin = [self textContainerOrigin];
  NSColor         *color = [self textColor] ? [self textColor] : [NSColor textColor];
  NSDictionary    *attributes;
  NSFont          *font = [self editorFont];
  NSColor         *faint = [color colorWithAlphaComponent:0.35];
  NSString        *space = [NSString stringWithFormat:@"%C", (unichar)0x00B7];
  NSString        *tab = @"\t";  // drawn as a path
  NSString        *lineEnd = [NSString stringWithFormat:@"%C", (unichar)0x00AC];
  NSRange         glyphs, characters;
  NSUInteger      i;

  if (layoutManager == nil || container == nil || [string length] == 0)
  {
    return;
  }
  attributes = [NSDictionary dictionaryWithObjectsAndKeys:
                font, NSFontAttributeName,
                faint, NSForegroundColorAttributeName,
                nil];
  glyphs = [layoutManager glyphRangeForBoundingRect:NSOffsetRect(rect, -origin.x, -origin.y)
                                    inTextContainer:container];
  characters = [layoutManager characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
  for (i = characters.location; i < NSMaxRange(characters) && i < [string length]; i++)
  {
    unichar  c = [string characterAtIndex:i];
    NSString *marker;
    NSRect   box;
    NSSize   size;

    if (c == ' ') marker = space;
    else if (c == '\t') marker = tab;
    else if (c == '\n' || c == '\r') marker = lineEnd;
    else continue;

    if (marker == lineEnd)
    {
      /* After the line's last character: a line end's own glyph may be laid
       * out at the start of the line. */
      NSUInteger glyph = [layoutManager glyphIndexForCharacterAtIndex:i];
      NSRect     line = [layoutManager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
      unichar    previous = i > 0 ? [string characterAtIndex:i - 1] : '\n';

      box = NSMakeRect(NSMinX(line) + [container lineFragmentPadding], NSMinY(line), 0, NSHeight(line));
      if (previous != '\n' && previous != '\r')
      {
        NSRect last = [layoutManager boundingRectForGlyphRange:
                       NSMakeRange([layoutManager glyphIndexForCharacterAtIndex:i - 1], 1)
                                               inTextContainer:container];

        box.origin.x = NSMaxX(last);
      }
    }
    else
    {
      box = [layoutManager boundingRectForGlyphRange:
             NSMakeRange([layoutManager glyphIndexForCharacterAtIndex:i], 1)
                                     inTextContainer:container];
    }
    box = NSOffsetRect(box, origin.x, origin.y);
    if (marker == tab)
    {
      /* A ">" at the left of the tab's column, centred on the x-height. */
      NSUInteger   glyph = [layoutManager glyphIndexForCharacterAtIndex:i];
      NSRect       line = [layoutManager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
      CGFloat      baseline = NSMinY(line) + [layoutManager locationForGlyphAtIndex:glyph].y + origin.y;
      CGFloat      pointSize = [font pointSize];
      CGFloat      height = pointSize * 0.5;
      CGFloat      width = pointSize * 0.3;
      CGFloat      middle = baseline - [font xHeight] / 2;
      CGFloat      left = NSMinX(box) + pointSize * 0.15;
      NSBezierPath *head = [NSBezierPath bezierPath];

      [head moveToPoint:NSMakePoint(left, middle - height / 2)];
      [head lineToPoint:NSMakePoint(left + width, middle)];
      [head lineToPoint:NSMakePoint(left, middle + height / 2)];
      [head setLineWidth:MAX(1.0, pointSize / 10)];
      [head setLineCapStyle:NSLineCapStyleRound];
      [head setLineJoinStyle:NSLineJoinStyleRound];
      [faint set];
      [head stroke];
      continue;
    }
    size = [marker sizeWithAttributes:attributes];
    if (marker != lineEnd && NSWidth(box) > size.width)
    {
      box.origin.x += (NSWidth(box) - size.width) / 2;  // centered in the space
    }
    [marker drawAtPoint:NSMakePoint(NSMinX(box), NSMinY(box)) withAttributes:attributes];
  }
}

// ===========================================================================
// ==== Jump to Definition
// ===========================================================================

/* The character at a point of the view, or NSNotFound. */
- (NSUInteger)_characterIndexAtPoint:(NSPoint)point
{
  NSLayoutManager *layoutManager = [self layoutManager];
  NSPoint         origin = [self textContainerOrigin];
  CGFloat         fraction = 0.0;
  NSUInteger      glyph;

  if (layoutManager == nil || [[self string] length] == 0)
  {
    return NSNotFound;
  }
  point.x -= origin.x;
  point.y -= origin.y;
  glyph = [layoutManager glyphIndexForPoint:point
                            inTextContainer:[self textContainer]
             fractionOfDistanceThroughGlyph:&fraction];
  return [layoutManager characterIndexForGlyphAtIndex:glyph];
}

/* The text view's menu, with Jump to Definition first. A click outside the
 * selection moves the insertion point there first, as Xcode does. */
- (NSMenu *)menuForEvent:(NSEvent *)event
{
  NSMenu     *menu = [[[super menuForEvent:event] copy] autorelease];
  NSPoint    point = [self convertPoint:[event locationInWindow] fromView:nil];
  NSUInteger index = [self _characterIndexAtPoint:point];
  NSMenuItem *item;

  if (index != NSNotFound
      && !NSLocationInRange(index, [self selectedRange]))
  {
    [self setSelectedRange:NSMakeRange(index, 0)];
  }
  if (menu == nil)
  {
    menu = [[[NSMenu alloc] initWithTitle:@""] autorelease];
  }
  else if ([menu numberOfItems] > 0)
  {
    [menu insertItem:[NSMenuItem separatorItem] atIndex:0];
  }
  item = [[NSMenuItem alloc] initWithTitle:_(@"Jump to Definition")
                                    action:@selector(jumpToDefinition:)
                             keyEquivalent:@""];
  [item setTarget:self];
  [menu insertItem:item atIndex:0];
  [item release];
  return menu;
}

/* Edit → Find → Jump to Definition (Control-Command-J), and the menu above:
 * the definition of the symbol at the selection. */
- (void)jumpToDefinition:(id)sender
{
  [editor jumpToDefinitionAtIndex:[self selectedRange].location inView:self];
}

// ===========================================================================
// ==== Build issues
// ===========================================================================

- (void)setBuildIssues:(NSArray *)issues
{
  if ([issues count] == 0 && [buildIssueLines count] == 0)
  {
    return;
  }

  NSString *string = [self string];
  NSUInteger length = [string length];
  NSMutableDictionary *lines = [NSMutableDictionary dictionary];
  NSMutableDictionary *ranges = [NSMutableDictionary dictionary];
  NSArray *sorted = [issues sortedArrayUsingDescriptors:@[
    [NSSortDescriptor sortDescriptorWithKey:@"Type" ascending:YES]]];

  for (NSDictionary *issue in sorted)
  {
    NSRange anchor = [[issue objectForKey:PCBuildIssueEditorRangeKey] rangeValue];
    NSUInteger start, contentsEnd;
    NSNumber *number;
    NSMutableArray *lineIssues;

    if (anchor.location > length || anchor.length > length - anchor.location)
    {
      continue;
    }
    [string getLineStart:&start end:NULL contentsEnd:&contentsEnd
                forRange:NSMakeRange(anchor.location, 0)];
    number = @(start);
    lineIssues = [lines objectForKey:number];
    if (lineIssues == nil)
    {
      lineIssues = [NSMutableArray array];
      [lines setObject:lineIssues forKey:number];
      [ranges setObject:[NSValue valueWithRange:NSMakeRange(start, contentsEnd - start)]
                 forKey:number];
    }
    [lineIssues addObject:issue];
  }
  ASSIGN(buildIssueLines, lines);
  ASSIGN(buildIssueRanges, ranges);
  [buildIssueBadges removeAllObjects];
  [self setNeedsDisplay:YES];
  [[[self enclosingScrollView] verticalRulerView] setNeedsDisplay:YES];
}

- (NSColor *)_colorForBuildIssue:(NSDictionary *)issue
{
  return [[issue objectForKey:@"Type"] isEqual:@"error"]
    ? [NSColor systemRedColor] : [NSColor systemOrangeColor];
}

- (NSColor *)buildIssueColorAtLineStart:(NSUInteger)start
{
  NSDictionary *issue = [[buildIssueLines objectForKey:@(start)] firstObject];
  return issue == nil ? nil : [self _colorForBuildIssue:issue];
}

/* Clang and Swift's LLVM-style diagnostics report one-based UTF-8 byte columns.
 * The text system uses UTF-16 indices. Missing columns still get a line marker. */
NSRange PCBuildIssueUnderline(NSString *string, NSRange line, NSInteger column)
{
  if (column > 0 && line.length > 0)
  {
    NSString *source = [string substringWithRange:line];
    NSData *utf8 = [source dataUsingEncoding:NSUTF8StringEncoding];
    NSUInteger offset = column - 1;

    if (offset < [utf8 length])
    {
      NSString *prefix = [[[NSString alloc] initWithBytes:[utf8 bytes] length:offset
                                                 encoding:NSUTF8StringEncoding] autorelease];
      if (prefix != nil && [prefix length] < line.length)
      {
        NSUInteger start = line.location + [prefix length];
        NSRange character = [string rangeOfComposedCharacterSequenceAtIndex:start];
        NSMutableCharacterSet *word = [[[NSCharacterSet alphanumericCharacterSet] mutableCopy]
                                      autorelease];

        [word addCharactersInString:@"_"];
        if ([word characterIsMember:[string characterAtIndex:start]])
        {
          NSRange rest = NSMakeRange(NSMaxRange(character), NSMaxRange(line) - NSMaxRange(character));
          NSRange end = [string rangeOfCharacterFromSet:[word invertedSet] options:0 range:rest];
          return NSMakeRange(character.location,
                            (end.location == NSNotFound ? NSMaxRange(line) : end.location)
                            - character.location);
        }
        return character;
      }
    }
  }
  return NSMakeRange(NSNotFound, 0);
}

- (void)goToBuildIssueAtLine:(NSUInteger)line column:(NSInteger)column
{
  NSString *string = [self string];
  NSUInteger start = 0;
  NSUInteger contentsEnd;
  NSRange underline;

  for (NSUInteger current = 1; current < line && start < [string length]; current++)
  {
    [string getLineStart:NULL end:&start contentsEnd:NULL forRange:NSMakeRange(start, 0)];
  }
  contentsEnd = start;
  if (start < [string length])
  {
    [string getLineStart:NULL end:NULL contentsEnd:&contentsEnd forRange:NSMakeRange(start, 0)];
  }
  underline = PCBuildIssueUnderline(string, NSMakeRange(start, contentsEnd - start), column);
  [self goToBuildIssueAtCharacterIndex:underline.location == NSNotFound ? start : underline.location];
}

- (void)goToBuildIssueAtCharacterIndex:(NSUInteger)index
{
  NSRange caret = NSMakeRange(MIN(index, [[self string] length]), 0);

  [self setSelectedRange:caret];
  [self scrollRangeToVisible:caret];
}

static void PCDrawBuildIssueWave(NSRect rect, NSColor *color)
{
  CGFloat x = NSMinX(rect), y = NSMaxY(rect) - 2;
  CGFloat rise = -1.6;
  NSBezierPath *path = [NSBezierPath bezierPath];

  [path moveToPoint:NSMakePoint(x, y)];
  while (x < NSMaxX(rect))
  {
    CGFloat next = MIN(NSMaxX(rect), x + 3);
    NSPoint middle = NSMakePoint((x + next) / 2, y + rise);
    [path curveToPoint:NSMakePoint(next, y) controlPoint1:middle controlPoint2:middle];
    rise = -rise;
    x = next;
  }
  [color setStroke];
  [path setLineWidth:1];
  [path stroke];
}

- (void)_drawBuildIssueBadgeForLine:(NSNumber *)line issues:(NSArray *)issues
                          fragment:(NSRect)fragment codeEdge:(CGFloat)codeEdge
                           visible:(NSRect)visible
{
  NSDictionary *issue = [issues firstObject];
  NSColor *color = [self _colorForBuildIssue:issue];
  NSFont *font = [NSFont systemFontOfSize:MAX(9, [[self editorFont] pointSize] - 1)];
  NSMutableParagraphStyle *style = [[[NSParagraphStyle defaultParagraphStyle] mutableCopy] autorelease];
  NSString *message = [issue objectForKey:@"Message"];
  NSString *label = [issues count] > 1 ? [NSString stringWithFormat:@"%lu", (unsigned long)[issues count]] : @"!";
  NSDictionary *attributes;
  CGFloat right = NSMaxX(visible) - 7;
  CGFloat available = right - MAX(codeEdge + 12, NSMinX(visible));
  CGFloat height = NSHeight(fragment) - 2;
  CGFloat badgeWidth = MAX(18, height);
  CGFloat messageWidth = 0;
  NSRect pill, badge;
  NSSize labelSize;

  if (available < badgeWidth || height <= 0 || !NSIntersectsRect(fragment, visible))
  {
    return;
  }
  [style setLineBreakMode:NSLineBreakByTruncatingTail];
  attributes = @{NSFontAttributeName:font, NSForegroundColorAttributeName:[NSColor textColor],
                 NSParagraphStyleAttributeName:style};
  if (available >= badgeWidth + 40 && [message length] > 0)
  {
    messageWidth = MIN(available - badgeWidth, ceil([message sizeWithAttributes:attributes].width) + 14);
  }
  pill = NSMakeRect(right - badgeWidth - messageWidth, NSMinY(fragment) + 1,
                    badgeWidth + messageWidth, height);
  badge = NSMakeRect(NSMinX(pill), NSMinY(pill), badgeWidth, height);
  [buildIssueBadges setObject:[NSValue valueWithRect:badge] forKey:line];

  [[color colorWithAlphaComponent:0.14] setFill];
  [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:5 yRadius:5] fill];
  [color setFill];
  [[NSBezierPath bezierPathWithRoundedRect:badge xRadius:5 yRadius:5] fill];
  if (messageWidth > 0)
  {
    CGFloat textHeight = [message sizeWithAttributes:attributes].height;
    [message drawInRect:NSMakeRect(NSMaxX(badge) + 6, NSMidY(pill) - textHeight / 2,
                                  messageWidth - 12, textHeight)
         withAttributes:attributes];
  }
  attributes = @{NSFontAttributeName:[NSFont boldSystemFontOfSize:[font pointSize]],
                 NSForegroundColorAttributeName:[NSColor whiteColor]};
  labelSize = [label sizeWithAttributes:attributes];
  [label drawAtPoint:NSMakePoint(NSMidX(badge) - labelSize.width / 2,
                                 NSMidY(badge) - labelSize.height / 2)
      withAttributes:attributes];
}

- (void)_drawBuildIssuesInRect:(NSRect)rect background:(BOOL)background
{
  if (!background)
  {
    if (buildIssueBadges == nil && [buildIssueLines count] > 0)
    {
      buildIssueBadges = [NSMutableDictionary new];
    }
    [buildIssueBadges removeAllObjects];
  }
  if ([buildIssueLines count] == 0)
  {
    return;
  }

  NSLayoutManager *layout = [self layoutManager];
  NSTextContainer *container = [self textContainer];
  NSString *string = [self string];
  NSPoint origin = [self textContainerOrigin];
  NSRect visible = [self visibleRect];
  NSRange visibleGlyphs = [layout glyphRangeForBoundingRect:NSOffsetRect(visible, -origin.x, -origin.y)
                                           inTextContainer:container];
  NSRange visibleChars = [layout characterRangeForGlyphRange:visibleGlyphs actualGlyphRange:NULL];

  for (NSNumber *number in buildIssueLines)
  {
    NSArray *issues = [buildIssueLines objectForKey:number];
    NSRange source = [[buildIssueRanges objectForKey:number] rangeValue];
    NSRange characters = source;
    NSRect first, last;
    CGFloat codeEdge;

    if (source.location == [string length])
    {
      if (NSMaxRange(visibleChars) != [string length] && [string length] != 0)
      {
        continue;
      }
      first = last = [layout extraLineFragmentRect];
      codeEdge = [container lineFragmentPadding];
    }
    else
    {
      NSRange glyphs, lastFragment;

      characters.length = MAX(1, characters.length);
      if (NSIntersectionRange(characters, visibleChars).length == 0)
      {
        continue;
      }
      glyphs = [layout glyphRangeForCharacterRange:characters actualCharacterRange:NULL];
      if (glyphs.length == 0)
      {
        continue;
      }
      first = [layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
      last = [layout lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphs) - 1 effectiveRange:&lastFragment];
      codeEdge = source.length == 0 ? [container lineFragmentPadding]
        : NSMaxX([layout boundingRectForGlyphRange:NSIntersectionRange(glyphs, lastFragment)
                                   inTextContainer:container]);
    }
    first = NSOffsetRect(first, origin.x, origin.y);
    last = NSOffsetRect(last, origin.x, origin.y);

    if (background)
    {
      NSRect tint = NSMakeRect(NSMinX(visible), NSMinY(first), NSWidth(visible),
                               NSMaxY(last) - NSMinY(first));
      NSColor *color = [self _colorForBuildIssue:[issues firstObject]];

      [[color colorWithAlphaComponent:0.10] setFill];
      NSRectFillUsingOperation(NSIntersectionRect(tint, rect), NSCompositingOperationSourceOver);
      continue;
    }

    for (NSDictionary *issue in [issues reverseObjectEnumerator])
    {
      NSRange underline = [[issue objectForKey:PCBuildIssueEditorRangeKey] rangeValue];

      if (underline.length > 0)
      {
        NSUInteger count = 0;
        NSRect *pieces = [layout rectArrayForCharacterRange:underline
                              withinSelectedCharacterRange:NSMakeRange(NSNotFound, 0)
                                            inTextContainer:container rectCount:&count];

        for (NSUInteger i = 0; i < count; i++)
        {
          NSRect piece = NSOffsetRect(pieces[i], origin.x, origin.y);
          if (NSIntersectsRect(piece, rect))
          {
            PCDrawBuildIssueWave(piece, [self _colorForBuildIssue:issue]);
          }
        }
      }
    }
    [self _drawBuildIssueBadgeForLine:number issues:issues fragment:last
                             codeEdge:codeEdge + origin.x visible:visible];
  }
}

- (void)_copyBuildIssue:(NSMenuItem *)item
{
  NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
  [pasteboard declareTypes:@[NSPasteboardTypeString] owner:nil];
  [pasteboard setString:[item representedObject] forType:NSPasteboardTypeString];
}

- (void)showBuildIssuesAtLineStart:(NSUInteger)start forEvent:(NSEvent *)event inView:(NSView *)view
{
  NSArray *issues = [buildIssueLines objectForKey:@(start)];
  NSMenu *menu = [[[NSMenu alloc] initWithTitle:_(@"Build Issues")] autorelease];

  for (NSDictionary *issue in issues)
  {
    NSArray *notes = [issue objectForKey:@"Notes"];

    for (NSDictionary *entry in [@[issue] arrayByAddingObjectsFromArray:notes ?: @[]])
    {
      NSString *message = [entry objectForKey:@"Message"];
      NSString *title = [NSString stringWithFormat:@"%@: %@", [entry objectForKey:@"Type"], message];
      NSMenuItem *item = [menu addItemWithTitle:title action:@selector(_copyBuildIssue:)
                                  keyEquivalent:@""];
      [item setTarget:self];
      [item setRepresentedObject:message];
      [item setToolTip:_(@"Copy message")];
    }
  }
  if ([menu numberOfItems] > 0)
  {
    [NSMenu popUpContextMenu:menu withEvent:event forView:view];
  }
}

@end
