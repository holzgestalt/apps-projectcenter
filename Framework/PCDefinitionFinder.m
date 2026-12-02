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

#import <ProjectCenter/PCDefinitionFinder.h>
#import <ProjectCenter/PCDefines.h>

NSString * const PCDefinitionFile = @"File";
NSString * const PCDefinitionRange = @"Range";
NSString * const PCDefinitionLine = @"Line";
NSString * const PCDefinitionTitle = @"Title";

static BOOL IsIdentifier(unichar c)
{
  return c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
}

static BOOL IsSpace(unichar c)
{
  return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

static NSUInteger SkipSpaces(NSString *text, NSUInteger i, NSUInteger end)
{
  while (i < end && IsSpace([text characterAtIndex:i]))
  {
    i++;
  }
  return i;
}

static NSUInteger SkipIdentifier(NSString *text, NSUInteger i, NSUInteger end)
{
  while (i < end && IsIdentifier([text characterAtIndex:i]))
  {
    i++;
  }
  return i;
}

/* After the parenthesis that opens at i. */
static NSUInteger SkipParentheses(NSString *text, NSUInteger i, NSUInteger end)
{
  NSInteger depth = 0;

  for (; i < end; i++)
  {
    unichar c = [text characterAtIndex:i];

    if (c == '(')
    {
      depth++;
    }
    else if (c == ')' && --depth == 0)
    {
      return i + 1;
    }
  }
  return end;
}

/* After the string or character literal that opens at i. */
static NSUInteger SkipLiteral(NSString *text, NSUInteger i, NSUInteger end)
{
  unichar quote = [text characterAtIndex:i];

  for (i++; i < end; i++)
  {
    unichar c = [text characterAtIndex:i];

    if (c == '\\')
    {
      i++;
    }
    else if (c == quote || c == '\n')
    {
      return i + 1;
    }
  }
  return end;
}

static NSRange WordAt(NSString *text, NSUInteger index)
{
  NSUInteger length = [text length];
  NSUInteger start, end;

  if (index > length)
  {
    index = length;
  }
  if (index < length && IsIdentifier([text characterAtIndex:index]))
  {
    start = index;
  }
  else if (index > 0 && IsIdentifier([text characterAtIndex:index - 1]))
  {
    start = index - 1;
  }
  else
  {
    return NSMakeRange(NSNotFound, 0);
  }
  while (start > 0 && IsIdentifier([text characterAtIndex:start - 1]))
  {
    start--;
  }
  end = SkipIdentifier(text, start, length);
  if ([text characterAtIndex:start] >= '0' && [text characterAtIndex:start] <= '9')
  {
    return NSMakeRange(NSNotFound, 0);
  }
  return NSMakeRange(start, end - start);
}

/* The selector of the message whose brackets open at open, if word is one of
 * its keywords. */
static NSString *SelectorOfMessage(NSString *text, NSUInteger open, NSRange word)
{
  NSUInteger      length = [text length];
  NSMutableString *selector = [NSMutableString string];
  NSInteger       depth = 0;
  BOOL            wordIsKeyword = NO;
  NSUInteger      i = open + 1;

  while (i < length)
  {
    unichar c = [text characterAtIndex:i];

    if (c == '"' || c == '\'')
    {
      i = SkipLiteral(text, i, length);
      continue;
    }
    if (c == '(' || c == '[' || c == '{')
    {
      depth++;
    }
    else if (c == ')' || c == ']' || c == '}')
    {
      if (depth == 0)
      {
        break;
      }
      depth--;
    }
    else if (depth == 0 && IsIdentifier(c) && !IsIdentifier([text characterAtIndex:i - 1]))
    {
      NSUInteger end = SkipIdentifier(text, i, length);
      NSUInteger next = SkipSpaces(text, end, length);

      if (next < length && [text characterAtIndex:next] == ':'
          && (next + 1 >= length || [text characterAtIndex:next + 1] != ':'))
      {
        [selector appendString:[text substringWithRange:NSMakeRange(i, end - i)]];
        [selector appendString:@":"];
        if (i == word.location)
        {
          wordIsKeyword = YES;
        }
      }
      i = end;
      continue;
    }
    i++;
  }
  return wordIsKeyword ? selector : nil;
}

@implementation PCDefinitionFinder

+ (NSString *)selectorOfDeclaration:(NSString *)declaration
{
  NSUInteger      length = [declaration length];
  NSMutableString *selector = [NSMutableString string];
  NSUInteger      i = SkipSpaces(declaration, 0, length);

  if (i < length && ([declaration characterAtIndex:i] == '-' || [declaration characterAtIndex:i] == '+'))
  {
    i = SkipSpaces(declaration, i + 1, length);
  }
  if (i < length && [declaration characterAtIndex:i] == '(')
  {
    i = SkipSpaces(declaration, SkipParentheses(declaration, i, length), length);
  }
  while (i < length)
  {
    NSUInteger end = SkipIdentifier(declaration, i, length);
    NSString   *keyword = [declaration substringWithRange:NSMakeRange(i, end - i)];
    NSUInteger next = SkipSpaces(declaration, end, length);

    if (next < length && [declaration characterAtIndex:next] == ':')
    {
      [selector appendString:keyword];
      [selector appendString:@":"];
      i = SkipSpaces(declaration, next + 1, length);
      if (i < length && [declaration characterAtIndex:i] == '(')
      {
        i = SkipSpaces(declaration, SkipParentheses(declaration, i, length), length);
      }
      i = SkipSpaces(declaration, SkipIdentifier(declaration, i, length), length);
      if (i < length && [declaration characterAtIndex:i] == ',')
      {
        break;  // , ... of a variadic method
      }
    }
    else
    {
      if ([selector length] == 0)
      {
        [selector appendString:keyword];
      }
      break;
    }
  }
  return [selector length] ? [NSString stringWithString:selector] : nil;
}

+ (NSString *)symbolInText:(NSString *)text atIndex:(NSUInteger)index
{
  NSUInteger length = [text length];
  NSRange    word = WordAt(text, index);
  NSString   *name;
  NSInteger  depth = 0;
  NSUInteger i, lineStart, first;

  if (word.location == NSNotFound)
  {
    return nil;
  }
  name = [text substringWithRange:word];

  /* The bracket or parenthesis the word is in. */
  for (i = word.location; i > 0;)
  {
    unichar c = [text characterAtIndex:--i];

    if (c == ')' || c == ']' || c == '}')
    {
      depth++;
    }
    else if (c == '(' || c == '[' || c == '{')
    {
      if (depth-- > 0)
      {
        continue;
      }
      if (c == '[')
      {
        NSString *selector = SelectorOfMessage(text, i, word);

        if (selector)
        {
          return selector;
        }
      }
      else if (c == '(' && i >= 9
               && [[text substringWithRange:NSMakeRange(i - 9, 9)] isEqual:@"@selector"])
      {
        NSUInteger     end = SkipParentheses(text, i, length);
        NSMutableString *selector = [NSMutableString string];
        NSUInteger     k;

        for (k = i + 1; k + 1 < end; k++)
        {
          unichar s = [text characterAtIndex:k];

          if (!IsSpace(s))
          {
            [selector appendFormat:@"%C", s];
          }
        }
        return selector;
      }
      break;
    }
    else if (c == ';' && depth == 0)
    {
      break;
    }
  }

  /* A method declaration or definition: "- (void)foo:(int)a bar:(int)b". */
  lineStart = [text lineRangeForRange:NSMakeRange(word.location, 0)].location;
  first = SkipSpaces(text, lineStart, word.location);
  if (first < word.location
      && ([text characterAtIndex:first] == '-' || [text characterAtIndex:first] == '+'))
  {
    NSInteger  parentheses = 0;
    NSUInteger end = word.location;
    NSString   *selector;
    NSUInteger next;

    for (i = first; i < word.location; i++)
    {
      unichar c = [text characterAtIndex:i];

      if (c == '(') parentheses++;
      else if (c == ')') parentheses--;
    }
    if (parentheses > 0)
    {
      return name;  // a type
    }
    while (end < length && [text characterAtIndex:end] != '{' && [text characterAtIndex:end] != ';')
    {
      end++;
    }
    selector = [self selectorOfDeclaration:[text substringWithRange:NSMakeRange(first, end - first)]];
    next = SkipSpaces(text, NSMaxRange(word), length);
    if (selector && ((next < length && [text characterAtIndex:next] == ':') || [selector isEqual:name]))
    {
      return selector;
    }
  }
  return name;
}

// ===========================================================================
// ==== Parsing files
// ===========================================================================

static NSUInteger LineOf(NSString *text, NSUInteger location)
{
  NSUInteger line = 1;
  NSUInteger i;

  for (i = 0; i < location && i < [text length]; i++)
  {
    if ([text characterAtIndex:i] == '\n')
    {
      line++;
    }
  }
  return line;
}

/* The @ keyword in front of a class name: interface or implementation. */
static NSString *KindOfClassAt(NSString *text, NSUInteger location)
{
  NSUInteger end = location, start;

  while (end > 0 && IsSpace([text characterAtIndex:end - 1]))
  {
    end--;
  }
  start = end;
  while (start > 0 && IsIdentifier([text characterAtIndex:start - 1]))
  {
    start--;
  }
  if (start > 0 && [text characterAtIndex:start - 1] == '@')
  {
    return [text substringWithRange:NSMakeRange(start, end - start)];
  }
  return @"interface";
}

static NSDictionary *Definition(NSString *name, NSString *kind, NSRange range,
                                NSRange body, NSString *text)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:
          name, @"Name",
          kind, @"Kind",
          NSStringFromRange(range), PCDefinitionRange,
          NSStringFromRange(body), @"Body",
          [NSNumber numberWithUnsignedInteger:LineOf(text, range.location)], PCDefinitionLine,
          nil];
}

