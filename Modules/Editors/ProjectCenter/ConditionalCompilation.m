/*
 Conditional compilation highlighting for GNUstep ProjectCenter.
 Distributed under the GNU General Public License, version 2 or later.
 */
#import "ConditionalCompilation.h"
#include <stdlib.h>
#include <limits.h>
#include <errno.h>

typedef enum { PCFalse, PCTrue, PCUnknown } PCTruth;
typedef struct { BOOL known; long long integer; } PCValue;

static PCValue Known(long long integer) { return (PCValue){YES, integer}; }
static PCValue Unknown(void) { return (PCValue){NO, 0}; }
static PCTruth Truth(PCValue value)
{
  return value.known ? (value.integer ? PCTrue : PCFalse) : PCUnknown;
}
static PCTruth Not(PCTruth value)
{
  return value == PCUnknown ? PCUnknown : (value == PCTrue ? PCFalse : PCTrue);
}
static PCTruth And(PCTruth a, PCTruth b)
{
  if (a == PCFalse || b == PCFalse) return PCFalse;
  return a == PCTrue && b == PCTrue ? PCTrue : PCUnknown;
}
static PCValue FromTruth(PCTruth value)
{
  return value == PCUnknown ? Unknown() : Known(value == PCTrue);
}

BOOL PCSupportsConditionalCompilation(NSString *extension)
{
  return [@[@"c", @"h", @"m", @"mm", @"cc", @"cpp", @"cxx", @"hpp", @"hh", @"hxx", @"swift"]
          containsObject:[extension lowercaseString]];
}

