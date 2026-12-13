/* Embedded editor for modern Cocoa XIB documents. */
#import <AppKit/AppKit.h>
#import <Protocols/CodeEditor.h>
@class PCInterfaceItem;
@class PCInterfaceDocument;
@class PCFileInspector;

@interface PCInterfaceEditor : NSObject <CodeEditor>
{
  NSString *_path, *_categoryPath;
  id _manager;
  PCInterfaceDocument *_model;  // the XIB being edited (generated for a .gorm)
  id _gorm;                 // PCGormArchive of a .gorm, which saves are written to
  NSDate *_fileDate;        // modification date of the file as loaded or saved
  NSDate *_unreadableDate;  // of a changed file that couldn't be read
  PCInterfaceItem *_rootItem;
  NSXMLElement *_selected;
  /* The views are in InterfaceEditor.xib; the inspector's forms are made
   * for the selection. */
  IBOutlet NSView *_component;
  IBOutlet NSView *_canvas;
  NSWindow *_window;
  IBOutlet NSOutlineView *_tree;
  IBOutlet NSTextField *_status;
  NSUndoManager *_undoManager;
  NSDictionary *_frameSnapshot;  // state before a drag on the canvas
  // The file inspector and inspectors for the selected interface object.
  IBOutlet NSSegmentedControl *_inspectorTabs;
  IBOutlet NSTabView *_inspectorPanes;
  PCFileInspector *_fileInspector;
  NSView *_inspectorContainer;
  NSSplitView *_interfaceSplit;
  IBOutlet NSScrollView *_identityScroll, *_attributesScroll, *_sizeScroll;
  NSMutableArray *_inspectorBindings;  // what each inspector control edits
  NSMutableSet *_inspectedAttributes;  // shown in a form, not in Other Attributes
  NSTextField *_frameFields[4];
  NSString *_inspectedIdentifier;  // keeps the panes' scroll position for it
  BOOL _showsOtherAttributes;
  IBOutlet NSTableView *_connectionTable;
  NSArray *_connectionRows, *_connectionTargets;
  IBOutlet NSPopUpButton *_connectionKindPopUp, *_connectionTargetPopUp;
  IBOutlet NSTextField *_connectionNameField;
  IBOutlet NSButton *_addConnectionButton, *_removeConnectionButton;
  NSArray *_constraintItems;
  // Library
  IBOutlet NSPopUpButton *_libraryPopUp;
  IBOutlet NSButton *_addObjectButton, *_deleteObjectButton;
  BOOL _editable, _edited, _updatingSelection;
}
- (void)selectObject:(NSXMLElement *)object;
- (NSUndoManager *)undoManager;
/* Adds the object chosen in the library next to or into the selection. */
- (void)addLibraryObject:(id)sender;
- (void)deleteObject:(id)sender;
- (void)addConnection:(id)sender;
- (void)removeConnection:(id)sender;
@end

/* The inspector (PCInterfaceInspector.m). */
@interface PCInterfaceEditor (PCInterfaceInspector)
/* Prepares the inspector of InterfaceEditor.xib once it is loaded. */
- (void)setUpInspector;
/* Shows the selection in the inspector's panes. */
- (void)updateInspector;
/* Shows the frame of the selection while it is dragged on the canvas. */
- (void)updateFrameFields;
- (void)showInspectorPane:(id)sender;
- (void)setInspectorVisible:(BOOL)visible;
@end