/* The text with comments and the contents of string and character literals
 * replaced by spaces (newlines kept), so that scanning sees only code at
 * the same offsets. */
static NSString *CodeOnly(NSString *text)
{
  NSUInteger length = [text length];
  unichar    *chars = malloc(sizeof(unichar) * (length ? length : 1));
  NSUInteger i = 0;
  NSString   *code;

  [text getCharacters:chars range:NSMakeRange(0, length)];
  while (i < length)
  {
    unichar c = chars[i];

    if (c == '/' && i + 1 < length && chars[i + 1] == '/')
    {
      while (i < length && chars[i] != '\n')
      {
        chars[i++] = ' ';
      }
    }
    else if (c == '/' && i + 1 < length && chars[i + 1] == '*')
    {
      chars[i++] = ' ';
      chars[i++] = ' ';
      while (i < length && !(chars[i] == '*' && i + 1 < length && chars[i + 1] == '/'))
      {
        if (chars[i] != '\n') chars[i] = ' ';
        i++;
      }
      if (i < length) chars[i++] = ' ';
      if (i < length) chars[i++] = ' ';
    }
    else if (c == '"' || c == '\'')
    {
      for (i++; i < length && chars[i] != c && chars[i] != '\n'; i++)
      {
        if (chars[i] == '\\' && i + 1 < length && chars[i + 1] != '\n')
        {
          chars[i++] = ' ';
        }
        chars[i] = ' ';
      }
      i++;
    }
    else
    {
      i++;
    }
  }
  code = [NSString stringWithCharacters:chars length:length];
  free(chars);
  return code;
}