static BOOL IsIdentifierStart(unichar c)
{
  return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

static BOOL IsIdentifierCharacter(unichar c)
{
  return IsIdentifierStart(c) || (c >= '0' && c <= '9');
}

static NSArray *Tokens(NSString *text)
{
  static NSRegularExpression *pattern = nil;
  if (!pattern)
    pattern = [[NSRegularExpression alloc]
      initWithPattern:@"[A-Za-z_][A-Za-z_0-9]*|0[xX][0-9a-fA-F]+[uUlL]*|[0-9]+[uUlL]*|&&|\\|\\||==|!=|<=|>=|<<|>>|[^\\s]"
               options:0 error:NULL];

  NSMutableArray *tokens = [NSMutableArray array];
  for (NSTextCheckingResult *match in [pattern matchesInString:text options:0 range:NSMakeRange(0, [text length])])
    [tokens addObject:[text substringWithRange:[match range]]];
  return tokens;
}

typedef struct
{
  NSArray *tokens;
  NSUInteger index;
  NSDictionary *macros;
  NSSet *uncertain;
  BOOL swift;
  BOOL externalMacros;
  NSUInteger depth;
} PCExpression;

static NSString *Peek(PCExpression *expression)
{
  return expression->index < [expression->tokens count] ? expression->tokens[expression->index] : nil;
}

static NSString *Take(PCExpression *expression)
{
  NSString *token = Peek(expression);
  if (token) expression->index++;
  return token;
}

static PCValue Defined(PCExpression *expression, NSString *name)
{
  if (![name length] || !IsIdentifierStart([name characterAtIndex:0])
      || [expression->uncertain containsObject:name]) return Unknown();
  id value = expression->macros[name];
  if (value) return Known(value != [NSNull null]);
  return expression->externalMacros ? Unknown() : Known(0);
}

static PCValue ParseExpression(PCExpression *expression, NSInteger minimumPrecedence);

static PCValue MacroValue(PCExpression *expression, NSString *name)
{
  PCValue defined = Defined(expression, name);
  if (!defined.known || !defined.integer) return defined;
  id value = expression->macros[name];
  if ([value isKindOfClass:[NSNumber class]]) return Known([value longLongValue]);
  if (![value isKindOfClass:[NSString class]] || expression->depth >= 16) return Unknown();

  NSArray *tokens = Tokens(value);
  if ([tokens count] > 256) return Unknown();
  // An unparenthesized replacement can have a different precedence in
  // its caller. Only expand simple values or parenthesized expressions.
  if ([tokens count] > 1)
  {
    NSInteger depth = 0;
    for (NSUInteger i = 0; i < [tokens count]; i++)
    {
      if ([tokens[i] isEqual:@"("]) depth++;
      else if ([tokens[i] isEqual:@")"]) depth--;
      if (depth <= 0 && i + 1 < [tokens count]) return Unknown();
    }
    if (depth != 0) return Unknown();
  }
  PCExpression replacement = {tokens, 0, expression->macros, expression->uncertain,
                              expression->swift, expression->externalMacros, expression->depth + 1};
  PCValue result = ParseExpression(&replacement, 1);
  return Peek(&replacement) ? Unknown() : result;
}

static PCValue ParseUnary(PCExpression *expression)
{
  NSString *token = Take(expression);
  if (!token) return Unknown();

  if ([token isEqual:@"("])
  {
    PCValue value = ParseExpression(expression, 1);
    return [Take(expression) isEqual:@")"] ? value : Unknown();
  }
  if ([@[@"!", @"~", @"+", @"-"] containsObject:token])
  {
    PCValue value = ParseUnary(expression);
    if (!value.known) return value;
    if ([token isEqual:@"!"]) return Known(!value.integer);
    if ([token isEqual:@"~"]) return Known(~value.integer);
    if ([token isEqual:@"-"])
    {
      long long result;
      return __builtin_sub_overflow(0LL, value.integer, &result) ? Unknown() : Known(result);
    }
    return value;
  }
  if ([@[@"true", @"false"] containsObject:token] && expression->swift)
    return Known([token isEqual:@"true"]);
  if ([token isEqual:@"defined"] && !expression->swift)
  {
    BOOL parenthesized = [Peek(expression) isEqual:@"("];
    if (parenthesized) Take(expression);
    NSString *name = Take(expression);
    PCValue value = [name length] && IsIdentifierStart([name characterAtIndex:0])
      ? Defined(expression, name) : Unknown();
    return !parenthesized || [Take(expression) isEqual:@")"] ? value : Unknown();
  }
  if (IsIdentifierStart([token characterAtIndex:0]))
  {
    if ([Peek(expression) isEqual:@"("])
    {
      // Swift platform tests are known when the destination supplies them.
      // Other functions (including __has_include and canImport) are unknown.
      NSMutableString *call = [NSMutableString stringWithString:token];
      NSInteger depth = 0;
      do
      {
        NSString *part = Take(expression);
        if (!part) return Unknown();
        [call appendString:part];
        if ([part isEqual:@"("]) depth++;
        else if ([part isEqual:@")"]) depth--;
      }
      while (depth);
      id value = expression->macros[call];
      return [value isKindOfClass:[NSNumber class]] ? Known([value boolValue]) : Unknown();
    }
    return MacroValue(expression, token);
  }

  const char *number = [token UTF8String];
  char *end;
  errno = 0;
  long long value = strtoll(number, &end, 0);
  if (end == number || errno == ERANGE) return Unknown();
  while (*end == 'u' || *end == 'U' || *end == 'l' || *end == 'L') end++;
  return *end == '\0' ? Known(value) : Unknown();
}

static NSInteger Precedence(NSString *token)
{
  static NSArray *levels = nil;
  if (!levels) levels = [@[@[@"||"], @[@"&&"], @[@"|"], @[@"^"], @[@"&"],
                           @[@"==", @"!="], @[@"<", @"<=", @">", @">="],
                           @[@"<<", @">>"], @[@"+", @"-"], @[@"*", @"/", @"%"]] retain];
  if (token)
    for (NSUInteger i = 0; i < [levels count]; i++)
      if ([levels[i] containsObject:token]) return i + 1;
  return 0;
}

static PCValue Combine(NSString *op, PCValue left, PCValue right)
{
  if ([op isEqual:@"&&"]) return FromTruth(And(Truth(left), Truth(right)));
  if ([op isEqual:@"||"]) return FromTruth(Not(And(Not(Truth(left)), Not(Truth(right)))));
  if (!left.known || !right.known) return Unknown();
  long long a = left.integer, b = right.integer, result;

  if ([op isEqual:@"=="]) return Known(a == b);
  if ([op isEqual:@"!="]) return Known(a != b);
  if ([op isEqual:@"<"]) return Known(a < b);
  if ([op isEqual:@"<="]) return Known(a <= b);
  if ([op isEqual:@">"]) return Known(a > b);
  if ([op isEqual:@">="]) return Known(a >= b);
  if ([op isEqual:@"|"]) return Known(a | b);
  if ([op isEqual:@"&"]) return Known(a & b);
  if ([op isEqual:@"^"]) return Known(a ^ b);
  if ([op isEqual:@"+"]) return __builtin_add_overflow(a, b, &result) ? Unknown() : Known(result);
  if ([op isEqual:@"-"]) return __builtin_sub_overflow(a, b, &result) ? Unknown() : Known(result);
  if ([op isEqual:@"*"]) return __builtin_mul_overflow(a, b, &result) ? Unknown() : Known(result);
  if ([op isEqual:@"/"] || [op isEqual:@"%"])
  {
    if (!b || (a == LLONG_MIN && b == -1)) return Unknown();
    return Known([op isEqual:@"/"] ? a / b : a % b);
  }
  if (a >= 0 && b >= 0 && b < 63)
  {
    if ([op isEqual:@">>"]) return Known(a >> b);
    if ([op isEqual:@"<<"] && a <= (LLONG_MAX >> b)) return Known(a << b);
  }
  return Unknown();
}

static PCValue ParseExpression(PCExpression *expression, NSInteger minimumPrecedence)
{
  PCValue left = ParseUnary(expression);
  NSInteger precedence;
  while ((precedence = Precedence(Peek(expression))) >= minimumPrecedence)
  {
    NSString *op = Take(expression);
    PCValue right = ParseExpression(expression, precedence + 1);
    left = Combine(op, left, right);
  }
  return left;
}

static PCTruth Evaluate(NSString *condition, NSString *directive, NSDictionary *macros,
                        NSSet *uncertain, BOOL swift, BOOL externalMacros)
{
  PCExpression expression = {Tokens(condition), 0, macros, uncertain, swift, externalMacros, 0};
  if ([expression.tokens count] > 256) return PCUnknown;
  PCValue value;
  if ([directive hasSuffix:@"ifdef"] || [directive hasSuffix:@"ifndef"])
  {
    NSString *name = Take(&expression);
    value = Defined(&expression, name);
    if ([directive hasSuffix:@"ifndef"] && value.known) value.integer = !value.integer;
  }
  else value = ParseExpression(&expression, 1);
  return Peek(&expression) ? PCUnknown : Truth(value);
}

/* Ignore comments and quoted literals while looking for directives. Swift
 * block comments may nest, and multiline strings can contain entire lines
 * starting with a hash. */
typedef struct
{
  NSUInteger commentDepth;
  BOOL multilineString;
  NSUInteger stringHashes;
  NSString *rawStringEnd;
} PCLexicalState;

static NSString *WithoutComments(NSString *line, PCLexicalState *state, BOOL swift)
{
  static NSCharacterSet *special = nil;
  if (!special)
    special = [[NSCharacterSet characterSetWithCharactersInString:@"/\"'"] retain];
  if (!state->commentDepth && !state->multilineString && !state->rawStringEnd
      && [line rangeOfCharacterFromSet:special].location == NSNotFound)
    return [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];

  NSMutableString *code = [NSMutableString string];
  NSUInteger length = [line length];

  for (NSUInteger i = 0; i < length; i++)
  {
    unichar c = [line characterAtIndex:i];
    unichar next = i + 1 < length ? [line characterAtIndex:i + 1] : 0;
    BOOL triple = c == '"' && next == '"' && i + 2 < length && [line characterAtIndex:i + 2] == '"';
    if (state->rawStringEnd)
    {
      NSRange end = [line rangeOfString:state->rawStringEnd options:0 range:NSMakeRange(i, length - i)];
      if (end.location == NSNotFound) break;
      state->rawStringEnd = nil;
      i = NSMaxRange(end) - 1;
      continue;
    }
    if (state->commentDepth)
    {
      if (c == '*' && next == '/') { state->commentDepth--; i++; }
      else if (swift && c == '/' && next == '*') { state->commentDepth++; i++; }
      continue;
    }
    if (state->multilineString)
    {
      if (c == '\\' && next && (!state->stringHashes || next == '#')) i++;
      else if (triple)
      {
        NSUInteger after = i + 3;
        NSUInteger hashes = 0;
        while (after + hashes < length && [line characterAtIndex:after + hashes] == '#') hashes++;
        if (hashes == state->stringHashes)
        {
          state->multilineString = NO;
          i += 2 + hashes;
        }
      }
      continue;
    }
    if (c == '/' && next == '/') break;
    if (c == '/' && next == '*')
    {
      state->commentDepth++;
      [code appendString:@" "];
      i++;
      continue;
    }
    if (swift && triple)
    {
      state->multilineString = YES;
      state->stringHashes = 0;
      while (i > state->stringHashes && [line characterAtIndex:i - state->stringHashes - 1] == '#')
        state->stringHashes++;
      [code appendString:@"\"\""];
      i += 2;
      continue;
    }
    if (!swift && c == 'R' && next == '"')
    {
      // C++ raw strings use R"delimiter(... )delimiter".
      NSUInteger start = i + 2;
      NSRange open = [line rangeOfString:@"(" options:0
                                   range:NSMakeRange(start, MIN((NSUInteger)17, length - start))];
      if (open.location != NSNotFound)
      {
        NSString *delimiter = [line substringWithRange:NSMakeRange(start, open.location - start)];
        state->rawStringEnd = [NSString stringWithFormat:@")%@\"", delimiter];
        [code appendString:@"\"\""];
        i = open.location;
        continue;
      }
    }
    if (c == '"' || c == '\'')
    {
      [code appendString:@"\"\""];
      for (i++; i < length; i++)
      {
        unichar inside = [line characterAtIndex:i];
        if (inside == '\\' && i + 1 < length) i++;
        else if (inside == c) break;
      }
    }
    else [code appendFormat:@"%C", c];
  }
  return [code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

typedef struct { PCTruth parent, remaining; BOOL sawElse; } PCConditional;

NSIndexSet *PCInactiveConditionalRanges(NSString *source, NSString *extension,
                                        NSDictionary *definitions, BOOL externalMacros)
{
  if (!PCSupportsConditionalCompilation(extension)) return [NSIndexSet indexSet];
  BOOL swift = [[extension lowercaseString] isEqual:@"swift"];
  NSMutableDictionary *macros = [NSMutableDictionary dictionaryWithDictionary:definitions ?: @{}];
  NSMutableSet *uncertain = [NSMutableSet set];
  NSMutableIndexSet *inactive = [NSMutableIndexSet indexSet];
  NSMutableData *stack = [NSMutableData data];
  PCLexicalState lexical = {0};
  PCTruth active = PCTrue;
  NSUInteger location = 0;

  while (location < [source length])
  {
    NSUInteger start = location, end, contentsEnd;
    [source getLineStart:NULL end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(start, 0)];
    NSString *line = [source substringWithRange:NSMakeRange(start, contentsEnd - start)];
    // C splices physical lines before interpreting directives or comments.
    while (!swift && [line hasSuffix:@"\\"] && end < [source length])
    {
      NSUInteger next = end;
      [source getLineStart:NULL end:&end contentsEnd:&contentsEnd forRange:NSMakeRange(next, 0)];
      line = [[line substringToIndex:[line length] - 1]
                stringByAppendingString:[source substringWithRange:NSMakeRange(next, contentsEnd - next)]];
    }
    location = end;
    BOOL inString = lexical.multilineString || lexical.rawStringEnd != nil;
    NSString *code = WithoutComments(line, &lexical, swift);
    PCTruth lineState = active;
    if (!inString && [code hasPrefix:@"#"])
    {
      code = [[code substringFromIndex:1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
      NSUInteger i = 0;
      while (i < [code length] && IsIdentifierCharacter([code characterAtIndex:i])) i++;
      NSString *directive = [code substringToIndex:i];
      NSString *value = [[code substringFromIndex:i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
      if ([@[@"if", @"ifdef", @"ifndef"] containsObject:directive])
      {
        PCTruth condition = Evaluate(value, directive, macros, uncertain, swift, externalMacros);
        PCConditional frame = {active, Not(condition), NO};
        [stack appendBytes:&frame length:sizeof(frame)];
        active = And(active, condition);
      }
      else if ([stack length] && [@[@"elif", @"elseif", @"elifdef", @"elifndef", @"else", @"endif"] containsObject:directive])
      {
        PCConditional *frame = (PCConditional *)[stack mutableBytes] + [stack length] / sizeof(PCConditional) - 1;
        lineState = frame->parent;
        if ([directive isEqual:@"endif"])
        {
          active = frame->parent;
          [stack setLength:[stack length] - sizeof(PCConditional)];
        }
        else if (!frame->sawElse)
        {
          if ([directive isEqual:@"else"])
          {
            active = And(frame->parent, frame->remaining);
            frame->sawElse = YES;
          }
          else
          {
            PCTruth condition = Evaluate(value, directive, macros, uncertain, swift, externalMacros);
            active = And(frame->parent, And(frame->remaining, condition));
            frame->remaining = And(frame->remaining, Not(condition));
          }
        }
      }
      else if (!swift && active != PCFalse)
      {
        if ([@[@"include", @"import", @"include_next"] containsObject:directive]) externalMacros = YES;
        if ([@[@"define", @"undef"] containsObject:directive])
        {
          NSUInteger nameLength = 0;
          while (nameLength < [value length] && IsIdentifierCharacter([value characterAtIndex:nameLength])) nameLength++;
          if (nameLength && IsIdentifierStart([value characterAtIndex:0]))
          {
            NSString *name = [value substringToIndex:nameLength];
            if (active == PCUnknown) [uncertain addObject:name];
            else
            {
              [uncertain removeObject:name];
              NSString *replacement = [value substringFromIndex:nameLength];
              macros[name] = [directive isEqual:@"undef"] ? (id)[NSNull null]
                : ([replacement hasPrefix:@"("] ? @"" : [replacement stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]);
            }
          }
        }
      }
    }
    if (lineState == PCFalse) [inactive addIndexesInRange:NSMakeRange(start, end - start)];
  }
  return inactive;
}
