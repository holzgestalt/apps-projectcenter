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

#ifndef _PCDefinitionFinder_h_
#define _PCDefinitionFinder_h_

#import <Foundation/Foundation.h>
#import <Protocols/CodeParser.h>

/*
 * PCDefinitionFinder: the code editor's Jump to Definition (Foundation only).
 *
 * The symbol at a place in the text is a class name, a selector or a plain
 * word: in a message ([obj foo:a bar:b]), in @selector(...) or in a method
 * declaration, a keyword stands for the whole selector.
 *
 * Its definitions are found with ProjectCenter's Objective-C parser (a
 * CodeParser), in the files given: the classes' @interface and
 * @implementation, @protocol definitions, and the methods with that
 * selector, implementations before declarations. Each file's parse is kept
 * until the file changes. The parser doesn't find C functions, macros,
 * variables or variadic methods.
 */

/* Keys of a definition */
extern NSString * const PCDefinitionFile;   // absolute path
extern NSString * const PCDefinitionRange;  // NSString (NSStringFromRange) of the name
extern NSString * const PCDefinitionLine;   // NSNumber, from 1
extern NSString * const PCDefinitionTitle;  // e.g. "-[GSPath initWithNodes:]"

@interface PCDefinitionFinder : NSObject
{
  id<CodeParser>      _parser;
  NSMutableDictionary *_files;  // path -> {Date, Classes, Methods}
}

/* The parser must not be one that an editor uses: the finder sets its text. */
- (id)initWithParser:(id<CodeParser>)parser;

/* The class name, selector or word at index, or nil. */
+ (NSString *)symbolInText:(NSString *)text atIndex:(NSUInteger)index;

/* The selector of "- (void)foo:(int)a bar:(int)b": "foo:bar:". */
+ (NSString *)selectorOfDeclaration:(NSString *)declaration;

/* The definitions of symbol in the files at paths. texts holds the text of
 * files to use instead of the saved file (an editor's unsaved text), by path. */
- (NSArray *)definitionsOfSymbol:(NSString *)symbol
                         inFiles:(NSArray *)paths
                           texts:(NSDictionary *)texts;

@end

#endif