/* The @protocol definitions (not @protocol Foo; or @protocol(Foo)). The
 * parser doesn't report them. */
static NSArray *Protocols(NSString *text)
{
  NSMutableArray *protocols = [NSMutableArray array];
  NSString       *code = CodeOnly(text);
  NSUInteger     length = [text length];
  NSRange        search = NSMakeRange(0, length);
  NSRange        found;

  while ((found = [code rangeOfString:@"@protocol" options:0 range:search]).location != NSNotFound)
  {
    NSUInteger start = SkipSpaces(text, NSMaxRange(found), length);
    NSUInteger end = SkipIdentifier(text, start, length);
    NSUInteger next = SkipSpaces(text, end, length);

    search = NSMakeRange(NSMaxRange(found), length - NSMaxRange(found));
    if (end > start && (next >= length || ([text characterAtIndex:next] != ';'
                                           && [text characterAtIndex:next] != ',')))
    {
      NSRange endKeyword = [text rangeOfString:@"@end" options:0
                                         range:NSMakeRange(end, length - end)];
      NSUInteger bodyEnd = endKeyword.location == NSNotFound ? length : endKeyword.location;

      [protocols addObject:Definition([text substringWithRange:NSMakeRange(start, end - start)],
                                      @"protocol", NSMakeRange(start, end - start),
                                      NSMakeRange(end, bodyEnd - end), text)];
    }
  }
  return protocols;
}

