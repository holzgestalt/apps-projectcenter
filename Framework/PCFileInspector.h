/* The file inspector for the project window and interface editor.
 * Distributed under the GNU General Public License, version 2 or later. */
#import <AppKit/AppKit.h>

@interface PCFileInspector : NSObject
{
  NSScrollView *scrollView;
  NSView *form;
  NSArray *filePaths;
  NSString *projectPath;
  /* One row per target for all of filePaths: {Name, Identifier, State
   * (NSControlStateValue), Editable, Detail}. */
  NSArray *targets;
  CGFloat top;
}
- (NSView *)view;
- (void)setFilePath:(NSString *)file projectPath:(NSString *)project;
/* Several files: their membership is changed together, and a target that
 * has only some of them shows the mixed state. */
- (void)setFilePaths:(NSArray *)files projectPath:(NSString *)project;
- (void)reload;
@end
