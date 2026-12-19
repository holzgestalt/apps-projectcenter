/*
 Conditional compilation highlighting for GNUstep ProjectCenter.
 Distributed under the GNU General Public License, version 2 or later.
 */
#import <Foundation/Foundation.h>

/* Definitions map names to replacement strings, or NSNull for known undefined
 * names. Missing C macros may be supplied by headers. */
NSIndexSet *PCInactiveConditionalRanges(NSString *source, NSString *extension,
                                        NSDictionary *definitions, BOOL externalMacros);
BOOL PCSupportsConditionalCompilation(NSString *extension);