/* "Name", or "Name(Category)" for a category; a class extension's members
 * belong to the class. */
static NSString *OwnerName(NSDictionary *class)
{
  NSString *category = [class objectForKey:@"Category"];

  return [category length] ? [NSString stringWithFormat:@"%@(%@)", [class objectForKey:@"Name"], category]
  : [class objectForKey:@"Name"];
}

/* NS_AVAILABLE, __attribute__ and the like: not a variable's name. */
static BOOL IsMacroName(NSString *name)
{
  NSCharacterSet *lower = [NSCharacterSet lowercaseLetterCharacterSet];

  return [name hasPrefix:@"__"]
  || ([name rangeOfString:@"_"].location != NSNotFound
      && [name rangeOfCharacterFromSet:lower].location == NSNotFound);
}

/* The names declared by one declaration in code (a property without its
 * attributes, or an instance variable): "NSArray<NSString *> *a, *b",
 * "void (^handler)(int)", "unsigned int flag:1". */
static NSArray *DeclaredNames(NSString *code, NSRange declaration)
{
  NSMutableArray *names = [NSMutableArray array];
  NSRange        last = NSMakeRange(NSNotFound, 0);
  NSInteger      depth = 0;
  NSUInteger     end = NSMaxRange(declaration);
  NSUInteger     i = declaration.location;
  BOOL           bitField = NO;

  while (i <= end)
  {
    unichar c = i < end ? [code characterAtIndex:i] : ',';

    if (depth == 0 && c == ',')
    {
      if (last.location != NSNotFound)
      {
        [names addObject:NSStringFromRange(last)];
      }
      last = NSMakeRange(NSNotFound, 0);
      bitField = NO;
      i++;
    }
    else if (c == '(' && i + 1 < end)
    {
      NSUInteger inner = SkipSpaces(code, i + 1, end);

      if (inner < end && ([code characterAtIndex:inner] == '^' || [code characterAtIndex:inner] == '*'))
      {
        /* A block or function pointer: the name is inside. */
        NSUInteger start = SkipSpaces(code, inner + 1, end);
        NSUInteger stop = SkipIdentifier(code, start, end);

        if (stop > start)
        {
          last = NSMakeRange(start, stop - start);
        }
        i = SkipParentheses(code, i, end);
        while (i < end && [code characterAtIndex:i] != ',')
        {
          i++;  // its parameters
        }
        continue;
      }
      depth++;
      i++;
    }
    else if (c == '(' || c == '[' || c == '<')
    {
      depth++;
      i++;
    }
    else if (c == ')' || c == ']' || c == '>')
    {
      depth--;
      i++;
    }
    else if (depth == 0 && c == ':')
    {
      bitField = YES;
      i++;
    }
    else if (depth == 0 && !bitField && IsIdentifier(c) && !(c >= '0' && c <= '9'))
    {
      NSUInteger stop = SkipIdentifier(code, i, end);
      NSUInteger next = SkipSpaces(code, stop, end);
      NSString   *word = [code substringWithRange:NSMakeRange(i, stop - i)];

      if ((i == 0 || [code characterAtIndex:i - 1] != '@')
          && !(next < end && [code characterAtIndex:next] == '(')
          && !IsMacroName(word))
      {
        last = NSMakeRange(i, stop - i);
      }
      i = stop;
    }
    else if (IsIdentifier(c))
    {
      i = SkipIdentifier(code, i, end);
    }
    else
    {
      i++;
    }
  }
  return names;
}

static NSDictionary *Variable(NSString *text, NSString *rangeString, NSString *kind, NSString *owner)
{
  NSRange             range = NSRangeFromString(rangeString);
  NSMutableDictionary *variable = [NSMutableDictionary dictionaryWithDictionary:
                                   Definition([text substringWithRange:range], kind, range,
                                              NSMakeRange(range.location, 0), text)];

  if (owner)
  {
    [variable setObject:owner forKey:@"Owner"];
  }
  return variable;
}

