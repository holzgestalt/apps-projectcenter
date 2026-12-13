/* The file inspector for the project window and interface editor.
 * Distributed under the GNU General Public License, version 2 or later. */
#import <AppKit/AppKit.h>

@interface PCFileInspector : NSObject
{
  NSScrollView *scrollView;
  NSView *form;
  NSString *filePath;
  NSString *projectPath;
  NSArray *targets;
  CGFloat top;
}
- (NSView *)view;
- (void)setFilePath:(NSString *)file projectPath:(NSString *)project;
- (void)reload;
@end