/* The class (or protocol) whose body holds location, as "Name" or
 * "Name(Category)". */
static NSString *OwnerAt(NSArray *classes, NSUInteger location)
{
  NSString *owner = nil;

  for (NSDictionary *class in classes)
  {
    if (NSLocationInRange(location, NSRangeFromString([class objectForKey:@"Body"])))
    {
      owner = OwnerName(class);
    }
  }
  return owner;
}

/* Instance variables (the braces after @interface or @implementation and
 * its superclass, category and protocols) and properties. */
static NSArray *Variables(NSString *text, NSArray *classes)
{
  NSString       *code = CodeOnly(text);
  NSUInteger     length = [code length];
  NSMutableArray *variables = [NSMutableArray array];
  NSRange        search = NSMakeRange(0, length);
  NSRange        found;

  for (NSDictionary *class in classes)
  {
    NSString   *kind = [class objectForKey:@"Kind"];
    NSUInteger i = NSRangeFromString([class objectForKey:PCDefinitionRange]).location;
    NSString   *owner;

    if (![kind isEqual:@"interface"] && ![kind isEqual:@"implementation"])
    {
      continue;
    }
    owner = OwnerName(class);
    while (i < length)
    {
      unichar c = [code characterAtIndex:i];

      if (IsSpace(c) || IsIdentifier(c) || c == ':')
      {
        i++;
      }
      else if (c == '(')
      {
        i = SkipParentheses(code, i, length);
      }
      else if (c == '<')
      {
        NSRange close = [code rangeOfString:@">" options:0 range:NSMakeRange(i, length - i)];

        i = close.location == NSNotFound ? length : NSMaxRange(close);
      }
      else
      {
        break;
      }
    }
    if (i < length && [code characterAtIndex:i] == '{')
    {
      NSInteger  depth = 0;
      NSUInteger start = i + 1;
      NSUInteger k;

      for (k = start; k < length; k++)
      {
        unichar c = [code characterAtIndex:k];

        if (c == '(' || c == '{') depth++;
        else if (c == ')') depth--;
        else if (c == '}' && depth-- == 0) break;
        else if (c == ';' && depth == 0)
        {
          for (NSString *name in DeclaredNames(code, NSMakeRange(start, k - start)))
          {
            [variables addObject:Variable(text, name, @"ivar", owner)];
          }
          start = k + 1;
        }
      }
    }
  }

  while ((found = [code rangeOfString:@"@property" options:0 range:search]).location != NSNotFound)
  {
    NSUInteger    start = SkipSpaces(code, NSMaxRange(found), length);
    NSRange       semicolon;

    search = NSMakeRange(NSMaxRange(found), length - NSMaxRange(found));
    if (start < length && [code characterAtIndex:start] == '(')
    {
      start = SkipParentheses(code, start, length);  // the attributes
    }
    semicolon = [code rangeOfString:@";" options:0 range:NSMakeRange(start, length - start)];
    if (semicolon.location == NSNotFound)
    {
      break;
    }
    for (NSString *name in DeclaredNames(code, NSMakeRange(start, semicolon.location - start)))
    {
      [variables addObject:Variable(text, name, @"property", OwnerAt(classes, found.location))];
    }
  }
  return variables;
}

static NSDictionary *ParseText(id<CodeParser> parser, NSString *text)
{
  NSMutableArray *classes = [NSMutableArray array];
  NSMutableArray *methods = [NSMutableArray array];

  [parser setString:text];
  for (NSDictionary *class in [parser classNames])
  {
    NSString            *raw = [class objectForKey:@"ClassName"];
    NSRange             range = NSRangeFromString([class objectForKey:@"ClassNameRange"]);
    NSRange             body = NSRangeFromString([class objectForKey:@"ClassBodyRange"]);
    NSRange             cut;
    NSString            *name, *category = nil;
    NSMutableDictionary *definition;

    if (![raw isKindOfClass:[NSString class]] || NSMaxRange(range) > [text length])
    {
      continue;
    }
    if ([raw hasPrefix:@"@"])
    {
      raw = [raw substringFromIndex:1];
    }
    cut = [raw rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@":("]];
    name = cut.location == NSNotFound ? raw : [raw substringToIndex:cut.location];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([raw rangeOfString:@"("].location != NSNotFound)
    {
      NSRange open = [raw rangeOfString:@"("];
      NSRange close = [raw rangeOfString:@")"];

      category = close.location > open.location && close.location != NSNotFound
      ? [raw substringWithRange:NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))]
      : @"";
    }
    /* The name alone, not ": NSObject <Protocol>". */
    range.length = MIN(range.length, [name length]);
    definition = [NSMutableDictionary dictionaryWithDictionary:
                  Definition(name, KindOfClassAt(text, range.location), range, body, text)];
    if (category)
    {
      [definition setObject:category forKey:@"Category"];
    }
    [classes addObject:definition];
  }
  [classes addObjectsFromArray:Protocols(text)];

  for (NSDictionary *method in [parser methodNames])
  {
    NSRange             range = NSRangeFromString([method objectForKey:@"MethodNameRange"]);
    NSRange             body = NSRangeFromString([method objectForKey:@"MethodBodyRange"]);
    NSString            *declaration, *selector, *owner = nil;
    NSMutableDictionary *definition;

    if (NSMaxRange(range) > [text length])
    {
      continue;
    }
    declaration = [text substringWithRange:range];
    selector = [PCDefinitionFinder selectorOfDeclaration:declaration];
    if (selector == nil)
    {
      continue;
    }
    owner = OwnerAt(classes, range.location);
    definition = [NSMutableDictionary dictionaryWithDictionary:
                  Definition(selector, (body.length > 1 ? @"implementation" : @"declaration"),
                             range, body, text)];
    [definition setObject:([[declaration stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]] hasPrefix:@"+"]
                           ? @"+" : @"-") forKey:@"Sign"];
    if (owner)
    {
      [definition setObject:owner forKey:@"Owner"];
    }
    [methods addObject:definition];
  }
  return [NSDictionary dictionaryWithObjectsAndKeys:classes, @"Classes", methods, @"Methods",
          Variables(text, classes), @"Variables", nil];
}

// ===========================================================================
// ==== Finding
// ===========================================================================

- (id)initWithParser:(id<CodeParser>)parser
{
  if ((self = [super init]))
  {
    _parser = [parser retain];
    _files = [[NSMutableDictionary alloc] init];
  }
  return self;
}

- (void)dealloc
{
  [_parser release];
  [_files release];
  [super dealloc];
}

- (NSDictionary *)_parsedFile:(NSString *)path text:(NSString *)text
{
  NSDictionary *parsed;
  NSDate       *date = nil;

  if (text == nil)
  {
    NSData *data;

    date = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileModificationDate];
    parsed = [_files objectForKey:path];
    if (parsed && date && [[parsed objectForKey:@"Date"] isEqual:date])
    {
      return parsed;
    }
    data = [NSData dataWithContentsOfFile:path];
    if (data == nil)
    {
      return nil;
    }
    text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (text == nil)
    {
      text = [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] autorelease];
    }
  }
  parsed = ParseText(_parser, text);
  if (date)
  {
    NSMutableDictionary *cached = [NSMutableDictionary dictionaryWithDictionary:parsed];

    [cached setObject:date forKey:@"Date"];
    [_files setObject:cached forKey:path];
  }
  return parsed;
}

static NSDictionary *Result(NSString *path, NSDictionary *definition, NSString *title)
{
  return [NSDictionary dictionaryWithObjectsAndKeys:
          path, PCDefinitionFile,
          [definition objectForKey:PCDefinitionRange], PCDefinitionRange,
          [definition objectForKey:PCDefinitionLine], PCDefinitionLine,
          title, PCDefinitionTitle,
          nil];
}

- (NSArray *)definitionsOfSymbol:(NSString *)symbol
                         inFiles:(NSArray *)paths
                           texts:(NSDictionary *)texts
{
  NSMutableArray *interfaces = [NSMutableArray array];
  NSMutableArray *classes = [NSMutableArray array];
  NSMutableArray *implementations = [NSMutableArray array];
  NSMutableArray *declarations = [NSMutableArray array];
  NSMutableArray *partial = [NSMutableArray array];
  NSMutableArray *variables = [NSMutableArray array];
  NSString       *property = nil;
  NSMutableSet   *seen = [NSMutableSet set];
  NSArray        *result;

  if ([symbol length] == 0)
  {
    return [NSArray array];
  }
  /* A property's ivar (_name) and setter (setName:). */
  if ([symbol hasPrefix:@"_"] && [symbol length] > 1)
  {
    property = [symbol substringFromIndex:1];
  }
  else if ([symbol hasPrefix:@"set"] && [symbol hasSuffix:@":"] && [symbol length] > 4
           && [[symbol componentsSeparatedByString:@":"] count] == 2)
  {
    property = [NSString stringWithFormat:@"%@%@",
                [[symbol substringWithRange:NSMakeRange(3, 1)] lowercaseString],
                [symbol substringWithRange:NSMakeRange(4, [symbol length] - 5)]];
  }
  for (NSString *path in paths)
  {
    NSString     *extension = [[path pathExtension] lowercaseString];
    NSDictionary *parsed;

    path = [path stringByStandardizingPath];
    if ([seen containsObject:path] || ![@[@"h", @"m", @"mm"] containsObject:extension])
    {
      continue;
    }
    [seen addObject:path];
    parsed = [self _parsedFile:path text:[texts objectForKey:path]];
    for (NSDictionary *class in [parsed objectForKey:@"Classes"])
    {
      NSString *category = [class objectForKey:@"Category"];
      NSString *kind = [class objectForKey:@"Kind"];
      NSString *title;

      if (![[class objectForKey:@"Name"] isEqual:symbol])
      {
        continue;
      }
      title = [NSString stringWithFormat:@"@%@ %@%@", kind, symbol,
               (category ? [NSString stringWithFormat:@" (%@)", category] : @"")];
      if (category == nil && ([kind isEqual:@"interface"] || [kind isEqual:@"protocol"]))
      {
        [interfaces addObject:Result(path, class, title)];
      }
      else
      {
        [classes addObject:Result(path, class, title)];
      }
    }
    for (NSDictionary *variable in [parsed objectForKey:@"Variables"])
    {
      NSString *name = [variable objectForKey:@"Name"];
      NSString *owner = [variable objectForKey:@"Owner"];
      BOOL     isProperty = [[variable objectForKey:@"Kind"] isEqual:@"property"];
      NSString *title;

      if (![name isEqual:symbol] && !(isProperty && [name isEqual:property]))
      {
        continue;
      }
      title = isProperty
      ? [NSString stringWithFormat:@"@property %@%@", (owner ? [owner stringByAppendingString:@"."] : @""), name]
      : [NSString stringWithFormat:@"%@%@", (owner ? [owner stringByAppendingString:@"->"] : @""), name];
      [variables addObject:Result(path, variable, title)];
    }
    for (NSDictionary *method in [parsed objectForKey:@"Methods"])
    {
      NSString *selector = [method objectForKey:@"Name"];
      NSString *owner = [method objectForKey:@"Owner"];
      NSString *title = owner
      ? [NSString stringWithFormat:@"%@[%@ %@]", [method objectForKey:@"Sign"], owner, selector]
      : [NSString stringWithFormat:@"%@%@", [method objectForKey:@"Sign"], selector];
      BOOL     implementation = [[method objectForKey:@"Kind"] isEqual:@"implementation"];

      if ([selector isEqual:symbol])
      {
        [(implementation ? implementations : declarations) addObject:Result(path, method, title)];
      }
      else if ([symbol rangeOfString:@":"].location == NSNotFound
               && [[selector componentsSeparatedByString:@":"] containsObject:symbol])
      {
        [partial addObject:Result(path, method, title)];
      }
    }
  }
  result = [[[[interfaces arrayByAddingObjectsFromArray:variables]
              arrayByAddingObjectsFromArray:classes]
             arrayByAddingObjectsFromArray:implementations]
            arrayByAddingObjectsFromArray:declarations];
  return [result count] ? result : partial;
}

@end
