#import <Foundation/Foundation.h>
#import "PCXcodeProject.h"
#import "PCDeployment.h"
#import "PCToolchain.h"
#import "PCPackageKind.h"
#import "PCXcodeTarget.h"
#import "PCGormArchive.h"
#import "PCGormXIBWriter.h"
#import "PCInterfaceDocument.h"
#import <ProjectCenter/PCDefinitionFinder.h>

static void Check(BOOL condition, NSString *message)
{
  if (!condition) { NSLog(@"FAIL: %@", message); exit(1); }
}

/* Every .gorm in the repository: read and written back unchanged, edited and
 * read again, and shown as a well-formed XIB. Tests/Gorm holds the Gorm
 * interfaces ProjectCenter had before it moved to XIBs. */
static void TestGormArchives(void)
{
  NSString              *repository = [[[NSString stringWithUTF8String:__FILE__]
                                        stringByDeletingLastPathComponent]
                                       stringByDeletingLastPathComponent];
  NSDirectoryEnumerator *files = [[NSFileManager defaultManager] enumeratorAtPath:repository];
  NSString              *file;
  NSUInteger            count = 0;

  while ((file = [files nextObject]))
  {
    NSString      *path, *error = nil;
    NSData        *data;
    PCGormArchive *archive;
    NSXMLDocument *xib;

    if (![file hasSuffix:@".gorm/objects.gorm"] || [file hasPrefix:@"build"])
    {
      continue;
    }
    path = [repository stringByAppendingPathComponent:file];
    data = [NSData dataWithContentsOfFile:path];
    archive = [PCGormArchive archiveWithData:data error:&error];
    Check(archive != nil, [NSString stringWithFormat:@"%@ reads: %@", file, error]);
    Check([[archive data] isEqualToData:data], [NSString stringWithFormat:@"%@ is written back unchanged", file]);
    xib = [PCGormXIBWriter documentForArchive:archive toolsVersion:nil warnings:NULL];
    Check([[NSXMLDocument alloc] initWithData:[xib XMLData] options:0 error:NULL] != nil,
          [NSString stringWithFormat:@"%@ gives well-formed XIB", file]);
    for (PCGormObject *object in [archive allObjects])
    {
      if ([object isKindOfClassNamed:@"NSWindow"] || [object isKindOfClassNamed:@"NSPanel"])
      {
        NSString *query = [NSString stringWithFormat:@"//window[@id='%@']",
                           [PCGormXIBWriter identifierForObject:object]];
        Check([[xib nodesForXPath:query error:NULL] count] == 1,
              [NSString stringWithFormat:@"%@: window %@ in the XIB", file, object]);
      }
    }
    count++;
  }
  Check(count >= 30, @"the .gorm files in Tests/Gorm are found");

  {
    NSString      *info = [repository stringByAppendingPathComponent:@"Tests/Gorm/English.lproj/Info.gorm/objects.gorm"];
    NSString      *error = nil;
    PCGormArchive *archive = [PCGormArchive archiveWithContentsOfFile:info error:&error];
    PCGormObject  *panel = nil, *field = nil;
    PCGormArchive *edited;
    NSData        *data;

    for (PCGormObject *object in [archive allObjects])
    {
      if ([object isKindOfClassNamed:@"NSPanel"]) panel = object;
      if (field == nil && [object isKindOfClassNamed:@"NSTextField"]) field = object;
    }
    Check([[panel stringForField:@"title"] isEqual:@"Info"], @"Info panel title");
    [panel setString:@"Über" forField:@"title"];
    [[field objectForField:@"cell"] setString:@"Edited" forField:@"contents"];
    [field setRect:NSMakeRect(1, 2, 300, 40) forField:@"frame"];
    data = [archive data];
    edited = [PCGormArchive archiveWithData:data error:&error];
    Check(edited != nil, [NSString stringWithFormat:@"edited archive reads: %@", error]);
    Check([[[edited objectWithIdentifier:[panel identifier]] stringForField:@"title"] isEqual:@"Über"],
          @"edited title (not Latin-1 safe for every character) is kept");
    Check([[[[edited objectWithIdentifier:[field identifier]] objectForField:@"cell"]
            stringForField:@"contents"] isEqual:@"Edited"], @"edited cell contents are kept");
    Check(NSEqualRects([[edited objectWithIdentifier:[field identifier]] rectForField:@"frame"],
                       NSMakeRect(1, 2, 300, 40)), @"edited frame is kept");
    Check([[edited data] isEqualToData:data], @"an edited archive is written back unchanged");
  }
}

/* The XIB editor's model: edits change only what they are about. */
static void TestInterfaceDocument(void)
{
  NSString *xib =
  @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
  @"<document type=\"com.apple.InterfaceBuilder3.Cocoa.XIB\" version=\"3.0\" toolsVersion=\"1\" targetRuntime=\"MacOSX.Cocoa\" useAutolayout=\"YES\">\n"
  @"<objects>\n"
  @"<customObject id=\"-2\" userLabel=\"File's Owner\" customClass=\"Controller\">\n"
  @"<connections><outlet property=\"label\" destination=\"lab-el-001\" id=\"out-le-t01\"/></connections>\n"
  @"</customObject>\n"
  @"<window title=\"Main\" id=\"win-do-w01\">\n"
  @"<view key=\"contentView\" id=\"con-te-nt1\">\n"
  @"<rect key=\"frame\" x=\"0.0\" y=\"0.0\" width=\"400\" height=\"300\"/>\n"
  @"<autoresizingMask key=\"autoresizingMask\"/>\n"
  @"<subviews>\n"
  @"<textField id=\"lab-el-001\">\n"
  @"<rect key=\"frame\" x=\"20\" y=\"260\" width=\"100\" height=\"16\"/>\n"
  @"<textFieldCell key=\"cell\" title=\"Name\" id=\"cel-l0-001\"><font key=\"font\" metaFont=\"system\"/></textFieldCell>\n"
  @"</textField>\n"
  @"</subviews>\n"
  @"<constraints>\n"
  @"<constraint firstItem=\"lab-el-001\" firstAttribute=\"leading\" secondItem=\"con-te-nt1\" secondAttribute=\"leading\" constant=\"20\" id=\"con-st-001\"/>\n"
  @"<constraint firstItem=\"lab-el-001\" firstAttribute=\"width\" constant=\"100\" priority=\"750\" id=\"con-st-002\"/>\n"
  @"</constraints>\n"
  @"</view>\n"
  @"</window>\n"
  @"</objects>\n"
  @"</document>\n";
  NSString            *error = nil;
  PCInterfaceDocument *doc = [PCInterfaceDocument documentWithData:[xib dataUsingEncoding:NSUTF8StringEncoding]
                                                             error:&error];
  NSXMLElement        *owner, *window, *label, *button;
  NSArray             *rows;
  BOOL                found = NO;

  Check(doc != nil, [NSString stringWithFormat:@"XIB model reads: %@", error]);
  Check([PCInterfaceDocument documentWithData:[@"<plist/>" dataUsingEncoding:NSUTF8StringEncoding] error:NULL] == nil,
        @"XIB model refuses other XML");
  owner = [doc objectWithIdentifier:@"-2"];
  window = [doc objectWithIdentifier:@"win-do-w01"];
  label = [doc objectWithIdentifier:@"lab-el-001"];
  Check([[doc nameOfObject:label] isEqual:@"Name"], @"object name from its cell title");
  Check([doc objectOfElement:(NSXMLElement *)[[[label elementsForName:@"rect"] objectAtIndex:0] self]] == label,
        @"object of an element");

  rows = [doc attributesOfObject:label];
  for (NSDictionary *row in rows)
  {
    if ([[row objectForKey:@"Label"] isEqual:@"frame.width"]) found = [[row objectForKey:@"Value"] isEqual:@"100"];
  }
  Check(found, @"attribute rows include frame.width");
  [doc setValue:@"YES" ofAttribute:@"hidden" ofElement:label];
  Check([[[label attributeForName:@"hidden"] stringValue] isEqual:@"YES"], @"attribute set");
  [doc setValue:@"" ofAttribute:@"hidden" ofElement:label];
  Check([label attributeForName:@"hidden"] == nil, @"empty value removes the attribute");
  {
    /* The inspector finds keyed children, and makes the ones a change needs. */
    NSXMLElement *cell = [doc childOfElement:label withKey:@"cell" creatingNamed:nil];
    NSXMLElement *font = [doc childOfElement:cell withKey:@"font" creatingNamed:@"font"];
    NSXMLElement *color;

    Check([[cell name] isEqual:@"textFieldCell"] && [[[font attributeForName:@"metaFont"] stringValue]
                                                     isEqual:@"system"], @"keyed children found");
    Check([doc childOfElement:cell withKey:@"textColor" creatingNamed:nil] == nil, @"missing child not made");
    color = [doc childOfElement:cell withKey:@"textColor" creatingNamed:@"color"];
    Check([[color name] isEqual:@"color"] && [color parent] == cell
          && [[[color attributeForName:@"key"] stringValue] isEqual:@"textColor"]
          && [doc childOfElement:cell withKey:@"textColor" creatingNamed:@"color"] == color,
          @"missing child made once");
    [color detach];
  }

  Check([[doc connectionsOfObject:label] count] == 1, @"incoming outlet listed");
  Check([[doc constraintsOfObject:label] count] == 2, @"constraints of the label");
  Check([[doc descriptionOfConstraint:[[doc constraintsOfObject:label] objectAtIndex:0]]
         isEqual:@"Name.leading = leading + 20"], @"constraint description");
  Check([[doc descriptionOfConstraint:[[doc constraintsOfObject:label] objectAtIndex:1]]
         isEqual:@"Name.width = 100 @750"], @"constant constraint description");
  {
    NSXMLElement *width = [[doc constraintsOfObject:label] objectAtIndex:1];
    NSData       *before = [doc data];

    Check([[doc itemsOfConstraint:[[doc constraintsOfObject:label] objectAtIndex:0]] count] == 2
          && [[doc itemsOfConstraint:width] isEqual:@[label]], @"views of constraints");
    Check([doc canRemoveObject:width], @"constraints can be removed");
    [doc removeObject:width];
    Check([[doc constraintsOfObject:label] count] == 1 && [doc objectWithIdentifier:@"lab-el-001"] != nil,
          @"removing a constraint keeps its view");
    doc = [PCInterfaceDocument documentWithData:before error:NULL];
    label = [doc objectWithIdentifier:@"lab-el-001"];
    window = [doc objectWithIdentifier:@"win-do-w01"];
    owner = [doc objectWithIdentifier:@"-2"];
  }

  button = [doc insertLibraryItem:@"Push Button" forObject:window];
  Check(button != nil && [[[button parent] name] isEqual:@"subviews"]
        && [[[button parent] parent] isEqual:[doc objectWithIdentifier:@"con-te-nt1"]],
        @"button added to the window's content view");
  Check([doc insertLibraryItem:@"Menu Item" forObject:window] == nil, @"no menu item in a window");
  Check([doc addAction:@"save" fromObject:button toObject:owner] != nil, @"action added");
  Check([[[[[doc connectionsOfObject:button] objectAtIndex:0] attributeForName:@"selector"] stringValue]
         isEqual:@"save:"], @"action selector gets its colon");
  Check([doc addOutlet:@"saveButton" fromObject:owner toObject:button] != nil, @"outlet added");
  Check([[doc connectionsOfObject:owner] count] == 3, @"owner has its outlets and the action to it");

  Check(![doc canRemoveObject:owner] && ![doc canRemoveObject:[doc objectWithIdentifier:@"con-te-nt1"]],
        @"placeholders and content views stay");
  [doc removeObject:label];
  Check([doc objectWithIdentifier:@"lab-el-001"] == nil && [doc objectWithIdentifier:@"cel-l0-001"] == nil,
        @"label and its cell removed");
  Check([[doc connectionsOfObject:owner] count] == 2, @"outlet to the label removed");
  Check([[[[doc XMLDocument] rootElement] XMLString] rangeOfString:@"con-st-00"].location == NSNotFound,
        @"constraints of the label removed");
  Check([PCInterfaceDocument documentWithData:[doc data] error:NULL] != nil, @"edited XIB reads again");
  {
    NSMutableSet *ids = [NSMutableSet set];
    NSUInteger   i;

    for (i = 0; i < 200; i++)
    {
      [ids addObject:[doc uniqueIdentifier]];
    }
    Check([ids count] > 190 && [[ids anyObject] length] == 10, @"identifiers in Xcode's form");
  }
}

/* Every XIB of ProjectCenter is written back as it was read, also after an
 * object and a connection are added and removed again. */
/* The constraint names Xcode's document outline showed for this XIB. */
static void TestConstraintNames(void)
{
  NSString *xib =
  @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
  @"<document type=\"com.apple.InterfaceBuilder3.Cocoa.XIB\" version=\"3.0\" toolsVersion=\"23504\""
  @" targetRuntime=\"MacOSX.Cocoa\" useAutolayout=\"YES\">\n"
  @"<objects>\n"
  @"<window title=\"Form\" id=\"win\">\n"
  @"<view key=\"contentView\" id=\"v\">\n"
  @"<rect key=\"frame\" x=\"0.0\" y=\"0.0\" width=\"320\" height=\"120\"/>\n"
  @"<subviews>\n"
  @"<textField id=\"n\"><rect key=\"frame\" x=\"18\" y=\"84\" width=\"104\" height=\"16\"/>\n"
  @"<constraints>\n"
  @"<constraint firstAttribute=\"width\" constant=\"100\" priority=\"750\" id=\"c1\"/>\n"
  @"<constraint firstAttribute=\"height\" relation=\"lessThanOrEqual\" constant=\"40\" id=\"c2\"/>\n"
  @"</constraints>\n"
  @"<textFieldCell key=\"cell\" title=\"Name\" id=\"nc\"/>\n"
  @"</textField>\n"
  @"<popUpButton id=\"pop\" userLabel=\"GormNSPopUpButton\"><rect key=\"frame\" x=\"110\" y=\"270\" width=\"110\" height=\"24\"/>\n"
  @"<popUpButtonCell key=\"cell\" type=\"push\" title=\"Item 1\" id=\"popc\"/>\n"
  @"</popUpButton>\n"
  @"<button id=\"ok\"><rect key=\"frame\" x=\"130\" y=\"76\" width=\"96\" height=\"32\"/>\n"
  @"<buttonCell key=\"cell\" type=\"push\" title=\"OK\" id=\"okc\"/>\n"
  @"</button>\n"
  @"<customView id=\"box\" userLabel=\"Box\"><rect key=\"frame\" x=\"20\" y=\"20\" width=\"160\" height=\"40\"/></customView>\n"
  @"</subviews>\n"
  @"<constraints>\n"
  @"<constraint firstItem=\"n\" firstAttribute=\"leading\" secondItem=\"v\" secondAttribute=\"leading\" constant=\"20\" id=\"c3\"/>\n"
  @"<constraint firstItem=\"ok\" firstAttribute=\"leading\" secondItem=\"n\" secondAttribute=\"trailing\" constant=\"8\" id=\"c4\"/>\n"
  @"<constraint firstItem=\"ok\" firstAttribute=\"centerY\" secondItem=\"n\" secondAttribute=\"centerY\" id=\"c5\"/>\n"
  @"<constraint firstItem=\"box\" firstAttribute=\"width\" secondItem=\"v\" secondAttribute=\"width\" multiplier=\"0.5\" id=\"c6\"/>\n"
  @"<constraint firstAttribute=\"bottom\" secondItem=\"box\" secondAttribute=\"bottom\" constant=\"20\" id=\"c7\"/>\n"
  @"<constraint firstItem=\"ok\" firstAttribute=\"width\" relation=\"greaterThanOrEqual\" secondItem=\"n\""
  @" secondAttribute=\"width\" priority=\"250\" constant=\"-10\" id=\"c8\"/>\n"
  @"<constraint firstItem=\"box\" firstAttribute=\"leading\" secondItem=\"v\" secondAttribute=\"leadingMargin\" id=\"c9\"/>\n"
  @"<constraint firstItem=\"box\" firstAttribute=\"top\" secondItem=\"pop\" secondAttribute=\"bottom\" constant=\"8\" symbolic=\"YES\" id=\"c10\"/>\n"
  @"<constraint firstAttribute=\"trailing\" secondItem=\"box\" secondAttribute=\"trailing\" constant=\"-2\" id=\"c11\"/>\n"
  @"</constraints>\n"
  @"</view>\n"
  @"</window>\n"
  @"</objects>\n"
  @"</document>\n";
  PCInterfaceDocument *doc = [PCInterfaceDocument documentWithData:[xib dataUsingEncoding:NSUTF8StringEncoding]
                                                             error:NULL];
  NSDictionary        *expected = [NSDictionary dictionaryWithObjectsAndKeys:
                                   @"width = 100 @750", @"c1",
                                   @"height ≤ 40", @"c2",
                                   @"Name.leading = leading + 20", @"c3",
                                   @"OK.leading = Name.trailing + 8", @"c4",
                                   @"OK.centerY = Name.centerY", @"c5",
                                   @"Box.width = 0.5 × width", @"c6",
                                   @"bottom = Box.bottom + 20", @"c7",
                                   @"OK.width ≥ Name.width - 10 @250", @"c8",
                                   @"Box.leading = leadingMargin", @"c9",
                                   @"Box.top = GormNSPopUpButton.bottom", @"c10",
                                   @"trailing = Box.trailing - 2", @"c11",
                                   nil];
  NSMutableDictionary *constraints = [NSMutableDictionary dictionary];

  Check(doc != nil, @"constraint XIB reads");
  for (NSXMLElement *object in [doc objects])
  {
    for (NSXMLElement *constraint in [doc constraintsOfObject:object])
    {
      [constraints setObject:constraint forKey:[[constraint attributeForName:@"id"] stringValue]];
    }
  }
  for (NSString *identifier in expected)
  {
    NSString *name = [doc descriptionOfConstraint:[constraints objectForKey:identifier]];

    Check([name isEqual:[expected objectForKey:identifier]],
          [NSString stringWithFormat:@"constraint %@ named as in Xcode: %@", identifier, name]);
  }
  Check([[doc nameOfObject:[doc objectWithIdentifier:@"v"]] isEqual:@"View"]
        && [[doc nameOfObject:[doc objectWithIdentifier:@"box"]] isEqual:@"Box"]
        && [[doc nameOfObject:[doc objectWithIdentifier:@"pop"]] isEqual:@"GormNSPopUpButton"],
        @"object names as in Xcode, the label before the title");

  /* The inspector's view of constraints. */
  {
    NSXMLElement *c1 = [constraints objectForKey:@"c1"], *c4 = [constraints objectForKey:@"c4"];
    NSXMLElement *c5 = [constraints objectForKey:@"c5"], *c10 = [constraints objectForKey:@"c10"];
    NSXMLElement *c11 = [constraints objectForKey:@"c11"];
    NSXMLElement *view = [doc objectWithIdentifier:@"v"], *box = [doc objectWithIdentifier:@"box"];
    NSXMLElement *name = [doc objectWithIdentifier:@"n"];

    Check([[doc kindOfConstraint:c11] isEqual:@"Horizontal Space Constraint"]
          && [[doc kindOfConstraint:c10] isEqual:@"Vertical Space Constraint"]
          && [[doc kindOfConstraint:c1] isEqual:@"Width Constraint"]
          && [[doc kindOfConstraint:c5] isEqual:@"Center Y Alignment Constraint"]
          && [[doc kindOfConstraint:[constraints objectForKey:@"c8"]] isEqual:@"Equal Widths Constraint"],
          @"constraint kinds");
    Check([doc ownerOfConstraint:c11] == view && [doc firstItemOfConstraint:c11] == view
          && [doc ownerOfConstraint:c1] == name, @"constraint owners");
    Check([[doc candidateItemsForConstraint:c11] count] == 5
          && [[doc candidateItemsForConstraint:c11] objectAtIndex:0] == view, @"constraint candidates");
    Check([[PCInterfaceDocument titleOfConstraintAttribute:@"centerX"] isEqual:@"Center X"]
          && [[PCInterfaceDocument titleOfConstraintAttribute:@"leadingMargin"] isEqual:@"Leading Margin"],
          @"attribute titles");

    [doc setFirstItem:box attribute:@"trailing" ofConstraint:c11];
    [doc setSecondItem:view attribute:@"trailing" ofConstraint:c11];
    Check([[doc descriptionOfConstraint:c11] isEqual:@"Box.trailing = trailing - 2"], @"constraint items swapped");
    [doc setFirstItem:view attribute:@"trailing" ofConstraint:c11];
    Check([c11 attributeForName:@"firstItem"] == nil, @"the owner as first item is left out");
    [doc setSecondItem:nil attribute:nil ofConstraint:c4];
    Check([c4 attributeForName:@"secondItem"] == nil && [c4 attributeForName:@"secondAttribute"] == nil,
          @"constraint without second item");
    [doc setNumber:@"12" ofAttribute:@"constant" ofConstraint:c10];
    Check([c10 attributeForName:@"symbolic"] == nil
          && [[doc descriptionOfConstraint:c10] isEqual:@"Box.top = GormNSPopUpButton.bottom + 12"],
          @"a constant replaces the standard spacing");
    [doc setValue:@"greaterThanOrEqual" ofAttribute:@"relation" ofElement:c11];
    [doc setNumber:@"250" ofAttribute:@"priority" ofConstraint:c11];
    Check([[[c11 XMLString] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
           hasPrefix:@"<constraint firstAttribute=\"trailing\" relation=\"greaterThanOrEqual\""
           @" secondItem=\"v\" secondAttribute=\"trailing\" priority=\"250\" constant=\"-2\" id=\"c11\""],
          [NSString stringWithFormat:@"constraint attributes in Xcode's order: %@", [c11 XMLString]]);
    [doc setNumber:@"1000" ofAttribute:@"priority" ofConstraint:c1];
    [doc setNumber:@"0" ofAttribute:@"constant" ofConstraint:c10];
    Check([c1 attributeForName:@"priority"] == nil && [c10 attributeForName:@"constant"] == nil,
          @"default numbers are left out");
  }
}

static void TestInterfaceDocumentRoundTrip(void)
{
  NSString              *repository = [[[NSString stringWithUTF8String:__FILE__]
                                        stringByDeletingLastPathComponent]
                                       stringByDeletingLastPathComponent];
  NSDirectoryEnumerator *files = [[NSFileManager defaultManager] enumeratorAtPath:repository];
  NSString              *file;
  NSUInteger            count = 0;

  while ((file = [files nextObject]))
  {
    NSData              *data;
    PCInterfaceDocument *doc;
    NSXMLElement        *window = nil, *button, *owner;

    if (![file hasSuffix:@".xib"] || [file hasPrefix:@"build"])
    {
      continue;
    }
    data = [NSData dataWithContentsOfFile:[repository stringByAppendingPathComponent:file]];
    doc = [PCInterfaceDocument documentWithData:data error:NULL];
    Check(doc != nil, [NSString stringWithFormat:@"%@ reads as a XIB", file]);
    Check([[doc data] isEqualToData:data], [NSString stringWithFormat:@"%@ is written back unchanged", file]);
    for (NSXMLElement *object in [doc objects])
    {
      if ([[object name] isEqual:@"window"]) { window = object; break; }
    }
    owner = [doc objectWithIdentifier:@"-2"];
    if (window && owner)
    {
      NSXMLElement *action;

      button = [doc insertLibraryItem:@"Push Button" forObject:window];
      action = [doc addAction:@"test" fromObject:button toObject:owner];
      Check(button != nil && action != nil, [NSString stringWithFormat:@"%@: button and action added", file]);
      Check([PCInterfaceDocument documentWithData:[doc data] error:NULL] != nil,
            [NSString stringWithFormat:@"%@: edited XIB reads", file]);
      [doc removeObject:button];
      Check([[doc data] isEqualToData:data],
            [NSString stringWithFormat:@"%@ is as before after adding and removing a button", file]);
    }
    count++;
  }
  Check(count >= 30, @"the .xib files of ProjectCenter are found");
}

static void Write(NSString *root, NSString *path, NSString *contents)
{
  NSString *file = [root stringByAppendingPathComponent:path];
  [[NSFileManager defaultManager] createDirectoryAtPath:[file stringByDeletingLastPathComponent]
                            withIntermediateDirectories:YES attributes:nil error:NULL];
  Check([contents writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL], path);
}

/* The GNUstep settings beside an Xcode project, which the General pane
 * edits, and the installed themes the Deployment offers. */
static void TestGNUstepSettings(void)
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString      *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString      *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSString      *file = [root stringByAppendingPathComponent:@"GNUstep/ProjectCenter.plist"];
  NSString      *error = nil;
  NSDictionary  *dict;
  NSArray       *themes;

  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP);};"
        "APP={isa=PBXNativeTarget;name=Sample;productType=\"com.apple.product-type.application\";};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  Check([[PCXcodeProject GNUstepSettingsOfProjectAtPath:bundle] count] == 0, @"no settings file");
  Check([PCXcodeProject setGNUstepSetting:@"scripts/build.sh" forKey:@"BuildScript"
                          ofProjectAtPath:[bundle stringByAppendingPathComponent:@"project.pbxproj"] error:&error],
        error);
  Check([[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL]
         isEqual:@"{\n    BuildScript = \"scripts/build.sh\";\n}\n"],
        @"settings written as an OpenStep property list, sorted and quoted");
  dict = [PCXcodeProject projectAtPath:bundle error:&error];
  Check([dict objectForKey:@"XCODE_Theme"] == nil
        && [[dict objectForKey:@"XCODE_BuildScript"] isEqual:[root stringByAppendingPathComponent:@"scripts/build.sh"]],
        @"the build script's path is resolved; the theme is not a project setting");
  /* A Mac target's platform is native: no theme for Build and Run. */
  Check([[PCXcodeProject launchArgumentsForProject:dict] count] == 0, @"Run passes no theme on the Mac");
  NSDictionary *baseEnvironment = @{@"PATH": @"/example/tools", @"GNUSTEP_APPLICATION_THEME": @"ParentTheme"};
  NSDictionary *buildEnvironment = [PCXcodeProject buildEnvironmentForProject:dict baseEnvironment:baseEnvironment];
  Check([buildEnvironment objectForKey:@"GNUSTEP_APPLICATION_THEME"] == nil
        && [[buildEnvironment objectForKey:@"PATH"] isEqual:@"/example/tools"]
        && [[baseEnvironment objectForKey:@"GNUSTEP_APPLICATION_THEME"] isEqual:@"ParentTheme"],
        @"without a theme, Build clears an inherited override without changing its base environment");
  Check([PCXcodeProject setGNUstepSetting:nil forKey:@"BuildScript" ofProjectAtPath:bundle error:&error]
        && ![fm fileExistsAtPath:[file stringByDeletingLastPathComponent]],
        @"the file, and the empty GNUstep folder, go with the last setting");
  Write(root, @"GNUstep/ProjectCenter.plist", @"{ broken");
  Check(![PCXcodeProject setGNUstepSetting:@"X" forKey:@"BuildScript" ofProjectAtPath:bundle error:&error]
        && [error length]
        && [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] isEqual:@"{ broken"],
        @"an unreadable file is not overwritten");

  Write(root, @"Local/Themes/GTK4Native.theme/Resources/Info-gnustep.plist", @"{}");
  Write(root, @"User/Themes/Neos.theme/Resources/Info-gnustep.plist", @"{}");
  Write(root, @"User/Themes/GTK4Native.theme/Resources/Info-gnustep.plist", @"{}");
  Write(root, @"User/Themes/notes.txt", @"not a theme");
  themes = [PCXcodeProject themesInLibraries:@[[root stringByAppendingPathComponent:@"User"],
                                                [root stringByAppendingPathComponent:@"Local"],
                                                [root stringByAppendingPathComponent:@"Missing"]]];
  Check([themes isEqual:(@[@"GTK4Native", @"Neos"])],
        [NSString stringWithFormat:@"themes of every Library folder, once each: %@", themes]);
  [fm removeItemAtPath:root error:NULL];
}

/* A project inside the open one (a framework's or a plug-in's): the
 * navigator shows its own groups under it, and its files are the open
 * project's to edit. */
static void TestNestedProjects(void)
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString      *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString      *error = nil;
  NSDictionary  *dict, *nested = nil, *sources = nil;

  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP);};"
        "APP={isa=PBXNativeTarget;name=Sample;productType=\"com.apple.product-type.application\";};"
        "ROOT={isa=PBXGroup;children=(MAIN,KIT,SELF);sourceTree=\"<group>\";};"
        "MAIN={isa=PBXFileReference;path=main.m;sourceTree=\"<group>\";};"
        "KIT={isa=PBXFileReference;lastKnownFileType=\"wrapper.pb-project\";name=Kit.xcodeproj;"
        "path=Frameworks/Kit/Kit.xcodeproj;sourceTree=\"<group>\";};"
        "SELF={isa=PBXFileReference;path=Sample.xcodeproj;sourceTree=\"<group>\";};};}");
  Write(root, @"main.m", @"");
  /* The same identifiers as the outer project's, as they are its own. */
  Write(root, @"Frameworks/Kit/Kit.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=();};"
        "ROOT={isa=PBXGroup;children=(SRC,PRODUCTS,OUTER);sourceTree=\"<group>\";};"
        "SRC={isa=PBXGroup;name=Sources;path=Source;children=(MAIN,HEAD);sourceTree=\"<group>\";};"
        "MAIN={isa=PBXFileReference;path=Kit.m;sourceTree=\"<group>\";};"
        "HEAD={isa=PBXFileReference;path=Kit.h;sourceTree=\"<group>\";};"
        "PRODUCTS={isa=PBXGroup;name=Products;children=(LIB);sourceTree=\"<group>\";};"
        "LIB={isa=PBXFileReference;path=Kit.framework;sourceTree=BUILT_PRODUCTS_DIR;};"
        "OUTER={isa=PBXFileReference;path=../../Sample.xcodeproj;sourceTree=\"<group>\";};};}");
  Write(root, @"Frameworks/Kit/Source/Kit.m", @"");
  Write(root, @"Frameworks/Kit/Source/Kit.h", @"");
  dict = [PCXcodeProject projectAtPath:[root stringByAppendingPathComponent:@"Sample.xcodeproj"] error:&error];
  Check(dict != nil, error);
  for (NSDictionary *node in [dict objectForKey:@"XCODE_GROUPS"])
    if ([[node objectForKey:@"Name"] isEqual:@"Kit"]) nested = node;
  for (NSDictionary *node in [nested objectForKey:@"Children"])
    if ([[node objectForKey:@"Name"] isEqual:@"Sources"]) sources = node;
  Check([nested objectForKey:@"Children"] && [[nested objectForKey:@"Children"] count] == 2,
        [NSString stringWithFormat:@"the nested project's groups, without its products: %@",
         [dict objectForKey:@"XCODE_GROUPS"]]);
  Check([[[sources objectForKey:@"Children"] valueForKey:@"File"]
         isEqual:(@[@"Frameworks/Kit/Source/Kit.m", @"Frameworks/Kit/Source/Kit.h"])],
        [NSString stringWithFormat:@"its files in Xcode's order, relative to the open project: %@", sources]);
  Check([[dict objectForKey:@"CLASS_FILES"] isEqual:(@[@"Frameworks/Kit/Source/Kit.m", @"main.m"])]
        && [[dict objectForKey:@"HEADER_FILES"] isEqual:(@[@"Frameworks/Kit/Source/Kit.h"])],
        [NSString stringWithFormat:@"its files are the project's, though their identifiers are the same: %@ %@",
         [dict objectForKey:@"CLASS_FILES"], [dict objectForKey:@"HEADER_FILES"]]);
  Check(![[dict objectForKey:@"OTHER_RESOURCES"] containsObject:@"Frameworks/Kit/Kit.xcodeproj"],
        @"the nested project is a group, not a file");
  [fm removeItemAtPath:root error:NULL];
}

/* "My Mac (GNUstep)": finding GNUstep and the environment of GNUstep.sh. */
static void TestGNUstepOnMac(void)
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString      *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString      *makefiles = [root stringByAppendingPathComponent:@"GNUstep/Makefiles"];
  NSString      *tools = [root stringByAppendingPathComponent:@"Tools"];
  NSString      *missing = [root stringByAppendingPathComponent:@"Missing"];
  NSDictionary  *environment;

  Write(root, @"GNUstep/Makefiles/GNUstep.sh",
        [NSString stringWithFormat:@"GNUSTEP_MAKEFILES='%@'\nexport GNUSTEP_MAKEFILES\n"
         @"PC_TEST_LINES='first\nsecond'\nexport PC_TEST_LINES\necho noise\n", makefiles]);
  Write(root, @"Tools/gnustep-config", [NSString stringWithFormat:
        @"#!/bin/sh\n[ \"$1\" = --variable=GNUSTEP_MAKEFILES ] && echo '%@'\n", makefiles]);
  [fm setAttributes:@{NSFilePosixPermissions: @0755}
       ofItemAtPath:[tools stringByAppendingPathComponent:@"gnustep-config"] error:NULL];

  Check([[PCXcodeProject GNUstepMakefilesWithEnvironment:@{@"GNUSTEP_MAKEFILES": makefiles}
                                             toolFolders:@[] makefileFolders:@[]] isEqual:makefiles],
        @"GNUSTEP_MAKEFILES of the environment");
  Check([[PCXcodeProject GNUstepMakefilesWithEnvironment:@{@"PATH": [NSString stringWithFormat:@"%@:%@", missing, tools]}
                                             toolFolders:@[] makefileFolders:@[]] isEqual:makefiles],
        @"gnustep-config on the PATH");
  Check([[PCXcodeProject GNUstepMakefilesWithEnvironment:@{@"GNUSTEP_MAKEFILES": missing}
                                             toolFolders:@[missing, tools] makefileFolders:@[]] isEqual:makefiles],
        @"gnustep-config in the usual tool folders, past a wrong GNUSTEP_MAKEFILES");
  Check([[PCXcodeProject GNUstepMakefilesWithEnvironment:@{} toolFolders:@[]
                                         makefileFolders:@[missing, makefiles]] isEqual:makefiles],
        @"a usual makefile folder");
  Check([PCXcodeProject GNUstepMakefilesWithEnvironment:@{} toolFolders:@[missing]
                                         makefileFolders:@[missing]] == nil, @"no GNUstep");

  environment = [PCXcodeProject GNUstepEnvironmentForMakefiles:makefiles];
  Check([[environment objectForKey:@"GNUSTEP_MAKEFILES"] isEqual:makefiles]
        && [[environment objectForKey:@"PC_TEST_LINES"] isEqual:@"first\nsecond"]
        && [environment objectForKey:@"HOME"] != nil,
        [NSString stringWithFormat:@"the environment GNUstep.sh sets up: %@", environment]);
  Check([PCXcodeProject GNUstepEnvironmentForMakefiles:missing] == nil, @"no environment without GNUstep.sh");

  /* The GNUstep chosen in the preferences: a prefix of any layout, the
   * folder of GNUstep.sh or GNUstep.sh itself. */
  {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString       *fhs = [root stringByAppendingPathComponent:@"fhs"];
    NSString       *fhsMakefiles = [[fhs stringByAppendingPathComponent:@"share/GNUstep/Makefiles"]
                                    stringByStandardizingPath];
    NSString       *layout = [root stringByAppendingPathComponent:@"gnustep"];
    NSString       *layoutMakefiles = [[layout stringByAppendingPathComponent:@"System/Library/Makefiles"]
                                       stringByStandardizingPath];

    Write(root, @"fhs/share/GNUstep/Makefiles/GNUstep.sh", @"true\n");
    Write(root, @"gnustep/System/Library/Makefiles/GNUstep.sh", @"true\n");
    Check([[PCXcodeProject GNUstepMakefilesInFolder:fhs] isEqual:fhsMakefiles]
          && [[PCXcodeProject GNUstepMakefilesInFolder:layout] isEqual:layoutMakefiles],
          @"the Makefiles folder of an fhs or gnustep prefix");
    Check([[PCXcodeProject GNUstepMakefilesInFolder:fhsMakefiles] isEqual:fhsMakefiles]
          && [[PCXcodeProject GNUstepMakefilesInFolder:[fhsMakefiles stringByAppendingPathComponent:@"GNUstep.sh"]]
              isEqual:fhsMakefiles]
          && [[PCXcodeProject GNUstepMakefilesInFolder:[NSString stringWithFormat:@"  %@/ ", fhs]]
              isEqual:fhsMakefiles],
          @"the folder of GNUstep.sh, GNUstep.sh itself, and spaces around");
    Check([PCXcodeProject GNUstepMakefilesInFolder:missing] == nil
          && [PCXcodeProject GNUstepMakefilesInFolder:@""] == nil
          && [PCXcodeProject GNUstepMakefilesInFolder:nil] == nil, @"no GNUstep.sh in a folder");

    [defaults setObject:layout forKey:PCGNUstepDefault];
    Check([[PCXcodeProject chosenGNUstep] isEqual:layout]
          && [[PCXcodeProject GNUstepMakefiles] isEqual:layoutMakefiles], @"the chosen GNUstep is used");
    [defaults setObject:missing forKey:PCGNUstepDefault];
    Check([PCXcodeProject GNUstepMakefiles] == nil && [PCXcodeProject GNUstepEnvironment] == nil,
          @"a chosen folder without GNUstep.sh is no GNUstep, not another one");
    [defaults setObject:@" " forKey:PCGNUstepDefault];
    Check([PCXcodeProject chosenGNUstep] == nil
          && ([PCXcodeProject GNUstepMakefiles] == [PCXcodeProject foundGNUstepMakefiles]),
          @"an empty choice finds GNUstep");
    [defaults removeObjectForKey:PCGNUstepDefault];
  }
#ifndef GNUSTEP
  Check(![PCXcodeProject buildsWithGNUstepForProject:@{@"PROJECT_NAME": @"Plain"}],
        @"a ProjectCenter project on macOS has no destination");
#endif
  [fm removeItemAtPath:root error:NULL];
}

/* The exit status of a shell command. */
static int Shell(NSString *command)
{
  NSTask *task = [[[NSTask alloc] init] autorelease];

  [task setLaunchPath:@"/bin/sh"];
  [task setArguments:@[@"-c", command]];
  [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
  [task launch];
  [task waitUntilExit];
  return [task terminationStatus];
}

/* A deployment for the tests: its settings, and Name, Architecture and
 * Target. */
static PCDeployment *Deploy(PCPackageFormat format, NSDictionary *values)
{
  NSMutableDictionary *settings = [NSMutableDictionary dictionaryWithDictionary:values];
  PCDeployment        *deployment;

  [settings removeObjectsForKeys:@[@"Name", @"Architecture", @"Target"]];
  deployment = [PCDeployment deploymentWithFormat:format values:settings];
  [deployment setName:[values objectForKey:@"Name"]];
  [deployment setArchitecture:[values objectForKey:@"Architecture"]];
  [deployment setTargetName:[values objectForKey:@"Target"]];
  return deployment;
}

/* Deployment: the platforms in GNUstep/ProjectCenter.plist, their defaults,
 * and the Archive scripts, run with a stand-in toolchain. */
static void TestDeployment(void)
{
  NSFileManager       *fm = [NSFileManager defaultManager];
  NSString            *root = [[NSTemporaryDirectory() stringByAppendingPathComponent:
                                [[NSProcessInfo processInfo] globallyUniqueString]] stringByResolvingSymlinksInPath];
  NSString            *bundle, *error = nil, *text, *script, *folder;
  NSDictionary        *projectDict, *scripts, *overview;
  PCXcodeTarget       *macTarget, *linuxTarget;
  PCDeployment        *debian, *container, *tarball, *windows, *boxed;
  NSMutableDictionary *compiled;
  NSArray             *list;
  NSString            *repository = [[[NSString stringWithUTF8String:__FILE__]
                                      stringByDeletingLastPathComponent]
                                     stringByDeletingLastPathComponent];
  NSString            *standIn;

  /* ProjectCenter's compiler and image, which the tool has no bundle for. */
  setenv("PROJECTCENTER_RESOURCES",
         [[repository stringByAppendingPathComponent:@"Framework/Resources"] fileSystemRepresentation], 1);
  [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
  root = [root stringByResolvingSymlinksInPath];
  /* No cross toolchains of this computer's (~/gnustep-toolchains). */
  setenv("PROJECTCENTER_TOOLCHAINS", [[root stringByAppendingPathComponent:@"Toolchains"] fileSystemRepresentation], 1);
  bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP, LNX);buildConfigurationList=PL;};"
        "PL={isa=XCConfigurationList;buildConfigurations=(PR);};"
        "PR={isa=XCBuildConfiguration;name=Release;buildSettings={MARKETING_VERSION=\"2.1\";};};"
        "APP={isa=PBXNativeTarget;name=Sample;productName=Sample;buildConfigurationList=TL;"
        "productType=\"com.apple.product-type.application\";};"
        "TL={isa=XCConfigurationList;buildConfigurations=(TR);};"
        "TR={isa=XCBuildConfiguration;name=Release;buildSettings={\n\t\t\t\tPRODUCT_NAME = \"$(TARGET_NAME) App\";\n\t\t\t};};"
        "LNX={isa=PBXNativeTarget;name=\"Sample Linux\";productName=Sample;buildConfigurationList=LL;"
        "productType=\"com.apple.product-type.application\";};"
        "LL={isa=XCConfigurationList;buildConfigurations=(LD, LR);};"
        "LD={isa=XCBuildConfiguration;name=Debug;buildSettings={\n\t\t\t\tPRODUCT_NAME = Sample;\n\t\t\t\tSDKROOT = gnustep;\n\t\t\t};};"
        "LR={isa=XCBuildConfiguration;name=Release;buildSettings={\n\t\t\t\tPRODUCT_NAME = Sample;\n\t\t\t\tSDKROOT = gnustep;\n\t\t\t};};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  /* A build script that makes the bundle where GNUSTEP_BUILD_DIR says. */
  Write(root, @"build.sh", @"for argument; do case \"$argument\" in GNUSTEP_BUILD_DIR=*) dir=${argument#*=};; esac; done\n"
        "mkdir -p \"$dir/Sample.app\" && echo binary > \"$dir/Sample.app/Sample\" && echo exe > \"$dir/Sample.app/Sample.exe\"\n");
  /* The stand-in toolchain's GNUstep, which Include GNUstep copies. */
  Write(root, @"Toolchain/GNUstep.sh", [NSString stringWithFormat:@"PC_TOOLCHAIN=yes\nPATH='%@/Toolchain/bin':\"$PATH\"\n",
                                        root]);
  Write(root, @"Toolchain/bin/gnustep-config", [NSString stringWithFormat:@"#!/bin/sh\n"
        "case \"$1\" in\n"
        "  --variable=GNUSTEP_*_LIBRARIES) echo '%@/GS/lib' ;;\n"
        "  --variable=GNUSTEP_*_LIBRARY) echo '%@/GS/lib/GNUstep' ;;\n"
        "  --variable=GNUSTEP_*_TOOLS) echo '%@/GS/bin' ;;\n"
        "esac\n", root, root, root]);
  Shell([NSString stringWithFormat:@"chmod 755 '%@/Toolchain/bin/gnustep-config'", root]);
  Write(root, @"GS/lib/libgnustep-base.so.1.31", @"base\n");
  Write(root, @"GS/lib/libgnustep-theme-GTK4Native.a", @"theme\n");
  Write(root, @"GS/lib/GNUstep/Bundles/libgnustep-back-032.bundle/libgnustep-back-032.so", @"back\n");
  Write(root, @"GS/lib/GNUstep/ThemeSDK/GTK4Native/Theme.h", @"header\n");
  Write(root, @"GS/bin/gpbs", @"gpbs\n");
  Write(root, @"GS/bin/gnustep-tests", @"tests\n");
  Write(root, @"GNUstep/ProjectCenter.plist", @"{BuildScript=build.sh;}");
  projectDict = [PCXcodeProject projectAtPath:bundle error:&error];
  Check(projectDict != nil, error);

  /* Targets: SDKROOT = gnustep makes the GNUstep (Linux) target. */
  overview = [PCXcodeProject overviewOfProjectAtPath:bundle error:&error];
  macTarget = [[PCXcodeTarget targetsOfOverview:overview] objectAtIndex:0];
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:overview];
  Check([[macTarget SDK] isEqual:PCTargetSDKMacOS]
        && [[linuxTarget name] isEqual:@"Sample Linux"], @"a Mac and a Linux target");
  for (NSDictionary *scheme in [PCXcodeProject schemesOfProjectAtPath:bundle])
    Check([[scheme objectForKey:@"AllowsCrossToolchain"] boolValue],
          [NSString stringWithFormat:@"Mac and Linux schemes can be cross compiled: %@", scheme]);
  /* The scheme cache compares file dates to the second. */
  [NSThread sleepForTimeInterval:1.1];
  Check([macTarget setBuildSetting:@"SDKROOT" to:@"iphoneos" ofProjectAtPath:bundle error:&error], error);
  for (NSDictionary *scheme in [PCXcodeProject schemesOfProjectAtPath:bundle])
    if ([[scheme objectForKey:@"Targets"] containsObject:[macTarget name]])
      Check(![[scheme objectForKey:@"AllowsCrossToolchain"] boolValue], @"an iOS scheme is not cross compiled");
  Check([macTarget setBuildSetting:@"SDKROOT" to:nil ofProjectAtPath:bundle error:&error], error);
  list = [PCDeployment deploymentsOfProjectAtPath:bundle];
  Check([list count] == 1 && [[[list objectAtIndex:0] format] isEqual:PCPackageFormatMacApp]
        && [[[list objectAtIndex:0] name] isEqual:@"macOS"],
        [NSString stringWithFormat:@"a Mac application target archives for macOS, no distribution yet: %@", list]);

  Check([[[PCDeploymentProduct productOfProject:projectDict] version] isEqual:@"2.1"]
        && [[[PCDeploymentProduct productOfProject:projectDict] productName] isEqual:@"Sample App"],
        [NSString stringWithFormat:@"the product's name and version: %@", [PCDeploymentProduct productOfProject:projectDict]]);
  Check([PCDeploymentProduct productOfProject:projectDict] == [PCDeploymentProduct productOfProject:projectDict],
        @"the product is read once");
  Check([PCXcodeProject setBuildSetting:@"MARKETING_VERSION" to:@"2.2" inConfigurations:@[@"PR"]
                        ofProjectAtPath:bundle error:&error]
        && [[[PCDeploymentProduct productOfProject:projectDict] version] isEqual:@"2.2"]
        && [PCXcodeProject setBuildSetting:@"MARKETING_VERSION" to:@"2.1" inConfigurations:@[@"PR"]
                           ofProjectAtPath:bundle error:&error]
        && [[[PCDeploymentProduct productOfProject:projectDict] version] isEqual:@"2.1"],
        @"and read again when the project changes");
  Check([[[PCPackageKind kindWithFormat:PCPackageFormatDebian] settings] indexOfObject:PCDeploymentSettingPackageFormat] == 0
        && [[[PCPackageKind kindWithFormat:PCPackageFormatDebian] settings] indexOfObject:PCDeploymentSettingArchitectures] == 1
        && [[[PCPackageKind kindWithFormat:PCPackageFormatMacApp] settings] isEqual:@[PCDeploymentSettingArchitectures]],
        @"a distribution's form starts with it and the architectures; macOS has only those");
  Check([[[PCPackageKind kindWithFormat:PCPackageFormatDebian] buildSettingForSetting:PCDeploymentSettingPackageName] isEqual:@"GNUSTEP_DEBIAN_PACKAGE_NAME"]
        && [[[PCPackageKind kindWithFormat:PCPackageFormatRPM] buildSettingForSetting:PCDeploymentSettingAutomaticDependencies]
            isEqual:@"GNUSTEP_RPM_AUTOMATIC_DEPENDENCIES"]
        && [[[PCPackageKind kindWithFormat:PCPackageFormatTarball] buildSettingForSetting:PCDeploymentSettingFileName] isEqual:@"GNUSTEP_TARBALL_FILE_NAME"]
        && [[[PCPackageKind kindWithFormat:PCPackageFormatMacApp] buildSettingForSetting:PCDeploymentSettingArchitectures] isEqual:@"ARCHS"]
        && [[PCPackageKind kindWithFormat:PCPackageFormatDebian] buildSettingForSetting:PCDeploymentSettingScheme] == nil
        && [[PCPackageKind kindWithFormat:PCPackageFormatRPM] buildSettingForSetting:@"Target"] == nil
        && [[PCPackageKind kindWithFormat:PCPackageFormatRPM] buildSettingForSetting:PCDeploymentSettingMaintainer] == nil,
        @"the build setting of each setting");
  {
    PCDeployment *own = Deploy(PCPackageFormatDebian, @{PCDeploymentSettingArchitectures: @"x86_64", PCDeploymentSettingConfiguration: @"Beta",
                          PCDeploymentSettingMaintainer: @"Me", PCDeploymentSettingBuild: PCBuildMethodContainer});
    PCDeployment *rpm = [own deploymentChangedToFormat:PCPackageFormatRPM];

    Check([[rpm ownValueForSetting:PCDeploymentSettingConfiguration] isEqual:@"Beta"]
          && [[rpm buildMethodForProject:nil] isEqual:PCBuildMethodContainer]
          && [[rpm ownValueForSetting:PCDeploymentSettingArchitectures] isEqual:@"x86_64"]
          && [rpm ownValueForSetting:PCDeploymentSettingMaintainer] == nil,
          [NSString stringWithFormat:@"Debian made RPM keeps the shared settings: %@", rpm]);
    Check([own deploymentChangedToFormat:@"Nothing"] == nil
          && [own deploymentChangedToFormat:PCPackageFormatDebian] == own, @"an unknown or unchanged kind");
  }

  /* Distributions, written as build settings of the Linux target. */
  Check([PCDeployment addPackageFormat:PCPackageFormatDebian toTarget:linuxTarget projectAtPath:bundle error:&error]
        && [PCDeployment addPackageFormat:PCPackageFormatRPM toTarget:linuxTarget projectAtPath:bundle error:&error], error);
  Check(![PCDeployment addPackageFormat:PCPackageFormatMacApp toTarget:linuxTarget projectAtPath:bundle error:&error],
        @"only Linux distributions in a Linux target");
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  debian = [[PCDeployment deploymentsOfTarget:linuxTarget] objectAtIndex:0];
  Check([PCDeployment setValue:@"Me <me@example.com>" forSetting:PCDeploymentSettingMaintainer ofDeployment:debian target:linuxTarget projectAtPath:bundle error:&error]
        && [PCDeployment setValue:@"x86_64 aarch64" forSetting:PCDeploymentSettingArchitectures ofDeployment:debian target:linuxTarget projectAtPath:bundle error:&error]
        && [PCDeployment setValue:@"Beta" forSetting:PCDeploymentSettingConfiguration ofDeployment:[[PCDeployment deploymentsOfTarget:linuxTarget] objectAtIndex:1] target:linuxTarget projectAtPath:bundle error:&error], error);
  text = [NSString stringWithContentsOfFile:[bundle stringByAppendingPathComponent:@"project.pbxproj"]
                                   encoding:NSUTF8StringEncoding error:NULL];
  Check([[text componentsSeparatedByString:@"GNUSTEP_DEBIAN_MAINTAINER = \"Me <me@example.com>\";"] count] == 3
        && [[text componentsSeparatedByString:@"GNUSTEP_DISTRIBUTIONS = \"Debian RPM\";"] count] == 3
        && [[text componentsSeparatedByString:@"ARCHS = \"x86_64 aarch64\";"] count] == 3,
        [NSString stringWithFormat:@"written into both configurations of the Linux target: %@", text]);
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  list = [PCDeployment deploymentsOfTarget:linuxTarget];
  Check([[list valueForKey:@"format"] isEqual:(@[PCPackageFormatDebian, PCPackageFormatRPM])]
        && [[[list objectAtIndex:0] ownValueForSetting:PCDeploymentSettingMaintainer] isEqual:@"Me <me@example.com>"]
        && [[[list objectAtIndex:1] ownValueForSetting:PCDeploymentSettingConfiguration] isEqual:@"Beta"]
        && [[[list objectAtIndex:1] ownValueForSetting:PCDeploymentSettingArchitectures] isEqual:@"x86_64 aarch64"],
        [NSString stringWithFormat:@"read back from the target: %@", list]);

  /* Each GNUstep platform has its own theme; a native Build and Run take
   * the one of this system's platform. */
  Check([[PCPackageKind kindWithFormat:PCPackageFormatDebian] hasSetting:PCDeploymentSettingTheme]
        && ![[PCPackageKind kindWithFormat:PCPackageFormatMacApp] hasSetting:PCDeploymentSettingTheme],
        @"GNUstep platforms have a Theme, macOS (native UI) none");
  Check([PCDeployment setValue:@"GTK4Native" forSetting:PCDeploymentSettingTheme ofDeployment:[list objectAtIndex:0] target:linuxTarget projectAtPath:bundle error:&error], error);
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  Check([[linuxTarget buildSetting:@"GNUSTEP_DEBIAN_THEME"] isEqual:@"GTK4Native"]
        && [linuxTarget buildSetting:@"GNUSTEP_RPM_THEME"] == nil,
        @"the theme is a setting of the Debian platform only");
  Check([[[PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatDebian]] ownValueForSetting:PCDeploymentSettingTheme] isEqual:@"GTK4Native"]
        && [[[PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatRPM]] format] isEqual:PCPackageFormatRPM]
        && [[[PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatRPM]] valueForSetting:PCDeploymentSettingTheme project:projectDict] isEqual:@""]
        && [PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatTarball]] == nil
        && [PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatMacApp]] == nil,
        @"a native build on Debian takes Debian's theme, on Fedora RPM's (none); other systems have none");
  Check([[[PCPackageKind hostKind] format] isEqual:PCPackageFormatMacApp]
        && [PCDeployment nativeDeploymentOfTarget:linuxTarget] == nil
        && [[[PCDeployment nativeDeploymentOfTarget:macTarget] format] isEqual:PCPackageFormatMacApp],
        @"on the Mac, the Mac target's platform, native, is this computer's");
  list = [PCDeployment deploymentsOfProjectAtPath:bundle];
  Check([[list valueForKey:@"name"] isEqual:(@[@"macOS", @"Debian / Ubuntu (amd64)", @"Debian / Ubuntu (arm64)",
                                              @"Fedora / openSUSE (x86_64)", @"Fedora / openSUSE (aarch64)"])]
        && [[(PCDeployment *)[list objectAtIndex:2] architecture] isEqual:@"arm64"],
        [NSString stringWithFormat:@"Archive: each distribution once per architecture, in its words: %@",
         [list valueForKey:@"name"]]);

	Write(root, @"Sample.xcodeproj/xcshareddata/xcschemes/Linux Archive.xcscheme", @"<Scheme><BuildAction><BuildActionEntries>"
		"<BuildActionEntry buildForRunning=\"YES\" buildForArchiving=\"NO\"><BuildableReference BlueprintName=\"Sample\"/></BuildActionEntry>"
		"<BuildActionEntry buildForRunning=\"NO\" buildForArchiving=\"YES\"><BuildableReference BlueprintName=\"Sample Linux\"/></BuildActionEntry>"
		"</BuildActionEntries></BuildAction></Scheme>");
	NSDictionary *linuxScheme = [[[PCXcodeProject schemesOfProjectAtPath:bundle] filteredArrayUsingPredicate:
		[NSPredicate predicateWithFormat:@"Name == %@", @"Linux Archive"]] firstObject];
	NSArray *linuxArchives = [PCDeployment deploymentsForProject:projectDict scheme:linuxScheme];
	Check([linuxArchives isEqual:[list subarrayWithRange:NSMakeRange(1, 4)]],
		@"Product Archive uses the scheme's archive targets, separate from its run targets");
	NSArray *macArchives = [PCDeployment deploymentsForProject:projectDict scheme:@{@"Name": @"Mac Release", @"RunTarget": @"Sample"}];
	Check([macArchives count] == 1 && [[[macArchives firstObject] ownValueForSetting:PCDeploymentSettingScheme] isEqual:@"Mac Release"]
		&& [[PCDeployment deploymentsForProject:projectDict scheme:@{@"RunTarget": @"Sample", @"ArchiveTargets": @[]}] count] == 0,
		@"A Mac archive uses the selected scheme, and a disabled archive has no deployments");

  /* Changing and removing a distribution takes its settings along. */
  Check(![PCDeployment changeDeployment:[[PCDeployment deploymentsOfTarget:linuxTarget] objectAtIndex:1] toFormat:PCPackageFormatDebian ofTarget:linuxTarget projectAtPath:bundle error:&error],
        @"a distribution the target has already is refused");
  NSString *archiveToolchain = [root stringByAppendingPathComponent:@"Custom Fedora Toolchain"];
  Check([PCDeployment selectArchiveTargetForDeployment:[[PCDeployment deploymentsOfTarget:linuxTarget] objectAtIndex:1]
      format:PCPackageFormatTarball toolchain:archiveToolchain target:linuxTarget projectAtPath:bundle error:&error], error);
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  Check([[[PCDeployment packageKindsOfTarget:linuxTarget] valueForKey:@"format"] isEqual:(@[PCPackageFormatDebian, PCPackageFormatTarball])]
        && [[linuxTarget buildSetting:@"GNUSTEP_TARBALL_CONFIGURATION"] isEqual:@"Beta"]
        && [[linuxTarget buildSetting:@"GNUSTEP_TARBALL_TOOLCHAIN"] isEqual:archiveToolchain]
        && [[linuxTarget buildSetting:@"GNUSTEP_TARBALL_BUILD"] isEqual:PCBuildMethodToolchain]
        && [[linuxTarget buildSetting:@"ARCHS"] isEqual:@"x86_64 aarch64"]
        && [linuxTarget buildSetting:@"GNUSTEP_RPM_CONFIGURATION"] == nil
        && [linuxTarget buildSetting:@"GNUSTEP_TARBALL_TARGET"] == nil,
        @"Archive Target changes the package and toolchain while keeping shared settings and architectures");
  Check([PCDeployment selectArchiveTargetForDeployment:[[PCDeployment deploymentsOfTarget:linuxTarget] objectAtIndex:1]
      format:PCPackageFormatTarball toolchain:@"" target:linuxTarget projectAtPath:bundle error:&error], error);
  linuxTarget = [linuxTarget reloadedFromProjectAtPath:bundle];
  Check([linuxTarget buildSetting:@"GNUSTEP_TARBALL_TOOLCHAIN"] == nil
        && [[linuxTarget buildSetting:@"GNUSTEP_TARBALL_BUILD"] isEqual:PCBuildMethodToolchain],
        @"Automatic restores the architecture-specific toolchain and preserves the build method");
  Check([[PCPackageKind kindWithFormat:PCPackageFormatRPM] acceptsToolchainDistribution:@"fedora"]
        && ![[PCPackageKind kindWithFormat:PCPackageFormatDebian] acceptsToolchainDistribution:@"fedora"]
        && [[PCPackageKind kindWithFormat:PCPackageFormatTarball] acceptsToolchainDistribution:@"fedora"]
        && [[PCPackageKind kindWithFormat:PCPackageFormatTarball] acceptsToolchainDistribution:@"debian"],
        @"the archive picker matches package families and allows both toolchains for tarballs");
  Check([[[PCDeployment deploymentOfTarget:linuxTarget forHostKind:[PCPackageKind kindWithFormat:PCPackageFormatRPM]] format] isEqual:PCPackageFormatTarball],
        @"on a Linux system that the target has no platform for, the Linux tarball's settings apply");
  Check([PCDeployment removePackageFormat:PCPackageFormatDebian fromTarget:linuxTarget projectAtPath:bundle error:&error], error);
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  Check([[[PCDeployment packageKindsOfTarget:linuxTarget] valueForKey:@"format"] isEqual:(@[PCPackageFormatTarball])]
        && [linuxTarget buildSetting:@"GNUSTEP_DEBIAN_MAINTAINER"] == nil,
        @"a removed distribution leaves no settings");

  /* The Mac target: only its ARCHS. */
  Check([PCDeployment setValue:@"arm64" forSetting:PCDeploymentSettingArchitectures ofDeployment:[[PCDeployment deploymentsOfTarget:macTarget] objectAtIndex:0] target:macTarget projectAtPath:bundle error:&error], error);
  macTarget = [macTarget reloadedFromProjectAtPath:bundle];
  Check([[[[PCDeployment deploymentsOfTarget:macTarget] objectAtIndex:0] ownValueForSetting:PCDeploymentSettingArchitectures]
         isEqual:@"arm64"]
        && [macTarget buildSetting:@"GNUSTEP_DISTRIBUTIONS"] == nil,
        @"the Mac target's architectures are its ARCHS");

  /* A Mac application is packaged for Linux too, without a second target:
   * its distributions follow macOS, and their architectures are in
   * GNUSTEP_ARCHS, as ARCHS is Xcode's. */
  Check([PCDeployment addPackageFormat:PCPackageFormatTarball toTarget:macTarget projectAtPath:bundle error:&error], error);
  macTarget = [macTarget reloadedFromProjectAtPath:bundle];
  list = [PCDeployment deploymentsOfTarget:macTarget];
  Check([[list valueForKey:@"format"] isEqual:(@[PCPackageFormatMacApp, PCPackageFormatTarball])],
        [NSString stringWithFormat:@"a Mac application lists macOS, then its distributions: %@", list]);
  Check([PCDeployment setValue:@"x86_64 aarch64" forSetting:PCDeploymentSettingArchitectures
                  ofDeployment:[list objectAtIndex:1] target:macTarget projectAtPath:bundle error:&error], error);
  macTarget = [macTarget reloadedFromProjectAtPath:bundle];
  list = [PCDeployment deploymentsOfTarget:macTarget];
  Check([[macTarget buildSetting:@"GNUSTEP_ARCHS"] isEqual:@"x86_64 aarch64"]
        && [[macTarget buildSetting:@"ARCHS"] isEqual:@"arm64"]
        && [[[list objectAtIndex:0] ownValueForSetting:PCDeploymentSettingArchitectures] isEqual:@"arm64"]
        && [[[list objectAtIndex:1] ownValueForSetting:PCDeploymentSettingArchitectures] isEqual:@"x86_64 aarch64"],
        @"a Mac target's Linux architectures are GNUSTEP_ARCHS; its ARCHS stay the Mac's");
  list = [PCDeployment deploymentsOfProjectAtPath:bundle];
  {
    NSMutableArray *macEntries = [NSMutableArray array];

    for (PCDeployment *entry in list)
      if ([[entry targetName] isEqual:[macTarget name]]) [macEntries addObject:entry];
    Check([[macEntries valueForKey:@"format"] isEqual:(@[PCPackageFormatMacApp, PCPackageFormatTarball,
                                                         PCPackageFormatTarball])]
          && [[macEntries objectAtIndex:1] ownValueForSetting:PCDeploymentSettingScheme] == nil,
          [NSString stringWithFormat:@"Archive packages the Mac application for Linux once per architecture: %@",
           [macEntries valueForKey:@"name"]]);
  }
  Check([PCDeployment removePackageFormat:PCPackageFormatTarball fromTarget:macTarget projectAtPath:bundle error:&error],
        error);
  macTarget = [macTarget reloadedFromProjectAtPath:bundle];
  Check([macTarget buildSetting:@"GNUSTEP_DISTRIBUTIONS"] == nil && [macTarget buildSetting:@"GNUSTEP_ARCHS"] == nil
        && [[PCDeployment deploymentsOfTarget:macTarget] count] == 1,
        @"without distributions, a Mac target keeps no Linux settings");

  /* The GNUstep settings move from ProjectCenter.plist to the Linux target. */
  Check([[[PCXcodeProject GNUstepSettingsOfProjectAtPath:bundle] objectForKey:@"BuildScript"] isEqual:@"build.sh"],
        @"a setting from before is still read from ProjectCenter.plist");
  Check([PCXcodeProject setGNUstepSetting:@"build.sh" forKey:@"BuildScript" ofProjectAtPath:bundle error:&error],
        error);
  linuxTarget = [PCXcodeTarget GNUstepTargetOfOverview:[PCXcodeProject overviewOfProjectAtPath:bundle error:NULL]];
  Check([[linuxTarget buildSetting:@"GNUSTEP_BUILD_SCRIPT"] isEqual:@"build.sh"]
        && ![fm fileExistsAtPath:[root stringByAppendingPathComponent:@"GNUstep/ProjectCenter.plist"]],
        @"set again, they are build settings of the Linux target, and the plist file is gone");
  projectDict = [PCXcodeProject projectAtPath:bundle error:&error];
  Check([[projectDict objectForKey:@"XCODE_BuildScript"] isEqual:[root stringByAppendingPathComponent:@"build.sh"]],
        @"the project reads them from the Linux target");

  debian = Deploy(PCPackageFormatDebian, @{@"Name": @"Debian / Ubuntu (amd64)", @"Architecture": @"amd64"});
  Check([[debian valueForSetting:PCDeploymentSettingPackageName project:projectDict] isEqual:@"sample-app"]
        && [[debian valueForSetting:PCDeploymentSettingVersion project:projectDict] isEqual:@"2.1"],
        @"package name and version from the project");
  Check([[Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64"}) fileNameForProject:projectDict]
         isEqual:@"sample-app_2.1_arm64.deb"], @"Debian file name");
  Check([[Deploy(PCPackageFormatRPM, @{@"Architecture": @"aarch64", PCDeploymentSettingVersion: @"2.1-beta"}) fileNameForProject:projectDict] isEqual:@"sample-app-2.1_beta-1.aarch64.rpm"],
        @"RPM file name");
  Check([[Deploy(PCPackageFormatDebian, @{PCDeploymentSettingBuild: PCBuildMethodContainer}) unusedSettings] containsObject:PCDeploymentSettingToolchain]
        && ![[Deploy(PCPackageFormatDebian, @{PCDeploymentSettingBuild: PCBuildMethodContainer}) unusedSettings] containsObject:PCDeploymentSettingImage],
        @"the settings a way to build uses");
#ifdef __APPLE__
  Check([[[Deploy(PCPackageFormatDebian, @{PCDeploymentSettingBuild: PCBuildMethodNative}) problemsForProject:projectDict]
          componentsJoinedByString:@" "] rangeOfString:@"need a Linux computer"].location != NSNotFound,
        @"no native Linux build on a Mac");
#endif
  Check([[[Deploy(PCPackageFormatWindows, @{PCDeploymentSettingBuild: PCBuildMethodToolchain}) problemsForProject:projectDict]
          componentsJoinedByString:@" "] rangeOfString:@"Choose a toolchain folder in Archive Target"].location != NSNotFound,
        @"a toolchain needs its folder");
  Check([[[Deploy(PCPackageFormatTarball, @{PCDeploymentSettingBuild: PCBuildMethodToolchain}) problemsForProject:projectDict]
          componentsJoinedByString:@" "] rangeOfString:@"Make Toolchain"].location != NSNotFound,
        @"Linux's standard toolchain, not made yet");
  container = Deploy(PCPackageFormatRPM, @{@"Name": @"Fedora \"arm\"", PCDeploymentSettingBuild: PCBuildMethodContainer,
                @"Architecture": @"aarch64", PCDeploymentSettingSetup: @"dnf install -y it's"});

  /* The scripts: well formed, the container run with its platform. */
  folder = [root stringByAppendingPathComponent:@"build/Archives/Test"];
  scripts = [PCDeployment archiveScriptsForProject:projectDict
                                       deployments:@[debian, container,
                                                     Deploy(PCPackageFormatMacApp, @{PCDeploymentSettingMacArchiveFormat: @"dmg", PCDeploymentSettingSigningIdentity: @"Me"}),
                                                     Deploy(PCPackageFormatWindows, @{PCDeploymentSettingBuild: PCBuildMethodToolchain})]
                                            folder:folder makeTool:@"/usr/bin/make"];
  Check([scripts count] == 5, [NSString stringWithFormat:@"a script for each platform: %@", [scripts allKeys]]);
  for (NSString *name in scripts)
  {
    NSString *path = [root stringByAppendingPathComponent:name];

    [[scripts objectForKey:name] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    Check(Shell([NSString stringWithFormat:@"/bin/sh -n '%@'", path]) == 0,
          [NSString stringWithFormat:@"%@ is a well-formed script:\n%@", name, [scripts objectForKey:name]]);
  }
  script = [scripts objectForKey:@"archive.sh"];
  Check([script rangeOfString:@"run --rm --platform 'linux/arm64'"].location != NSNotFound
        && [script rangeOfString:@"container_image 'projectcenter-gnustep:fedora-arm64' 'linux/arm64'"].location != NSNotFound
        && [script rangeOfString:@"-v \"$ROOT:$ROOT\" -w \"$ROOT\" 'projectcenter-gnustep:fedora-arm64'"].location
        != NSNotFound
        && [script rangeOfString:@"dnf install -y it'\\''s && exec /bin/sh"].location != NSNotFound,
        [NSString stringWithFormat:@"the container build, in ProjectCenter's image, at the project's own path: %@",
         script]);
  Check([[Deploy(PCPackageFormatDebian, @{}) valueForSetting:PCDeploymentSettingSetup project:projectDict] isEqual:@""]
        && [[Deploy(PCPackageFormatDebian, @{PCDeploymentSettingImage: @"debian:stable"}) valueForSetting:PCDeploymentSettingSetup project:projectDict] hasPrefix:@"apt-get"],
        @"ProjectCenter's image needs no setup; another one installs GNUstep");
  Check([[scripts objectForKey:@"2-Fedora-arm.sh"] rangeOfString:@"/opt/projectcenter/packages/*.rpm"].location
        == NSNotFound
        && [[scripts objectForKey:@"2-Fedora-arm.sh"] rangeOfString:@"__requires_exclude ^($OWN)"].location != NSNotFound,
        @"the RPM has GNUstep inside, whose libraries it neither provides nor requires");
  Check([[scripts objectForKey:@"2-Fedora-arm.sh"] rangeOfString:@"FOUND=$(\"$GNUSTEP_TOOLCHAIN/bin/rpm-requires\" \"$BUNDLE\")"].location
        != NSNotFound
        && [[scripts objectForKey:@"2-Fedora-arm.sh"] rangeOfString:@"LC_ALL=C rpmbuild -bb --target \"$ARCH-linux\""].location != NSNotFound
        && [[scripts objectForKey:@"2-Fedora-arm.sh"] rangeOfString:@"--define '_rpmformat 4'"].location != NSNotFound,
        @"the RPM's Requires come from a cross toolchain's sysroot, and it is a v4 package for Linux, also when made on a Mac");
  Check([[scripts objectForKey:@"3-macOS.sh"] rangeOfString:@"hdiutil create"].location != NSNotFound
        && [[scripts objectForKey:@"3-macOS.sh"] rangeOfString:@"--sign \"$IDENTITY\""].location != NSNotFound,
        @"the macOS disk image, signed");
  for (NSString *name in scripts)
  {
    if ([name hasPrefix:@"1-"])
    {
      Check([[scripts objectForKey:name] rangeOfString:@"dpkg-deb"].location != NSNotFound
            && [[scripts objectForKey:name] rangeOfString:@"/bin/bash \"$ROOT\"/'build.sh' all"].location != NSNotFound,
            @"the Debian package, built with the project's script");
    }
  }

  /* Archive, with the stand-in toolchain: a tar.gz and a Windows zip. */
  tarball = Deploy(PCPackageFormatTarball, @{@"Name": @"Linux (x86_64)", PCDeploymentSettingBuild: PCBuildMethodToolchain,
                                             PCDeploymentSettingToolchain: [root stringByAppendingPathComponent:@"Toolchain"]});
  windows = [tarball deploymentChangedToFormat:PCPackageFormatWindows];
  [windows setArchitecture:@"x86_64"];
  [windows setName:@"Windows"];
  Check([[tarball problemsForProject:projectDict] count] == 0,
        [NSString stringWithFormat:@"ready to archive: %@", [tarball problemsForProject:projectDict]]);
  script = [PCDeployment writeArchiveScriptsForProject:projectDict deployments:@[tarball, windows]
                                                folder:folder makeTool:@"/usr/bin/make" error:&error];
  Check(script != nil, error);
  Check(Shell([NSString stringWithFormat:@"/bin/sh '%@'", script]) == 0, @"Archive runs");
  Check(Shell([NSString stringWithFormat:@"tar -tzf '%@/%@' | grep -q '^Sample.app/Sample$'", folder,
               [tarball fileNameForProject:projectDict]]) == 0,
        @"the tar.gz holds the application");
  text = [NSString stringWithFormat:@"cd '%@' && rm -rf Unpacked && mkdir Unpacked && tar -xzf '%@/%@' -C Unpacked && "
          @"cd Unpacked/Sample.app/GNUstep && [ -f lib/libgnustep-base.so.1.31 ] "
          @"&& [ -f lib/GNUstep/Bundles/libgnustep-back-032.bundle/libgnustep-back-032.so ] && [ -f bin/gpbs ] "
          @"&& [ ! -e lib/GNUstep/ThemeSDK ] && [ ! -e lib/libgnustep-theme-GTK4Native.a ] && [ ! -e bin/gnustep-tests ] "
          @"&& grep -qx 'GNUSTEP_SYSTEM_LIBRARY=../../lib/GNUstep' etc/GNUstep/GNUstep.conf "
          @"&& grep -qx 'GNUSTEP_USER_DIR_LIBRARY=GNUstep/Library' etc/GNUstep/GNUstep.conf "
          @"&& [ -x run ] && grep -qx 'exec \"$here/../Sample\" \"$@\"' run",
          root, folder, [tarball fileNameForProject:projectDict]];
  Check(Shell(text) == 0, @"the tar.gz has GNUstep inside the bundle: libraries, back end, tools, GNUstep.conf, run");
  Check(Shell([NSString stringWithFormat:@"unzip -l '%@/SampleApp-2.1-windows-x86_64.zip' | grep -q 'Sample/Sample.app/Sample.exe'",
               folder]) == 0, @"the Windows zip holds the application in its folder");
  [windows setOwnValue:[root stringByAppendingPathComponent:@"Missing"] forSetting:PCDeploymentSettingToolchain];
  script = [PCDeployment writeArchiveScriptsForProject:projectDict deployments:@[windows]
                                                folder:folder makeTool:@"/usr/bin/make" error:&error];
  Check(Shell([NSString stringWithFormat:@"/bin/sh '%@'", script]) != 0, @"a failed platform fails Archive");

  /* Without a build script: ProjectCenter's compiler, as Build uses it. */
  compiled = [NSMutableDictionary dictionaryWithDictionary:projectDict];
  [compiled removeObjectForKey:@"XCODE_BuildScript"];
  scripts = [PCDeployment archiveScriptsForProject:compiled
                                       deployments:@[Deploy(PCPackageFormatDebian, @{@"Name": @"Debian (arm64)",
                                                       @"Architecture": @"arm64", @"Target": @"Sample Linux",
                                                       PCDeploymentSettingBuild: PCBuildMethodContainer, PCDeploymentSettingTheme: @"GTK4Native"})]
                                            folder:folder makeTool:@"/usr/bin/make"];
  Check([[scripts objectForKey:@"1-Debian-arm64.sh"] rangeOfString:
         @"python3 \"$ROOT/build/Deployment/pc-xcode-build.py\" --project \"$ROOT\"/'Sample.xcodeproj' "
         @"--configuration 'Release' --target-reference \"$ROOT\"/'Sample.xcodeproj' 'Sample Linux' "
         @"--theme 'GTK4Native' --build-dir \"$BUILD/obj\""]
        .location != NSNotFound,
        [NSString stringWithFormat:@"the Linux target, built by ProjectCenter's compiler: %@",
         [scripts objectForKey:@"1-Debian-arm64.sh"]]);
  /* A cross toolchain (make-toolchain.sh) answers Depends from its sysroot,
   * where ldd and dpkg -S can't; GNUstep is inside the bundle. */
  script = [scripts objectForKey:@"1-Debian-arm64.sh"];
  Check([script rangeOfString:@"FOUND=$(\"$GNUSTEP_TOOLCHAIN/bin/debian-depends\" \"$BUNDLE\")"].location != NSNotFound
        && [script rangeOfString:@"exec \"%s\" \"$@\"\\n' \"$DEST/$APPNAME/GNUstep/run\""].location != NSNotFound
        && [script rangeOfString:@"/packages/*.deb"].location == NSNotFound
        && [script rangeOfString:@"Bundles/libgnustep-back"].location == NSNotFound,
        [NSString stringWithFormat:@"a cross toolchain's Depends, with GNUstep in the bundle: %@", script]);
  scripts = [PCDeployment archiveScriptsForProject:compiled
                                       deployments:@[Deploy(PCPackageFormatDebian, @{@"Name": @"Debian (arm64)",
                                                       @"Architecture": @"arm64", PCDeploymentSettingBuild: PCBuildMethodContainer,
                                                       PCDeploymentSettingIncludeGNUstep: @"NO"})]
                                            folder:folder makeTool:@"/usr/bin/make"];
  script = [scripts objectForKey:@"1-Debian-arm64.sh"];
  Check([script rangeOfString:@"${GNUSTEP_TOOLCHAIN:+\"$GNUSTEP_TOOLCHAIN\"/packages/*.deb}"].location != NSNotFound
        && [script rangeOfString:@"GNUstep/run"].location == NSNotFound
        && [script rangeOfString:@"exec \"%s\" \"$@\"\\n' \"$DEST/$APPNAME/$EXE\""].location != NSNotFound,
        @"without GNUstep inside, the package depends on GNUstep's, which goes next to it");
  Check([script rangeOfString:@"} > \"$STAGE/usr/share/applications/$APPID.desktop\""].location != NSNotFound
        && [script rangeOfString:@"} > \"$STAGE/usr/share/metainfo/$APPID.metainfo.xml\""].location != NSNotFound
        && [script rangeOfString:@"<project_license>LicenseRef-proprietary</project_license>"].location != NSNotFound,
        @"the desktop entry and the AppStream metadata are named after the application's ID");
  /* Without an Icon, the desktop entry's is the application's own:
   * CFBundleIconFile, else NSIcon, in the compiler's XML Info-gnustep.plist
   * or in gnustep-make's OpenStep one, if desktops can show it. */
  {
    NSRange  start = [script rangeOfString:@"plist_value() {\n"];
    NSRange  end = [script rangeOfString:@"\ndone\n" options:0
                                   range:NSMakeRange(NSMaxRange(start), [script length] - NSMaxRange(start))];
    NSString *lookup = [script substringWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    NSArray  *cases = @[@[@"Xml", (@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\">\n<dict>\n"
                          @"\t<key>CFBundleIconFile</key>\n\t<string></string>\n"
                          @"\t<key>NSIcon</key>\n\t<string>AppIcon.png</string>\n</dict>\n</plist>\n"),
                          @"AppIcon.png"],
                        @[@"Step", @"{\n    NSExecutable = Step;\n    NSIcon = \"Step.svg\";\n}\n", @"Step.svg"],
                        @[@"Own", @"{\n    CFBundleIconFile = \"Own.png\";\n    NSIcon = \"Step.svg\";\n}\n", @"Own.png"],
                        @[@"Tiff", @"{\n    NSIcon = Old.tiff;\n}\n", @"Old.tiff"]];

    Check(start.location != NSNotFound && end.location != NSNotFound,
          [NSString stringWithFormat:@"the icon is looked up in the bundle: %@", script]);
    for (NSArray *entry in cases)
    {
      NSString *app = [NSString stringWithFormat:@"Icons/%@.app", [entry objectAtIndex:0]];
      NSString *expected = [[entry objectAtIndex:0] isEqual:@"Tiff"] ? @""
        : [NSString stringWithFormat:@"%@/%@/Resources/%@", root, app, [entry objectAtIndex:2]];

      Write(root, [app stringByAppendingPathComponent:@"Resources/Info-gnustep.plist"], [entry objectAtIndex:1]);
      Write(root, [app stringByAppendingPathComponent:[@"Resources" stringByAppendingPathComponent:[entry objectAtIndex:2]]],
            @"image\n");
      Check(Shell([NSString stringWithFormat:@"APP='%@/%@'\n%@\n[ \"$ICON\" = '%@' ]", root, app, lookup, expected]) == 0,
            [NSString stringWithFormat:@"the desktop icon of %@ is '%@'", [entry objectAtIndex:0], expected]);
    }
  }

  /* A container build, with a stand-in docker that runs the command here
   * (the project is mounted at its own path) and records what it builds. */
  standIn = [root stringByAppendingPathComponent:@"bin"];
  Write(root, @"bin/docker", @"#!/bin/sh\n"
        "log=\"$STANDIN_LOG\"\n"
        "case \"$1\" in\n"
        "  info) exit 0 ;;\n"
        "  image)\n"
        "    for argument; do image=\"$argument\"; done\n"
        "    label=version\n"
        "    case \"$*\" in *projectcenter.themes*) label=themes ;; esac\n"
        "    [ -f \"$log.images\" ] && grep -qx \"$image\" \"$log.images\" && cat \"$log.$label\" ;;\n"
        "  build)\n"
        "    for argument; do context=\"$argument\"; done\n"
        "    echo \"$*\" >> \"$log\"\n"
        "    [ -f \"$context/Dockerfile\" ] && [ -f \"$context/gnustep-image.sh\" ] && [ -f \"$context/sources/.keep\" ] || exit 1\n"
        "    [ -f \"$context/sources/libobjc2/README\" ] && [ ! -e \"$context/sources/libobjc2/.git\" ] || exit 1\n"
        "    [ -f \"$context/sources/libdispatch/README\" ] && [ -f \"$context/themes/.keep\" ] || exit 1\n"
        "    [ -z \"$EXPECT_THEME\" ] || [ -f \"$context/themes/$EXPECT_THEME/GNUmakefile\" ] || exit 1\n"
        "    printf '%s\\n' \"$@\" | sed -n 's/^THEMES=//p' > \"$log.themes\"\n"
        "    sed -n 's/^LABEL org\\.gnustep\\.projectcenter\\.image=\"\\([0-9]*\\)\"$/\\1/p' \"$context/Dockerfile\" > \"$log.version\"\n"
        "    while [ $# -gt 0 ]; do [ \"$1\" = -t ] && echo \"$2\" >> \"$log.images\"; shift; done ;;\n"
        "  run)\n"
        "    echo \"$*\" >> \"$log\"\n"
        "    shift\n"
        "    while [ $# -gt 0 ]; do\n"
        "      case \"$1\" in --rm) shift ;; -w) cd \"$2\" || exit 1; shift 2 ;; --platform|-e|-v) shift 2 ;; *) break ;; esac\n"
        "    done\n"
        "    shift\n"
        "    exec \"$@\" ;;\n"
        "  *) exit 1 ;;\n"
        "esac\n");
  Shell([NSString stringWithFormat:@"chmod 755 '%@/docker'", standIn]);
  Write(root, @"Sources/libobjc2/README", @"libobjc2\n");
  Write(root, @"Sources/libdispatch/README", @"libdispatch\n");
  Write(root, @"Sources/libobjc2/.git/HEAD", @"ref\n");
  boxed = Deploy(PCPackageFormatTarball, @{@"Name": @"Linux (aarch64)",
                                                          @"Architecture": @"aarch64", PCDeploymentSettingBuild: PCBuildMethodContainer});
  script = [PCDeployment writeArchiveScriptsForProject:projectDict deployments:@[boxed]
                                                folder:folder makeTool:@"/usr/bin/make" error:&error];
  Check(script != nil
        && [fm fileExistsAtPath:[root stringByAppendingPathComponent:@"build/Deployment/GNUstep-image.Dockerfile"]]
        && [fm fileExistsAtPath:[root stringByAppendingPathComponent:@"build/Deployment/pc-xcode-build.py"]],
        @"the image's files and the compiler are next to the scripts");
  text = [NSString stringWithFormat:@"PATH='%@':\"$PATH\" STANDIN_LOG='%@/docker.log' GNUSTEP_SOURCES='%@/Sources' "
          @"GNUSTEP_MAKEFILES='%@/Toolchain' /bin/sh '%@'", standIn, root, root, root, script];
  Check(Shell(text) == 0, @"Archive runs in the stand-in container");
  Check(Shell([NSString stringWithFormat:@"tar -tzf '%@/%@' | grep -q '^Sample.app/Sample$'", folder,
               [boxed fileNameForProject:projectDict]]) == 0,
        @"the container made the tar.gz");
  Check(Shell([NSString stringWithFormat:@"grep -q \"^build --platform linux/arm64 --build-arg BASE=debian:trixie "
               @"--build-arg THEME_URLS= --build-arg THEMES= "
               @"-t projectcenter-gnustep:debian-arm64 \" '%@/docker.log' && grep -q \"^run --rm --platform linux/arm64 \" "
               @"'%@/docker.log'", root, root]) == 0,
        [NSString stringWithFormat:@"the image is built once for its platform, then run: %@",
         [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:@"docker.log"]
                                   encoding:NSUTF8StringEncoding error:NULL]]);
  Check(Shell(text) == 0
        && Shell([NSString stringWithFormat:@"[ $(grep -c '^build ' '%@/docker.log') = 1 ]", root]) == 0,
        @"an image that is there is not built again");
  {
    /* Another theme (GNUstepThemes): its folder goes into the image's
     * context, and the image with other themes is built again. */
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString       *themeFolder = [root stringByAppendingPathComponent:@"Themes/Neos"];
    NSString       *themed;

    Write(root, @"Themes/Neos/GNUmakefile", @"GNUSTEP_THEME_NAME = Neos\n");
    [defaults setObject:@[themeFolder, @"https://example.com/themes/Aqua.git"] forKey:@"GNUstepThemes"];
    themed = [PCDeployment writeArchiveScriptsForProject:projectDict deployments:@[boxed]
                                                  folder:folder makeTool:@"/usr/bin/make" error:&error];
    Check(Shell([NSString stringWithFormat:@"EXPECT_THEME=Neos PATH='%@':\"$PATH\" STANDIN_LOG='%@/docker.log' "
                 @"GNUSTEP_SOURCES='%@/Sources' GNUSTEP_MAKEFILES='%@/Toolchain' /bin/sh '%@'",
                 standIn, root, root, root, themed]) == 0
          && Shell([NSString stringWithFormat:@"[ $(grep -c '^build ' '%@/docker.log') = 2 ] "
                    @"&& grep -q -- '--build-arg THEME_URLS=https://example.com/themes/Aqua.git' '%@/docker.log'",
                    root, root]) == 0,
          [NSString stringWithFormat:@"other themes build the image again, with their folders and URLs: %@",
           [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:@"docker.log"]
                                     encoding:NSUTF8StringEncoding error:NULL]]);
    [defaults removeObjectForKey:@"GNUstepThemes"];
  }
  Check(Shell([NSString stringWithFormat:@"PATH='%@':\"$PATH\" STANDIN_LOG='%@/docker.log' "
               @"GNUSTEP_MAKEFILES='%@/Missing' /bin/sh '%@' 2>&1 | grep -q 'error: GNUstep.sh not found'",
               standIn, root, root, script]) == 0,
        @"errors in the container reach the build log");
  [fm removeItemAtPath:root error:NULL];
}

/* The General pane's edits: one entry of project.pbxproj or the Info.plist
 * at a time, the rest of the file unchanged. */
/* Cross toolchains that Make Toolchain... makes (make-toolchain.sh): where,
 * for which platforms, how it is run, and the defaults once one is there. */
static void TestCrossToolchain(void)
{
  NSString     *root = [[NSTemporaryDirectory() stringByAppendingPathComponent:
                         [[NSProcessInfo processInfo] globallyUniqueString]] stringByResolvingSymlinksInPath];
  NSString     *resources = [[[[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent]
                              stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Framework/Resources"];
  NSString     *toolchains = [root stringByAppendingPathComponent:@"Toolchains"];
  NSString     *arm64 = [toolchains stringByAppendingPathComponent:@"debian-trixie-arm64"];
  PCDeployment *debian = Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64"});
  PCDeployment *linuxDeployment = Deploy(PCPackageFormatTarball, @{@"Architecture": @"aarch64"});
  PCDeployment *amd64 = Deploy(PCPackageFormatDebian, @{@"Architecture": @"amd64"});
  NSArray      *arguments;
  BOOL         linuxHost = [[PCPackageKind hostOperatingSystem] isEqual:PCOperatingSystemLinux];

  setenv("PROJECTCENTER_RESOURCES", [resources fileSystemRepresentation], 1);
  setenv("PROJECTCENTER_TOOLCHAINS", [toolchains fileSystemRepresentation], 1);
  Check([[PCDeployment toolchainsFolder] isEqual:toolchains], @"the toolchains' folder");
  Check([[debian standardToolchainForProject:nil] isEqual:arm64]
        && [[linuxDeployment standardToolchainForProject:nil] isEqual:arm64]
        && [[[amd64 standardToolchainForProject:nil] lastPathComponent]
            isEqual:@"debian-trixie-amd64"],
        @"Debian packages and Linux tarballs share the toolchain of their architecture");
  Check([[Deploy(PCPackageFormatRPM, @{@"Architecture": @"aarch64"}) standardToolchainForProject:nil]
         isEqual:[toolchains stringByAppendingPathComponent:@"fedora-45-aarch64"]]
        && [[[Deploy(PCPackageFormatRPM, @{@"Architecture": @"x86_64"}) standardToolchainForProject:nil]
             lastPathComponent] isEqual:@"fedora-45-x86_64"],
        @"RPMs build with a Fedora toolchain, in Fedora's architecture names");
  arguments = [Deploy(PCPackageFormatRPM, @{@"Architecture": @"aarch64"}) makeToolchainArgumentsForProject:nil];
  Check([[arguments subarrayWithRange:NSMakeRange(1, 6)]
         isEqual:(@[@"--distribution", @"fedora", @"--arch", @"aarch64", @"--release", @"45"])]
        && [[[arguments lastObject] lastPathComponent] isEqual:@"fedora-45-aarch64"],
        [NSString stringWithFormat:@"make-toolchain.sh's arguments for Fedora: %@", arguments]);
  Check([Deploy(PCPackageFormatWindows, @{@"Architecture": @"x86_64"}) standardToolchainForProject:nil] == nil
        && [Deploy(PCPackageFormatDebian, @{@"Architecture": @"armhf"}) standardToolchainForProject:nil] == nil
        && [Deploy(PCPackageFormatWindows, @{@"Architecture": @"x86_64"}) makeToolchainArgumentsForProject:nil] == nil,
        @"no toolchain for Windows or other architectures");
  Check([[debian valueForSetting:PCDeploymentSettingToolchain project:nil] isEqual:arm64],
        @"the default Toolchain is the standard one");
  arguments = [debian makeToolchainArgumentsForProject:nil];
  Check([arguments count] >= 8
        && [[[arguments objectAtIndex:0] lastPathComponent] isEqual:@"make-toolchain.sh"]
        && [[NSFileManager defaultManager] fileExistsAtPath:[arguments objectAtIndex:0]]
        && [[arguments subarrayWithRange:NSMakeRange(1, 6)]
            isEqual:(@[@"--distribution", @"debian", @"--arch", @"arm64", @"--release", @"trixie"])]
        && [[arguments lastObject] isEqual:arm64],
        [NSString stringWithFormat:@"make-toolchain.sh's arguments: %@", arguments]);
  if (!linuxHost)
  {
    Check([[debian buildMethodForProject:nil] isEqual:PCBuildMethodContainer],
          @"without a toolchain, Debian builds in a container");
    Check([[[Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64", PCDeploymentSettingBuild: PCBuildMethodToolchain}) problemsForProject:nil] componentsJoinedByString:@" "]
           rangeOfString:@"Make Toolchain"].location != NSNotFound,
          @"a missing standard toolchain points to Make Toolchain...");
  }
  {
    /* The themes of each platform's GNUstep, and the other themes that
     * toolchains and ProjectCenter's image are built with. */
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString       *themeFolder = [toolchains stringByAppendingPathComponent:@"Sources/neos-theme"];
    PCDeployment   *built = Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64", PCDeploymentSettingBuild: PCBuildMethodToolchain,
                              PCDeploymentSettingToolchain: arm64});

    Write(toolchains, @"Sources/neos-theme/GNUmakefile", @"include x\nGNUSTEP_THEME_NAME := Neos\n");
    Write(arm64, @"sysroot/opt/gnustep/lib/pkgconfig/gnustep-theme-GTK4Native.pc", @"");
    Write(arm64, @"sysroot/opt/gnustep/lib/pkgconfig/gnustep-theme-Classic.pc", @"");
    Write(arm64, @"sysroot/opt/gnustep/lib/pkgconfig/gnustep-base.pc", @"");
    [defaults setObject:@[@"  ", themeFolder, @"https://example.com/themes/Aqua.git", themeFolder]
                 forKey:@"GNUstepThemes"];
    Check([[PCDeployment themeSources] isEqual:(@[themeFolder, @"https://example.com/themes/Aqua.git"])],
          @"GNUstepThemes: each source once");
    Check([[PCDeployment nameOfThemeSource:themeFolder] isEqual:@"Neos"]
          && [[PCDeployment nameOfThemeSource:@"https://example.com/themes/Aqua.git"] isEqual:@"Aqua"],
          @"a theme's name, from its GNUmakefile or its URL");
    Check([[built themesForProject:nil] isEqual:(@[@"Classic", @"GTK4Native"])],
          [NSString stringWithFormat:@"a cross toolchain's themes, from its sysroot: %@",
           [built themesForProject:nil]]);
    Check([[Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64", PCDeploymentSettingBuild: PCBuildMethodContainer}) themesForProject:nil] isEqual:(@[@"Aqua", @"Classic", @"Default", @"GTK4Native", @"Neos"])]
          && [Deploy(PCPackageFormatDebian, @{PCDeploymentSettingBuild: PCBuildMethodContainer, PCDeploymentSettingImage: @"debian:trixie"}) themesForProject:nil] == nil
          && [[Deploy(PCPackageFormatMacApp, @{}) themesForProject:nil] count] == 0,
          @"ProjectCenter's image has its themes and the other themes; another image's are unknown; macOS has none");
    arguments = [debian makeToolchainArgumentsForProject:nil];
    Check([[arguments componentsJoinedByString:@" "] rangeOfString:
           [NSString stringWithFormat:@"--theme %@ --theme https://example.com/themes/Aqua.git %@", themeFolder, arm64]]
          .location != NSNotFound,
          [NSString stringWithFormat:@"make-toolchain.sh builds the other themes: %@", arguments]);
    [defaults removeObjectForKey:@"GNUstepThemes"];
    Check([[debian makeToolchainArgumentsForProject:nil] containsObject:@"--swift"],
          @"toolchains have Swift by default");
    Check(![[debian makeToolchainArgumentsForProject:nil] containsObject:@"--no-swift-objc-interop"],
          @"Swift has Objective-C interop by default");
    [defaults setBool:NO forKey:@"GNUstepSwiftObjCInterop"];
    Check([[debian makeToolchainArgumentsForProject:nil] containsObject:@"--no-swift-objc-interop"],
          @"GNUstepSwiftObjCInterop set to NO asks for stock Swift");
    [defaults removeObjectForKey:@"GNUstepSwiftObjCInterop"];
    [defaults setBool:NO forKey:@"GNUstepSwift"];
    Check(![[debian makeToolchainArgumentsForProject:nil] containsObject:@"--swift"],
          @"GNUstepSwift set to NO makes the toolchain without Swift");
    [defaults removeObjectForKey:@"GNUstepSwift"];
  }
  Write(arm64, @"GNUstep.sh", @"GNUSTEP_TOOLCHAIN=yes\n");
  if (!linuxHost)
  {
    Check([[debian buildMethodForProject:nil] isEqual:PCBuildMethodToolchain]
          && [[linuxDeployment buildMethodForProject:nil] isEqual:PCBuildMethodToolchain]
          && [[amd64 buildMethodForProject:nil] isEqual:PCBuildMethodContainer],
          @"once the toolchain is there, its platforms build with it");
    Check([[Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64",
                                                            PCDeploymentSettingBuild: PCBuildMethodContainer}) buildMethodForProject:nil] isEqual:PCBuildMethodContainer],
          @"a chosen Build stays");
  }
  Check([[[Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64", PCDeploymentSettingBuild: PCBuildMethodToolchain}) problemsForProject:nil] componentsJoinedByString:@" "]
         rangeOfString:@"toolchain"].location == NSNotFound,
        @"a toolchain that is there is no problem");
  {
    /* Swift sources need a toolchain with Swift (bin/swiftc). */
    NSDictionary *swiftProject = @{@"OTHER_SOURCES": @[@"Sources/View.swift"]};
    PCDeployment *deployment = Deploy(PCPackageFormatDebian, @{@"Architecture": @"arm64",
                                                               PCDeploymentSettingBuild: PCBuildMethodToolchain});
    NSString     *swiftc = [arm64 stringByAppendingPathComponent:@"bin/swiftc"];

    Check([[[deployment problemsForProject:swiftProject] componentsJoinedByString:@" "]
           rangeOfString:@"has no Swift"].location != NSNotFound,
          @"Swift sources with a toolchain without Swift are a problem");
    [[NSFileManager defaultManager] createDirectoryAtPath:[swiftc stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [@"#!/bin/sh\n" writeToFile:swiftc atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:swiftc error:NULL];
    Check([[[deployment problemsForProject:swiftProject] componentsJoinedByString:@" "]
           rangeOfString:@"Swift"].location == NSNotFound,
          @"a toolchain with Swift builds Swift sources");
  }
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

static void TestProjectEditing(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSString *file = [bundle stringByAppendingPathComponent:@"project.pbxproj"];
  NSString *info = [root stringByAppendingPathComponent:@"Info.plist"];
  NSString *error = nil;
  NSString *head = @"// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tobjectVersion = 77;\n\tobjects = {\n\n"
    "/* Begin PBXProject section */\n"
    "\t\tPROJ /* Project object */ = {\n\t\t\tisa = PBXProject;\n"
    "\t\t\tbuildConfigurationList = PLIST /* Build configuration list */;\n"
    "\t\t\tdevelopmentRegion = en;\n\t\t\tknownRegions = (\n\t\t\t\ten,\n\t\t\t\tBase,\n\t\t\t);\n"
    "\t\t\tmainGroup = ROOT;\n\t\t\ttargets = (\n\t\t\t\tAPP /* Sample */,\n\t\t\t);\n\t\t};\n"
    "/* End PBXProject section */\n\n";
  NSString *rest = @"\t\tAPP /* Sample */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tbuildConfigurationList = TLIST;\n"
    "\t\t\tname = Sample;\n\t\t\tproductType = \"com.apple.product-type.application\";\n\t\t};\n"
    "\t\tTLIST = {\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n"
    "\t\t\t\tDEBUG /* Debug */,\n\t\t\t\tRELEASE /* Release */,\n\t\t\t);\n\t\t};\n"
    "\t\tPLIST = {\n\t\t\tisa = XCConfigurationList;\n\t\t\tbuildConfigurations = (\n\t\t\t);\n\t\t};\n"
    "\t\tROOT = {\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = (\n\t\t\t);\n\t\t\tsourceTree = \"<group>\";\n\t\t};\n"
    "\t};\n\trootObject = PROJ /* Project object */;\n}\n";
  NSString *debug = @"\t\tDEBUG /* Debug */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n"
    "\t\t\t\tINFOPLIST_FILE = \"Info-macOS.plist\";\n\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 12.0;\n"
    "\t\t\t\t\"OTHER_LDFLAGS[arch=*]\" = (\n\t\t\t\t\t\"-lm\",\n\t\t\t\t);\n"
    "\t\t\t\tPRODUCT_NAME = \"$(TARGET_NAME)\";\n\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n";
  NSString *release = @"\t\tRELEASE /* Release */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n"
    "\t\t\t};\n\t\t\tname = Release;\n\t\t};\n";
  NSString *text, *expected;
  NSDictionary *overview;

  Write(root, @"Sample.xcodeproj/project.pbxproj", [NSString stringWithFormat:@"%@%@%@%@", head, debug, release, rest]);
  overview = [PCXcodeProject overviewOfProjectAtPath:bundle error:&error];
  Check([[overview objectForKey:@"Identifier"] isEqual:@"PROJ"]
        && [[[[[overview objectForKey:@"Targets"] objectAtIndex:0] objectForKey:@"Configurations"]
              valueForKey:@"Identifier"] isEqual:(@[@"DEBUG", @"RELEASE"])],
        @"the overview has the identifiers to edit");

  Check([PCXcodeProject setBuildSetting:@"MACOSX_DEPLOYMENT_TARGET" to:@"13.0"
                       inConfigurations:@[@"DEBUG", @"RELEASE"] ofProjectAtPath:bundle error:&error], error);
  Check([PCXcodeProject setBuildSetting:@"PRODUCT_BUNDLE_IDENTIFIER" to:@"org.example.my-app"
                       inConfigurations:@[@"DEBUG"] ofProjectAtPath:bundle error:&error], error);
  Check([PCXcodeProject setBuildSetting:@"INFOPLIST_FILE" to:nil
                       inConfigurations:@[@"DEBUG", @"RELEASE"] ofProjectAtPath:bundle error:&error], error);
  Check([PCXcodeProject setAttribute:@"developmentRegion" to:@"de" ofObject:@"PROJ"
                     ofProjectAtPath:bundle error:&error], error);
  text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL];
  expected = [NSString stringWithFormat:@"%@%@%@%@",
              [head stringByReplacingOccurrencesOfString:@"developmentRegion = en;" withString:@"developmentRegion = de;"],
              @"\t\tDEBUG /* Debug */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n"
              "\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 13.0;\n"
              "\t\t\t\t\"OTHER_LDFLAGS[arch=*]\" = (\n\t\t\t\t\t\"-lm\",\n\t\t\t\t);\n"
              "\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = \"org.example.my-app\";\n"
              "\t\t\t\tPRODUCT_NAME = \"$(TARGET_NAME)\";\n\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n",
              @"\t\tRELEASE /* Release */ = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n"
              "\t\t\t\tMACOSX_DEPLOYMENT_TARGET = 13.0;\n\t\t\t};\n\t\t\tname = Release;\n\t\t};\n", rest];
  Check([text isEqual:expected], [NSString stringWithFormat:@"build settings and attributes edited in place, "
                                  @"in Xcode's order and quoting:\n%@", text]);
  Check(![PCXcodeProject setBuildSetting:@"X" to:@"1" inConfigurations:@[@"MISSING"]
                         ofProjectAtPath:bundle error:&error] && [error length]
        && [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:NULL] isEqual:expected],
        @"an unknown configuration leaves the file unchanged");

  Write(root, @"Info.plist", @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\">\n<dict>\n"
        "\t<key>CFBundleShortVersionString</key>\n\t<string>1.0</string>\n"
        "\t<key>CFBundleVersion</key>\n\t<string>$(CURRENT_PROJECT_VERSION)</string>\n</dict>\n</plist>\n");
  Check([PCXcodeProject setInfoValue:@"2.0 <beta>" forKey:@"CFBundleShortVersionString" inFile:info error:&error]
        && [PCXcodeProject setInfoValue:@"Sample & Co" forKey:@"CFBundleDisplayName" inFile:info error:&error]
        && [PCXcodeProject setInfoValue:nil forKey:@"CFBundleVersion" inFile:info error:&error], error);
  text = [NSString stringWithContentsOfFile:info encoding:NSUTF8StringEncoding error:NULL];
  Check([text isEqual:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\">\n<dict>\n"
         "\t<key>CFBundleShortVersionString</key>\n\t<string>2.0 &lt;beta&gt;</string>\n"
         "\t<key>CFBundleDisplayName</key>\n\t<string>Sample &amp; Co</string>\n</dict>\n</plist>\n"],
        [NSString stringWithFormat:@"Info.plist edited in place:\n%@", text]);
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

static void TestFileTargetMembership(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                    [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Membership.xcodeproj"];
  NSString *pbx = [bundle stringByAppendingPathComponent:@"project.pbxproj"];
  NSString *source = [root stringByAppendingPathComponent:@"Sources/Shared.swift"];
  NSString *interface = [root stringByAppendingPathComponent:@"Base.lproj/Window.xib"];
  NSString *synchronized = [root stringByAppendingPathComponent:@"Modern/Nested/Shared file.swift"];
  NSString *error = nil;
  NSString *fixture = @"// !$*UTF8*$!\n{rootObject=PROJ;objects={\n"
    "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP,TESTS,TOOLS);};\n"
    "APP={isa=PBXNativeTarget;name=Sample;buildPhases=(APP_SOURCES);fileSystemSynchronizedGroups=(SYNC);};\n"
    "TESTS={isa=PBXNativeTarget;name=Tests;buildPhases=(TEST_SOURCES);};\n"
    "TOOLS={isa=PBXAggregateTarget;name=Tools;};\n"
    "APP_SOURCES={isa=PBXSourcesBuildPhase;files=(EXISTING /* Keep this comment */);};\n"
    "EXISTING={isa=PBXBuildFile;fileRef=SOURCE;settings={COMPILER_FLAGS=\"-D ORIGINAL\";};};\n"
    "TEST_SOURCES={isa=PBXSourcesBuildPhase;files=(OTHER /* Keep this too */,);};\n"
    "OTHER={isa=PBXBuildFile;fileRef=UTILITY;};\n"
    "SOURCE={isa=PBXFileReference;path=Sources/Shared.swift;sourceTree=\"<group>\";};\n"
    "UTILITY={isa=PBXFileReference;path=Helper.swift;sourceTree=\"<group>\";};\n"
    "LEXER={isa=PBXFileReference;lastKnownFileType=sourcecode.lex;path=scan.lm;sourceTree=\"<group>\";};\n"
    "ROOT={isa=PBXGroup;children=(SOURCE,UTILITY,LEXER,VARIANT,SYNC);sourceTree=\"<group>\";};\n"
    "VARIANT={isa=PBXVariantGroup;name=Window.xib;children=(BASE,DE);sourceTree=\"<group>\";};\n"
    "BASE={isa=PBXFileReference;path=Base.lproj/Window.xib;sourceTree=\"<group>\";};\n"
    "DE={isa=PBXFileReference;path=de.lproj/Window.xib;sourceTree=\"<group>\";};\n"
    "SYNC={isa=PBXFileSystemSynchronizedRootGroup;path=Modern;sourceTree=\"<group>\";exceptions=(EXC);};\n"
    "EXC={isa=PBXFileSystemSynchronizedBuildFileExceptionSet;target=APP;membershipExceptions=(Hidden.swift);};\n"
    "};}\n";

  Write(root, @"Membership.xcodeproj/project.pbxproj", fixture);
  Write(root, @"Sources/Shared.swift", @"// shared");
  Write(root, @"Helper.swift", @"// other source");
  Write(root, @"Base.lproj/Window.xib", @"<document/>");
  Write(root, @"de.lproj/Window.xib", @"<document/>");
  Write(root, @"Modern/Nested/Shared file.swift", @"// synchronized");
  NSArray *(^membership)(NSString *) = ^NSArray *(NSString *path) {
    return [[PCXcodeProject targetMembershipOfFile:path inProjectAtPath:bundle] valueForKey:@"Member"];
  };
  NSDictionary *(^objects)(void) = ^NSDictionary *{
    return [NSDictionary dictionaryWithContentsOfFile:pbx][@"objects"];
  };

  Check([membership(source) isEqual:@[@YES, @NO]], @"explicit source belongs only to the app");
  Check([PCXcodeProject setFile:source member:YES ofTarget:@"TESTS" inProjectAtPath:bundle error:&error], error);
  Check([membership(source) isEqual:@[@YES, @YES]], @"a file can belong to both targets");
  Check([objects()[@"TEST_SOURCES"][@"files"] count] == 2, @"adding a source preserves another build entry");
  NSString *afterAdd = [NSString stringWithContentsOfFile:pbx encoding:NSUTF8StringEncoding error:NULL];
  Check([PCXcodeProject setFile:source member:YES ofTarget:@"TESTS" inProjectAtPath:bundle error:&error]
        && [[NSString stringWithContentsOfFile:pbx encoding:NSUTF8StringEncoding error:NULL] isEqual:afterAdd],
        @"repeating the same edit leaves the file byte for byte");
  Check([PCXcodeProject setFile:source member:NO ofTarget:@"TESTS" inProjectAtPath:bundle error:&error], error);
  Check([membership(source) isEqual:@[@YES, @NO]]
        && [objects()[@"TEST_SOURCES"][@"files"] isEqual:@[@"OTHER"]]
        && [objects()[@"EXISTING"][@"settings"][@"COMPILER_FLAGS"] isEqual:@"-D ORIGINAL"],
        @"removing membership preserves the original target and its compiler flags");
  NSString *afterRemove = [NSString stringWithContentsOfFile:pbx encoding:NSUTF8StringEncoding error:NULL];
  Check([afterRemove containsString:@"OTHER /* Keep this too */"] && [afterRemove containsString:@"EXISTING /* Keep this comment */"],
        @"unrelated project comments survive membership edits");

  NSString *lexer = [root stringByAppendingPathComponent:@"scan.lm"];
  Write(root, @"scan.lm", @"%%\n");
  Check([PCXcodeProject setFile:lexer member:YES ofTarget:@"TESTS" inProjectAtPath:bundle error:&error], error);
  Check([membership(lexer) isEqual:@[@NO, @YES]] && [objects()[@"TEST_SOURCES"][@"files"] count] == 2,
        @"a lex file is compiled, not copied as a resource");
  Check([PCXcodeProject setFile:lexer member:NO ofTarget:@"TESTS" inProjectAtPath:bundle error:&error]
        && [objects()[@"TEST_SOURCES"][@"files"] isEqual:@[@"OTHER"]], error);

  Check([PCXcodeProject setFile:interface member:YES ofTarget:@"APP" inProjectAtPath:bundle error:&error], error);
  Check([membership([root stringByAppendingPathComponent:@"de.lproj/Window.xib"]) isEqual:@[@YES, @NO]],
        @"a localized interface is added as a variant group");

  Check([membership(synchronized) isEqual:@[@YES, @NO]], @"synchronized membership inherits the folder's targets");
  Check([PCXcodeProject setFile:synchronized member:NO ofTarget:@"APP" inProjectAtPath:bundle error:&error]
        && [PCXcodeProject setFile:synchronized member:YES ofTarget:@"TESTS" inProjectAtPath:bundle error:&error], error);
  Check([membership(synchronized) isEqual:@[@NO, @YES]], @"file exceptions can exclude from one target and include in another");
  Check([objects()[@"EXC"][@"membershipExceptions"] containsObject:@"Hidden.swift"],
        @"synchronized edits preserve existing exceptions");
  Check([PCXcodeProject setFile:synchronized member:YES ofTarget:@"APP" inProjectAtPath:bundle error:&error]
        && [PCXcodeProject setFile:synchronized member:NO ofTarget:@"TESTS" inProjectAtPath:bundle error:&error]
        && [membership(synchronized) isEqual:@[@YES, @NO]], @"removing exceptions restores the folder defaults");
  Check([PCXcodeProject targetMembershipOfFile:[root stringByAppendingPathComponent:@"outside.m"] inProjectAtPath:bundle] == nil,
        @"files without a project reference have no target membership");

  /* Several files at once, as the inspector changes a multiple selection. */
  NSString *helper = [root stringByAppendingPathComponent:@"Helper.swift"];
  NSString *outside = [root stringByAppendingPathComponent:@"outside.m"];
  NSArray *several = [PCXcodeProject targetMembershipOfFiles:@[source, helper, outside] inProjectAtPath:bundle];
  Check([several count] == 3 && [[several[0] valueForKey:@"Member"] isEqual:@[@YES, @NO]]
        && [[several[1] valueForKey:@"Member"] isEqual:@[@NO, @YES]] && several[2] == [NSNull null],
        @"membership of several files reads each one, NSNull for a file outside the project");
  Check([PCXcodeProject setFiles:@[source, helper] member:YES ofTarget:@"APP" inProjectAtPath:bundle error:&error]
        && [membership(source) isEqual:@[@YES, @NO]] && [membership(helper) isEqual:@[@YES, @YES]], error);
  NSString *beforeFailure = [NSString stringWithContentsOfFile:pbx encoding:NSUTF8StringEncoding error:NULL];
  Check(![PCXcodeProject setFiles:@[source, outside] member:NO ofTarget:@"APP" inProjectAtPath:bundle error:&error]
        && [[NSString stringWithContentsOfFile:pbx encoding:NSUTF8StringEncoding error:NULL] isEqual:beforeFailure],
        @"a file that can't change leaves the others unchanged too");
  Check([PCXcodeProject setFiles:@[source, helper] member:NO ofTarget:@"APP" inProjectAtPath:bundle error:&error]
        && [membership(source) isEqual:@[@NO, @NO]] && [membership(helper) isEqual:@[@NO, @YES]]
        && objects()[@"EXISTING"] == nil, error ?: @"removing several files removes their build entries");
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

/* Edit → Convert → To XIB...: the interfaces of a project, without the
 * copies in build products, and their XIBs as gorm2xib writes them. */
static void TestConvertToXIB(void)
{
  NSFileManager *fm = [NSFileManager defaultManager];
  NSString      *repository = [[[NSString stringWithUTF8String:__FILE__]
                                stringByDeletingLastPathComponent]
                               stringByDeletingLastPathComponent];
  NSString      *gorm = [repository stringByAppendingPathComponent:@"Tests/Gorm/Framework/English.lproj/NewFile.gorm"];
  NSString      *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [[NSProcessInfo processInfo] globallyUniqueString]];
  NSArray       *places = @[@"English.lproj/Main.gorm", @"Sub/Panel.gorm", @"build/Copy.gorm",
                            @"obj/Copy.gorm", @".hidden/Copy.gorm", @"App.app/Contents/Resources/Copy.gorm",
                            @"Editor.editor/Resources/Copy.gorm"];
  NSArray       *found;
  NSArray       *warnings = nil;
  NSString      *error = nil;
  NSString      *xib;

  for (NSString *place in places)
  {
    NSString *target = [root stringByAppendingPathComponent:place];
    [fm createDirectoryAtPath:[target stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES attributes:nil error:NULL];
    Check([fm copyItemAtPath:gorm toPath:target error:NULL], place);
  }
  Write(root, @"App.app/Contents/Info.plist", @"{}");
  Write(root, @"Editor.editor/Resources/Info-gnustep.plist", @"{}");
  [fm createDirectoryAtPath:[root stringByAppendingPathComponent:@"Empty.gorm"]
withIntermediateDirectories:YES attributes:nil error:NULL];

  found = [PCGormXIBWriter gormInterfacesInDirectory:root];
  Check([found isEqual:(@[[root stringByAppendingPathComponent:@"English.lproj/Main.gorm"],
                          [root stringByAppendingPathComponent:@"Sub/Panel.gorm"]])],
        [NSString stringWithFormat:@"interfaces without build products, bundles and hidden folders: %@", found]);
  xib = [PCGormXIBWriter XIBPathForGorm:[found objectAtIndex:1]];
  Check([xib isEqual:[root stringByAppendingPathComponent:@"Sub/Panel.xib"]], @"XIB next to its .gorm");
  Check([PCGormXIBWriter writeXIBForGormAtPath:[found objectAtIndex:1] toPath:xib
                                  toolsVersion:[PCGormXIBWriter interfaceBuilderVersion]
                                      warnings:&warnings error:&error], error);
  Check([warnings count] == 2, @"theme images that the XIB leaves out");
  if ([PCGormXIBWriter interfaceBuilderVersion])
  {
    Check([[NSData dataWithContentsOfFile:xib] isEqualToData:
           [NSData dataWithContentsOfFile:[repository stringByAppendingPathComponent:
                                           @"Tests/Gorm/Framework/English.lproj/NewFile.xib"]]],
          @"converted as gorm2xib converted ProjectCenter's interfaces");
  }
  Check(![PCGormXIBWriter writeXIBForGormAtPath:[root stringByAppendingPathComponent:@"Empty.gorm"]
                                         toPath:xib toolsVersion:nil warnings:NULL error:&error]
        && [error length], @"a .gorm without objects.gorm is not converted");
  [fm removeItemAtPath:root error:NULL];
}

/* A stand-in for ProjectCenter's parser (Modules/Parsers): it reports the
 * classes and methods of a text the way PCParser does, from a table. */
@interface TestCodeParser : NSObject <CodeParser>
{
  NSString *text;
}
@end

@implementation TestCodeParser
- (void)dealloc { [text release]; [super dealloc]; }
- (id)setString:(NSString *)aText { [text release]; text = [aText copy]; return self; }
static NSDictionary *TestParsed(NSString *text, NSString *name, NSString *nameText, NSString *bodyText, NSString *kindKey)
{
  NSRange nameRange = [text rangeOfString:nameText];
  NSRange bodyRange = bodyText ? [text rangeOfString:bodyText] : NSMakeRange(NSMaxRange(nameRange), 1);

  return [NSDictionary dictionaryWithObjectsAndKeys:name, [kindKey stringByAppendingString:@"Name"],
          NSStringFromRange(nameRange), [kindKey stringByAppendingString:@"NameRange"],
          NSStringFromRange(bodyRange), [kindKey stringByAppendingString:@"BodyRange"], nil];
}
- (NSArray *)classNames
{
  if ([text hasPrefix:@"// header"])
  {
    NSRange name = [text rangeOfString:@"GSPath : NSObject"];
    NSRange end = [text rangeOfString:@"@end" options:NSBackwardsSearch];

    return @[[NSDictionary dictionaryWithObjectsAndKeys:@"@GSPath:NSObject", @"ClassName",
              NSStringFromRange(name), @"ClassNameRange",
              NSStringFromRange(NSMakeRange(NSMaxRange(name), end.location - NSMaxRange(name))), @"ClassBodyRange", nil]];
  }
  return @[TestParsed(text, @"@GSPath()", @"GSPath ()", @"{\n  NSDate *_openDate;\n}\n@property BOOL open;\n", @"Class"),
           TestParsed(text, @"@GSPath", @"GSPath\n", @"\n- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed\n{\n  return [self init];\n}\n", @"Class"),
           TestParsed(text, @"@GSPath(Drawing)", @"GSPath (Drawing)", @"\n- (void)draw\n{\n  [self close];\n}\n", @"Class")];
}
- (NSArray *)methodNames
{
  if ([text hasPrefix:@"// header"])
    return @[TestParsed(text, @"-initWithNodes:nodesclosed:closed", @"- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed", nil, @"Method"),
             TestParsed(text, @"-close", @"- (void)close", nil, @"Method"),
             TestParsed(text, @"-moveTo:pt", @"- (void)moveTo:(int)pt", nil, @"Method")];
  return @[TestParsed(text, @"-initWithNodes:nodesclosed:closed", @"- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed", @"{\n  return [self init];\n}", @"Method"),
           TestParsed(text, @"-draw", @"- (void)draw", @"{\n  [self close];\n}", @"Method")];
}
@end

/* Jump to Definition: the symbol at a place, and where it is defined. */
static void TestDefinitionFinder(void)
{
  NSString           *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [[NSProcessInfo processInfo] globallyUniqueString]];
  NSString           *header = @"// header\n@protocol GSPen <NSObject>\n- (void)moveTo:(int)pt;\n@end\n@protocol GSPen;\n"
                               @"@interface GSPath : NSObject <GSPen>\n{\n  NSMutableArray *_nodes; // the nodes, @property fake\n  @private\n"
                               @"  unsigned int _closed:1, _dirty:1;\n  void (*_callback)(int);\n}\n"
                               @"@property (nonatomic, strong) NSArray<NSString *> *nodes NS_AVAILABLE(10_10);\n"
                               @"@property (copy) void (^handler)(NSString *name);\n- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed;\n- (void)close;\n@end\n";
  NSString           *source = @"#import \"GSPath.h\"\n@interface GSPath () {\n  NSDate *_openDate;\n}\n@property BOOL open;\n@end\n@implementation GSPath\n- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed\n{\n  return [self init];\n}\n@end\n"
                               @"@implementation GSPath (Drawing)\n- (void)draw\n{\n  [self close];\n}\n@end\n";
  NSString           *use = @"x = [[GSPath alloc] initWithNodes:[a copy] closed:(b ? YES : NO)]; s = @selector(initWithNodes: closed:);";
  NSString           *headerPath = [root stringByAppendingPathComponent:@"GSPath.h"];
  NSString           *sourcePath = [root stringByAppendingPathComponent:@"GSPath.m"];
  TestCodeParser     *parser = [[[TestCodeParser alloc] init] autorelease];
  PCDefinitionFinder *finder = [[[PCDefinitionFinder alloc] initWithParser:parser] autorelease];
  NSArray            *files, *found;

  Check([[PCDefinitionFinder selectorOfDeclaration:@"- (instancetype)initWithNodes:(NSArray *)nodes closed:(BOOL)closed NS_DESIGNATED_INITIALIZER"]
         isEqual:@"initWithNodes:closed:"], @"selector of a declaration with an attribute");
  Check([[PCDefinitionFinder selectorOfDeclaration:@"+ (void)close"] isEqual:@"close"], @"unary selector");
  Check([[PCDefinitionFinder selectorOfDeclaration:@"+ (id)pathWithFormat:(NSString *)format, ..."] isEqual:@"pathWithFormat:"],
        @"variadic selector");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"closed:"].location + 2]
         isEqual:@"initWithNodes:closed:"], @"a keyword of a message is its selector");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"initWithNodes:["].location]
         isEqual:@"initWithNodes:closed:"], @"first keyword, with a nested message and a ?: argument");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"GSPath"].location + 1] isEqual:@"GSPath"],
        @"a receiver is its name");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"alloc"].location] isEqual:@"alloc"],
        @"unary message");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"copy"].location + 4] isEqual:@"copy"],
        @"at the end of a word");
  Check([[PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@"closed:)"].location]
         isEqual:@"initWithNodes:closed:"], @"@selector()");
  Check([[PCDefinitionFinder symbolInText:header atIndex:[header rangeOfString:@"closed:(BOOL)"].location]
         isEqual:@"initWithNodes:closed:"], @"a keyword of a declaration");
  Check([[PCDefinitionFinder symbolInText:header atIndex:[header rangeOfString:@"NSArray"].location] isEqual:@"NSArray"],
        @"a type in a declaration");
  Check([[PCDefinitionFinder symbolInText:header atIndex:[header rangeOfString:@"close;"].location] isEqual:@"close"],
        @"a unary declaration");
  Check([PCDefinitionFinder symbolInText:use atIndex:[use rangeOfString:@" = "].location + 1] == nil, @"no symbol at an operator");

  [[NSFileManager defaultManager] createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
  Write(root, @"GSPath.h", header);
  Write(root, @"GSPath.m", source);
  files = @[headerPath, sourcePath, [root stringByAppendingPathComponent:@"Missing.m"],
            [root stringByAppendingPathComponent:@"Notes.txt"]];

  found = [finder definitionsOfSymbol:@"GSPath" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:(@[@"@interface GSPath", @"@interface GSPath ()", @"@implementation GSPath",
                                                          @"@implementation GSPath (Drawing)"])],
        [NSString stringWithFormat:@"class: interface, implementation, category: %@", [found valueForKey:PCDefinitionTitle]]);
  Check([[[found objectAtIndex:0] objectForKey:PCDefinitionFile] isEqual:headerPath]
        && [[[found objectAtIndex:0] objectForKey:PCDefinitionLine] intValue] == 6
        && NSEqualRanges(NSRangeFromString([[found objectAtIndex:0] objectForKey:PCDefinitionRange]),
                         NSMakeRange([header rangeOfString:@"GSPath :"].location, 6)), @"class name's file, line and range");
  found = [finder definitionsOfSymbol:@"initWithNodes:closed:" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:(@[@"-[GSPath initWithNodes:closed:]", @"-[GSPath initWithNodes:closed:]"])]
        && [[[found objectAtIndex:0] objectForKey:PCDefinitionFile] isEqual:sourcePath], @"method: implementation first");
  found = [finder definitionsOfSymbol:@"closed" inFiles:files texts:nil];
  Check([found count] == 2, @"a keyword alone finds the selectors that have it");
  found = [finder definitionsOfSymbol:@"GSPen" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:@[@"@protocol GSPen"]]
        && [[[found objectAtIndex:0] objectForKey:PCDefinitionLine] intValue] == 2, @"protocol, not its forward declaration");
  found = [finder definitionsOfSymbol:@"moveTo:" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:@[@"-[GSPen moveTo:]"]], @"protocol method");
  found = [finder definitionsOfSymbol:@"draw" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:@[@"-[GSPath(Drawing) draw]"]], @"category method");
  found = [finder definitionsOfSymbol:@"GSPath" inFiles:@[sourcePath]
                                texts:@{sourcePath: [@"\n\n" stringByAppendingString:source]}];
  Check([[[found objectAtIndex:0] objectForKey:PCDefinitionLine] intValue] == 4, @"an editor's unsaved text");
  Check([[finder definitionsOfSymbol:@"Unknown" inFiles:files texts:nil] count] == 0, @"nothing found");
  found = [finder definitionsOfSymbol:@"_nodes" inFiles:files texts:nil];
  Check([[found valueForKey:PCDefinitionTitle] isEqual:(@[@"GSPath->_nodes", @"@property GSPath.nodes"])]
        && [[[found objectAtIndex:0] objectForKey:PCDefinitionLine] intValue] == 8,
        [NSString stringWithFormat:@"instance variable, and the property it may belong to: %@", [found valueForKey:PCDefinitionTitle]]);
  for (NSString *symbol in @[@"nodes", @"setNodes:"])
    Check([[[finder definitionsOfSymbol:symbol inFiles:files texts:nil] valueForKey:PCDefinitionTitle]
           isEqual:@[@"@property GSPath.nodes"]], [@"property, generic type and attribute: " stringByAppendingString:symbol]);
  Check([[[finder definitionsOfSymbol:@"handler" inFiles:files texts:nil] valueForKey:PCDefinitionTitle]
         isEqual:@[@"@property GSPath.handler"]], @"block property");
  for (NSString *symbol in @[@"_closed", @"_dirty", @"_callback"])
    Check([[[finder definitionsOfSymbol:symbol inFiles:files texts:nil] valueForKey:PCDefinitionTitle]
           isEqual:@[[@"GSPath->" stringByAppendingString:symbol]]], [@"bit fields and function pointers: " stringByAppendingString:symbol]);
  Check([[[finder definitionsOfSymbol:@"_openDate" inFiles:files texts:nil] valueForKey:PCDefinitionTitle]
         isEqual:@[@"GSPath->_openDate"]], @"instance variable of a class extension");
  Check([[[finder definitionsOfSymbol:@"open" inFiles:files texts:nil] valueForKey:PCDefinitionTitle]
         isEqual:@[@"@property GSPath.open"]], @"property of a class extension");
  Check([[finder definitionsOfSymbol:@"fake" inFiles:files texts:nil] count] == 0
        && [[finder definitionsOfSymbol:@"private" inFiles:files texts:nil] count] == 0, @"comments and @private are no variables");
  Check([[PCDefinitionFinder symbolInText:@"x = self.nodes;" atIndex:11] isEqual:@"nodes"], @"dot syntax");
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

static NSString *SchemeXML(NSString *target, NSString *run, NSString *archive, BOOL runnable)
{
  NSString *reference = [NSString stringWithFormat:@"<BuildableReference BuildableIdentifier=\"primary\" "
                         "BlueprintName=\"%@\" ReferencedContainer=\"container:Sample.xcodeproj\"/>", target];

  return [NSString stringWithFormat:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Scheme version=\"1.7\">"
          "<BuildAction><BuildActionEntries><BuildActionEntry buildForRunning=\"YES\" buildForTesting=\"YES\">%@"
          "</BuildActionEntry></BuildActionEntries></BuildAction>"
          "<TestAction buildConfiguration=\"Debug\"/><LaunchAction buildConfiguration=\"%@\">%@</LaunchAction>"
          "<ProfileAction buildConfiguration=\"Release\"/><AnalyzeAction buildConfiguration=\"Debug\"/>"
          "<ArchiveAction buildConfiguration=\"%@\"/></Scheme>",
          reference, run,
          (runnable ? [NSString stringWithFormat:@"<BuildableProductRunnable>%@</BuildableProductRunnable>", reference] : @""),
          archive];
}

/* A project without an application target opens with its tool, else its
 * framework or library; one with only tests doesn't open. */
static void TestProjectWithoutApplication(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Kit.xcodeproj"];
  NSString *error = nil;
  NSDictionary *dict;
  NSString *(^project)(NSString *) = ^NSString *(NSString *targets) {
    return [NSString stringWithFormat:@"{objectVersion=77; rootObject=P; objects={"
            "P={isa=PBXProject;mainGroup=ROOT;targets=(%@);buildConfigurationList=L;};"
            "L={isa=XCConfigurationList;buildConfigurations=(D);};D={isa=XCBuildConfiguration;name=Debug;buildSettings={};};"
            "TESTS={isa=PBXNativeTarget;name=KitTests;productType=\"com.apple.product-type.bundle.unit-test\";};"
            "FW={isa=PBXNativeTarget;name=Kit;productType=\"com.apple.product-type.framework\";};"
            "LIB={isa=PBXNativeTarget;name=libKit;productType=\"com.apple.product-type.library.static\";};"
            "TOOL={isa=PBXNativeTarget;name=kitutil;productType=\"com.apple.product-type.tool\";};"
            "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}", targets];
  };

  Write(root, @"Kit.xcodeproj/project.pbxproj", project(@"TESTS,FW,LIB,TOOL"));
  dict = [PCXcodeProject projectAtPath:bundle error:&error];
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"kitutil"],
        [NSString stringWithFormat:@"a framework project opens with its tool: %@ %@", [dict objectForKey:@"XCODE_TARGET"], error]);
  Write(root, @"Kit.xcodeproj/project.pbxproj", project(@"TESTS,LIB,FW"));
  dict = [PCXcodeProject projectAtPath:bundle error:&error];
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"Kit"],
        [NSString stringWithFormat:@"else with its framework: %@ %@", [dict objectForKey:@"XCODE_TARGET"], error]);
  Write(root, @"Kit.xcodeproj/project.pbxproj", project(@"TESTS"));
  Check([PCXcodeProject projectAtPath:bundle error:&error] == nil && [error rangeOfString:@"only tests"].location != NSNotFound,
        [NSString stringWithFormat:@"a project with only tests doesn't open: %@", error]);
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

/* A referenced project's schemes are listed after the project's own, as in
 * Xcode's scheme menu, and a target only tested by a scheme gets none. */
static void TestSubprojectSchemes(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Main.xcodeproj"];
  NSString *subUser = [NSString stringWithFormat:@"Sub/Sub.xcodeproj/xcuserdata/%@.xcuserdatad/xcschemes", NSUserName()];
  NSArray  *schemes;
  NSDictionary *kit = nil, *helper = nil;

  Write(root, @"Main.xcodeproj/project.pbxproj", @"// !$*UTF8*$!\n{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP,TESTS);buildConfigurationList=PLIST;};"
        "PLIST={isa=XCConfigurationList;buildConfigurations=(PDEBUG);};"
        "PDEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={};};"
        "APP={isa=PBXNativeTarget;name=App;productType=\"com.apple.product-type.application\";};"
        "TESTS={isa=PBXNativeTarget;name=AppTests;productType=\"com.apple.product-type.bundle.unit-test\";};"
        "ROOT={isa=PBXGroup;children=(SUBREF);sourceTree=\"<group>\";};"
        "SUBREF={isa=PBXFileReference;lastKnownFileType=\"wrapper.pb-project\";path=Sub/Sub.xcodeproj;sourceTree=\"<group>\";};};}");
  Write(root, @"Main.xcodeproj/xcshareddata/xcschemes/App.xcscheme",
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Scheme version=\"1.7\"><BuildAction><BuildActionEntries>"
        "<BuildActionEntry buildForRunning=\"YES\"><BuildableReference BlueprintIdentifier=\"APP\" BlueprintName=\"App\" "
        "ReferencedContainer=\"container:Main.xcodeproj\"/></BuildActionEntry></BuildActionEntries></BuildAction>"
        "<TestAction buildConfiguration=\"Debug\"><Testables><TestableReference><BuildableReference BlueprintIdentifier=\"TESTS\" "
        "BlueprintName=\"AppTests\" ReferencedContainer=\"container:Main.xcodeproj\"/></TestableReference></Testables></TestAction>"
        "<LaunchAction buildConfiguration=\"Debug\"/></Scheme>");
  Write(root, @"Sub/Sub.xcodeproj/project.pbxproj", @"// !$*UTF8*$!\n{objectVersion=77; rootObject=SPROJ; objects={"
        "SPROJ={isa=PBXProject;mainGroup=SROOT;targets=(KIT,HELPER,SAPP);buildConfigurationList=SLIST;};"
        "SLIST={isa=XCConfigurationList;buildConfigurations=(SDEBUG);};"
        "SDEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={};};"
        "KIT={isa=PBXNativeTarget;name=Kit;productType=\"com.apple.product-type.framework\";};"
        "HELPER={isa=PBXNativeTarget;name=Helper;productType=\"com.apple.product-type.tool\";};"
        "SAPP={isa=PBXNativeTarget;name=App;productType=\"com.apple.product-type.application\";};"
        "SROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  Write(root, @"Sub/Sub.xcodeproj/xcshareddata/xcschemes/Kit.xcscheme",
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Scheme version=\"1.7\"><BuildAction><BuildActionEntries>"
        "<BuildActionEntry buildForRunning=\"YES\"><BuildableReference BlueprintIdentifier=\"KIT\" BlueprintName=\"Kit\" "
        "ReferencedContainer=\"container:Sub.xcodeproj\"/></BuildActionEntry></BuildActionEntries></BuildAction>"
        "<LaunchAction buildConfiguration=\"Debug\"/></Scheme>");
  Write(root, [subUser stringByAppendingPathComponent:@"xcschememanagement.plist"],
        @"{SchemeUserState={\"Helper.xcscheme_^#shared#^_\"={orderHint=0;};\"Kit.xcscheme_^#shared#^_\"={orderHint=1;};};}");

  schemes = [PCXcodeProject schemesOfProjectAtPath:bundle];
  Check([[schemes valueForKey:@"Name"] isEqual:(@[@"App", @"Helper", @"Kit"])],
        [NSString stringWithFormat:@"the project's schemes, then the subproject's in its own order, without a "
         "second App and without one for the test target: %@", [schemes valueForKey:@"Name"]]);
  for (NSDictionary *scheme in schemes)
  {
    if ([[scheme objectForKey:@"Name"] isEqual:@"Kit"]) kit = scheme;
    if ([[scheme objectForKey:@"Name"] isEqual:@"Helper"]) helper = scheme;
  }
  Check([[[[kit objectForKey:@"BuildReferences"] lastObject] objectForKey:@"Project"] isEqual:@"Sub/Sub.xcodeproj"]
        && [[kit objectForKey:@"Container"] isEqual:@"Sub/Sub.xcodeproj"]
        && [[[helper objectForKey:@"RunReference"] objectForKey:@"Project"] isEqual:@"Sub/Sub.xcodeproj"]
        && [[helper objectForKey:@"Implicit"] boolValue],
        [NSString stringWithFormat:@"a subproject's targets are found relative to the project: %@ %@", kit, helper]);

  /* A scheme added to the subproject appears. */
  Write(root, @"Sub/Sub.xcodeproj/xcshareddata/xcschemes/Extra.xcscheme",
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Scheme version=\"1.7\"><BuildAction><BuildActionEntries>"
        "<BuildActionEntry buildForRunning=\"YES\"><BuildableReference BlueprintIdentifier=\"KIT\" BlueprintName=\"Kit\" "
        "ReferencedContainer=\"container:Sub.xcodeproj\"/></BuildActionEntry></BuildActionEntries></BuildAction></Scheme>");
  [[NSFileManager defaultManager] setAttributes:@{NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:5]}
                                   ofItemAtPath:[root stringByAppendingPathComponent:@"Sub/Sub.xcodeproj/xcshareddata/xcschemes"]
                                          error:NULL];
  Check([[[PCXcodeProject schemesOfProjectAtPath:bundle] valueForKey:@"Name"] containsObject:@"Extra"],
        @"a scheme added to the subproject is read again");
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

/* Schemes as Xcode lists them, and the scheme, configuration and destination
 * that the toolbar chooses for xcodebuild. */
static void TestBuildSelection(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSString *user = [NSString stringWithFormat:@"Sample.xcodeproj/xcuserdata/%@.xcuserdatad/xcschemes", NSUserName()];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  id savedDefault = [[defaults objectForKey:@"PCXcodeBuildSelections"] retain];

  Write(root, @"Sample.xcodeproj/project.pbxproj", @"// !$*UTF8*$!\n{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP,LIB,TOOL,HIDDEN);buildConfigurationList=PLIST;};"
        "PLIST={isa=XCConfigurationList;buildConfigurations=(PDEBUG,PRELEASE);defaultConfigurationName=Release;};"
        "PDEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={GCC_PREPROCESSOR_DEFINITIONS=(\"DEBUG=1\",\"COMMON=3\");};};"
        "PRELEASE={isa=XCBuildConfiguration;name=Release;buildSettings={GCC_PREPROCESSOR_DEFINITIONS=(\"COMMON=3\");};};"
        "APP={isa=PBXNativeTarget;name=App;productType=\"com.apple.product-type.application\";buildConfigurationList=APP_CONFIGS;};"
        "APP_CONFIGS={isa=XCConfigurationList;buildConfigurations=(APP_DEBUG,APP_RELEASE);};"
        "APP_DEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={GCC_PREPROCESSOR_DEFINITIONS=(\"$(inherited)\",\"APP_ONLY=2\");OTHER_CFLAGS=\"-DFLAG=4 -UCOMMON\";};};"
        "APP_RELEASE={isa=XCBuildConfiguration;name=Release;buildSettings={};};"
        "LIB={isa=PBXNativeTarget;name=Lib;productType=\"com.apple.product-type.framework\";};"
        "TOOL={isa=PBXNativeTarget;name=Tool;productType=\"com.apple.product-type.tool\";};"
        "HIDDEN={isa=PBXAggregateTarget;name=Hidden;};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  Write(root, @"Sample.xcodeproj/xcshareddata/xcschemes/App.xcscheme", SchemeXML(@"App", @"Debug", @"Release", YES));
  Write(root, [user stringByAppendingPathComponent:@"Lib Release.xcscheme"], SchemeXML(@"Lib", @"Release", @"Release", NO));
  Write(root, [user stringByAppendingPathComponent:@"xcschememanagement.plist"],
        @"{SchemeUserState={\"Lib Release.xcscheme\"={orderHint=0;};\"App.xcscheme_^#shared#^_\"={orderHint=1;};"
        "\"Hidden.xcscheme_^#shared#^_\"={isShown=0;};};}");

  NSArray *schemes = [PCXcodeProject schemesOfProjectAtPath:bundle];
  Check([[schemes valueForKey:@"Name"] isEqual:(@[@"Lib Release", @"App", @"Tool"])],
        [NSString stringWithFormat:@"schemes in the user's order, one made for each target without one, hidden ones left out: %@",
         [schemes valueForKey:@"Name"]]);
  NSDictionary *app = [schemes objectAtIndex:1];
  NSDictionary *lib = [schemes objectAtIndex:0];
  NSDictionary *tool = [schemes objectAtIndex:2];
  Check([[app objectForKey:@"Targets"] isEqual:@[@"App"]] && [[app objectForKey:@"RunTarget"] isEqual:@"App"]
        && [[app objectForKey:@"Shared"] boolValue] && ![[app objectForKey:@"Implicit"] boolValue], @"shared scheme");
  Check([[[app objectForKey:@"Configurations"] objectForKey:@"Run"] isEqual:@"Debug"]
        && [[[app objectForKey:@"Configurations"] objectForKey:@"Archive"] isEqual:@"Release"], @"configuration for each action");
  Check(![[lib objectForKey:@"Shared"] boolValue] && [lib objectForKey:@"RunTarget"] == nil
        && [[[lib objectForKey:@"Configurations"] objectForKey:@"Run"] isEqual:@"Release"], @"user scheme without a runnable");
  Check([[tool objectForKey:@"Implicit"] boolValue] && [[tool objectForKey:@"RunTarget"] isEqual:@"Tool"]
        && [[[tool objectForKey:@"Configurations"] objectForKey:@"Run"] isEqual:@"Debug"]
        && [[[tool objectForKey:@"Configurations"] objectForKey:@"Archive"] isEqual:@"Release"], @"implicit scheme for a tool");
  Check([[PCXcodeProject configurationsOfProjectAtPath:bundle] isEqual:(@[@"Debug", @"Release"])], @"project configurations");
  NSArray *destinations = [PCXcodeProject runDestinations];
#ifdef __APPLE__
  Check([[[destinations objectAtIndex:0] objectForKey:@"Name"] isEqual:@"My Mac"]
        && [[[destinations lastObject] objectForKey:@"BuildOnly"] boolValue]
        && [[[destinations lastObject] objectForKey:@"Destination"] isEqual:@"generic/platform=macOS"], @"run destinations");
#else
  Check([destinations count] == 1 && [[[destinations firstObject] objectForKey:@"GNUstep"] boolValue]
        && ![[[destinations firstObject] objectForKey:@"BuildOnly"] boolValue], @"local GNUstep run destination");
#endif

  NSError *error = nil;
  NSString *problem = nil;
  NSDictionary *dict = [PCXcodeProject projectAtPath:bundle error:&problem];
  Check(dict != nil, problem);
  [defaults removeObjectForKey:@"PCXcodeBuildSelections"];
  NSDictionary *selection = [PCXcodeProject buildSelectionForProject:dict];
  Check([[[selection objectForKey:@"Scheme"] objectForKey:@"Name"] isEqual:@"App"]
        && [[selection objectForKey:@"Configuration"] isEqual:@"Debug"]
        && [[selection objectForKey:@"Destination"] isEqual:[destinations firstObject]],
        @"default selection: the application's scheme, its Run configuration and the local destination");
  NSDictionary *conditions = [PCXcodeProject conditionalCompilerSettingsForFile:@"main.m" inProject:dict atPath:bundle][@"Definitions"];
  Check([conditions[@"DEBUG"] isEqual:@"1"] && [conditions[@"APP_ONLY"] isEqual:@"2"]
        && [conditions[@"FLAG"] isEqual:@"4"] && conditions[@"COMMON"] == [NSNull null],
        @"conditional highlighting uses inherited target settings and compiler flags");
  NSArray *arguments = [PCXcodeProject xcodebuildArgumentsForProject:dict action:@"build"
                                                           selection:selection knownSchemes:@[@"App"]];
  NSMutableArray *expected = [NSMutableArray arrayWithArray:@[@"-project", bundle, @"-scheme", @"App", @"-configuration", @"Debug"]];
  NSString *destinationArgument = [[destinations firstObject] objectForKey:@"Destination"];
  if (destinationArgument) [expected addObjectsFromArray:@[@"-destination", destinationArgument]];
  [expected addObjectsFromArray:@[@"-quiet", @"build"]];
  Check([arguments isEqual:expected], [NSString stringWithFormat:@"xcodebuild arguments for a scheme: %@", arguments]);

  [PCXcodeProject selectScheme:@"Tool" configuration:nil destination:nil forProject:dict];
  [PCXcodeProject selectScheme:nil configuration:@"Release" destination:nil forProject:dict];
  selection = [PCXcodeProject buildSelectionForProject:dict];
  Check([[[selection objectForKey:@"Scheme"] objectForKey:@"Name"] isEqual:@"Tool"]
        && [[selection objectForKey:@"Configuration"] isEqual:@"Release"], @"scheme and configuration chosen");
  conditions = [PCXcodeProject conditionalCompilerSettingsForFile:@"main.m" inProject:dict atPath:bundle][@"Definitions"];
  Check(conditions[@"DEBUG"] == [NSNull null] && [conditions[@"COMMON"] isEqual:@"3"], @"conditional highlighting follows configuration changes");
  arguments = [PCXcodeProject xcodebuildArgumentsForProject:dict action:@"clean"
                                                  selection:selection knownSchemes:@[@"App"]];
  Check([[arguments subarrayWithRange:NSMakeRange(2, 4)] isEqual:(@[@"-target", @"Tool", @"-configuration", @"Release"])]
        && [[arguments lastObject] isEqual:@"clean"], @"a scheme xcodebuild doesn't know builds its target");
  [PCXcodeProject selectScheme:@"App" configuration:nil destination:nil forProject:dict];
  Check([[[PCXcodeProject buildSelectionForProject:dict] objectForKey:@"Configuration"] isEqual:@"Debug"],
        @"each scheme keeps its own configuration");
  [PCXcodeProject selectScheme:@"Tool" configuration:@"Debug" destination:nil forProject:dict];
  Check([[[defaults objectForKey:@"PCXcodeBuildSelections"] objectForKey:bundle] objectForKey:@"Configurations"] != nil
        && [[[[defaults objectForKey:@"PCXcodeBuildSelections"] objectForKey:bundle] objectForKey:@"Configurations"] count] == 0,
        @"choosing the scheme's own configuration removes the override");
  Check([PCXcodeProject canRunProject:dict], @"a tool scheme runs at the local destination");

#ifdef __APPLE__
  [PCXcodeProject selectScheme:nil configuration:nil destination:@"Any Mac (arm64, x86_64)" forProject:dict];
  selection = [PCXcodeProject buildSelectionForProject:dict];
  Check(![PCXcodeProject canRunProject:dict], @"Any Mac only builds");
  arguments = [PCXcodeProject xcodebuildArgumentsForProject:dict action:@"build"
                                                  selection:selection knownSchemes:@[@"Tool"]];
  Check([arguments containsObject:@"generic/platform=macOS"], @"Any Mac destination for a scheme");
  arguments = [PCXcodeProject xcodebuildArgumentsForProject:dict action:@"build"
                                                  selection:selection knownSchemes:@[]];
  Check([arguments containsObject:@"ONLY_ACTIVE_ARCH=NO"] && ![arguments containsObject:@"-destination"],
        @"Any Mac without a scheme builds every architecture");
#endif
  [PCXcodeProject selectScheme:@"Lib Release" configuration:nil
                   destination:[[destinations firstObject] objectForKey:@"Name"] forProject:dict];
  Check(![PCXcodeProject canRunProject:dict], @"a scheme without a run target doesn't run");
  Check([[[PCXcodeProject buildSelectionForProject:dict] objectForKey:@"Configuration"] isEqual:@"Release"],
        @"the scheme's own Run configuration");

  /* A scheme removed in Xcode falls back to the application's. */
  [[NSFileManager defaultManager] removeItemAtPath:[root stringByAppendingPathComponent:user] error:&error];
  Check([[[[PCXcodeProject buildSelectionForProject:dict] objectForKey:@"Scheme"] objectForKey:@"Name"] isEqual:@"App"],
        @"a removed scheme falls back to the application's");

  if (savedDefault) [defaults setObject:savedDefault forKey:@"PCXcodeBuildSelections"];
  else [defaults removeObjectForKey:@"PCXcodeBuildSelections"];
  [savedDefault release];
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

/* Pin a subproject target and switch between two shared cross toolchains. */
static void TestManagedSchemesAndDestinations(void)
{
  NSString *root = [[NSTemporaryDirectory() stringByAppendingPathComponent:
    [[NSProcessInfo processInfo] globallyUniqueString]] stringByResolvingSymlinksInPath];
  NSString *project = [root stringByAppendingPathComponent:@"App.xcodeproj"];
  NSString *toolchains = [root stringByAppendingPathComponent:@"Toolchains"];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  NSArray *keys = @[@"PCManagedSchemes", @"PCXcodeBuildSelections"];
  NSMutableDictionary *saved = [NSMutableDictionary dictionary];
  NSFileManager *files = [NSFileManager defaultManager];
  for (NSString *key in keys)
  {
    [saved setObject:[defaults objectForKey:key] ?: [NSNull null] forKey:key];
    [defaults removeObjectForKey:key];
  }
  setenv("PROJECTCENTER_TOOLCHAINS", [toolchains fileSystemRepresentation], 1);

  Write(root, @"App.xcodeproj/project.pbxproj", @"{rootObject=P;objects={"
        "P={isa=PBXProject;targets=(APP);mainGroup=GROUP;buildConfigurationList=LIST;};"
        "GROUP={isa=PBXGroup;children=(DEPENDENCY);};"
        "DEPENDENCY={isa=PBXFileReference;path=\"Deps/Core.xcodeproj\";};"
        "LIST={buildConfigurations=(D);};D={name=Debug;buildSettings={};};"
        "APP={isa=PBXNativeTarget;name=App;productType=\"com.apple.product-type.application\";};};}");
  Write(root, @"Deps/Core.xcodeproj/project.pbxproj", @"{rootObject=P;objects={"
        "P={isa=PBXProject;targets=(LIB);mainGroup=GROUP;buildConfigurationList=LIST;};"
        "GROUP={isa=PBXGroup;children=();};"
        "LIST={buildConfigurations=(D);};D={name=Development;buildSettings={};};"
        "LIB={isa=PBXNativeTarget;name=Core;productType=\"com.apple.product-type.framework\";buildConfigurationList=LIST;};};}");

  NSString *debian = [toolchains stringByAppendingPathComponent:@"debian-trixie-arm64"];
  NSString *fedora = [toolchains stringByAppendingPathComponent:@"fedora-45-x86_64"];
  for (NSString *folder in @[debian, fedora])
  {
    NSString *header = [folder isEqual:debian] ? @"Debian trixie arm64 (aarch64-linux-gnu)"
                                             : @"Fedora 45 x86_64 (x86_64-redhat-linux)";
    Write(folder, @"GNUstep.sh", [NSString stringWithFormat:@"# to build for %@.\n", header]);
    Write(folder, @"sysroot/opt/gnustep/lib/libgnustep-gui.so", @"");
    for (NSString *tool in @[@"bin/clang", @"bin/gnustep-config"])
    {
      Write(folder, tool, @"#!/bin/sh\nexit 0\n");
      [files setAttributes:@{NSFilePosixPermissions:@0755}
              ofItemAtPath:[folder stringByAppendingPathComponent:tool] error:NULL];
    }
  }
  Check([[PCToolchain installations] count] == 2, @"discover existing cross toolchains without running their scripts");
  Check([PCToolchain beginBuildAtPath:debian] && ![PCToolchain beginSetupAtPath:debian],
        @"setup cannot update a toolchain being used");
  Check([PCToolchain beginSetupAtPath:fedora] && ![PCToolchain beginBuildAtPath:fedora],
        @"other installations are independent and builds wait for setup");
  [PCToolchain endBuildAtPath:debian];
  [PCToolchain endSetupAtPath:fedora];

  NSArray *groups = [PCXcodeProject schemeTargetGroupsAtPath:project];
  Check([groups count] == 2 && [[[PCXcodeProject toolbarSchemesAtPath:project] valueForKey:@"Name"]
                                 isEqual:(@[@"App", @"Core"])],
        @"a subproject's targets are in the picker, and in the toolbar with a scheme of their own, as in Xcode");
  NSDictionary *target = [[[groups lastObject] objectForKey:@"Targets"] firstObject];
  NSString *identifier = [PCXcodeProject saveSchemeNamed:@"Core Framework" target:target identifier:nil atPath:project];
  NSDictionary *metadata = @{@"XCODE_PROJECT_PATH":project, @"XCODE_TARGET":@"App"};
  [PCXcodeProject selectScheme:identifier configuration:nil destination:debian forProject:metadata];
  NSDictionary *selection = [PCXcodeProject buildSelectionForProject:metadata];
  Check([[selection objectForKey:@"Configuration"] isEqual:@"Development"] &&
        ![PCXcodeProject canRunProject:metadata], @"framework uses its owner's configuration and is build-only");
  NSString *firstBuild = [PCXcodeProject crossBuildDirectoryForProject:metadata];
  Check([[PCXcodeProject crossToolchainForProject:metadata] isEqual:debian] && [firstBuild length] > 0,
        @"cross destination resolves its chosen toolchain and product directory");
  NSArray *cross = [PCXcodeProject GNUstepBuildArgumentsForProject:metadata action:@"build"];
  NSUInteger ref = [cross indexOfObject:@"--target-reference"];
  Check(ref != NSNotFound && [[cross objectAtIndex:ref + 1] hasSuffix:@"Deps/Core.xcodeproj"]
        && [[cross objectAtIndex:ref + 2] isEqual:@"LIB"] && [cross containsObject:firstBuild],
        @"cross compiler receives the referenced project and target ID");
  Check(![cross containsObject:@"--desktop-entry"],
        @"a cross build doesn't register its application on this computer");
  [PCXcodeProject selectScheme:nil configuration:nil destination:fedora forProject:metadata];
  Check([[PCXcodeProject crossToolchainForProject:metadata] isEqual:fedora]
        && ![firstBuild isEqual:[PCXcodeProject crossBuildDirectoryForProject:metadata]],
        @"different toolchains use different output directories");
  [PCXcodeProject selectScheme:@"App" configuration:nil destination:nil forProject:metadata];
  Check([PCXcodeProject crossToolchainForProject:metadata] == nil, @"another scheme keeps its own destination");
#if !defined(__APPLE__) && !defined(_WIN32)
  {
    NSArray *hostBuild = [PCXcodeProject GNUstepBuildArgumentsForProject:metadata action:@"build"];
    NSArray *hostDescribe = [PCXcodeProject GNUstepBuildArgumentsForProject:metadata action:@"describe"];
    Check(hostBuild == nil
          || ([hostBuild containsObject:@"--desktop-entry"] && ![hostDescribe containsObject:@"--desktop-entry"]),
          [NSString stringWithFormat:@"a build for this computer registers its application with the desktop: %@", hostBuild]);
  }
#endif
  [PCXcodeProject selectScheme:identifier configuration:nil destination:nil forProject:metadata];
  Check([[PCXcodeProject crossToolchainForProject:metadata] isEqual:fedora], @"switching back restores the selected toolchain");
#ifdef __APPLE__
  [PCXcodeProject selectScheme:nil configuration:nil destination:@"My Mac" forProject:metadata];
  NSArray *native = [PCXcodeProject xcodebuildArgumentsForProject:metadata action:@"build"
                selection:[PCXcodeProject buildSelectionForProject:metadata] knownSchemes:@[@"Core Framework"]];
  Check([[native objectAtIndex:1] hasSuffix:@"Deps/Core.xcodeproj"] && [native containsObject:@"Core"],
        @"pinned native framework builds in its owning project");
#endif
  [PCXcodeProject selectScheme:nil configuration:nil destination:fedora forProject:metadata];
  [files removeItemAtPath:fedora error:NULL];
  selection = [PCXcodeProject buildSelectionForProject:metadata];
  Check([[[selection objectForKey:@"Destination"] objectForKey:@"Unavailable"] boolValue],
        @"missing cross toolchain remains visible instead of falling back to a host build");

  NSDictionary *renamed = [[PCXcodeProject toolbarSchemesAtPath:project] lastObject];
  Check([[PCXcodeProject saveSchemeNamed:@"Core Library" target:target identifier:identifier atPath:project]
         isEqual:identifier], @"renaming preserves the scheme identifier and its selections");
  [PCXcodeProject setScheme:renamed visible:NO atPath:project];
  Check([[[PCXcodeProject toolbarSchemesAtPath:project] valueForKey:@"Name"] isEqual:(@[@"App", @"Core"])],
        @"hiding a pinned scheme removes it from the toolbar");
  [PCXcodeProject removeManagedScheme:renamed atPath:project];
  Check([[[PCXcodeProject managedSchemesAtPath:project] valueForKey:@"Name"] isEqual:(@[@"App", @"Core"])],
        @"remove only the custom scheme");

  for (NSString *key in keys)
  {
    id value = [saved objectForKey:key];
    if (value == [NSNull null]) [defaults removeObjectForKey:key];
    else [defaults setObject:value forKey:key];
  }
  unsetenv("PROJECTCENTER_TOOLCHAINS");
  [files removeItemAtPath:root error:NULL];
}

/* A project with several application targets, such as one duplicated in
 * Xcode: it opens with one of them, and the scheme chosen in the toolbar
 * picks another. No GNUstep/ProjectCenter.plist is needed. */
static void TestSeveralApplicationTargets(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
  id savedDefault = [[defaults objectForKey:@"PCXcodeBuildSelections"] retain];
  NSString *problem = nil;
  NSDictionary *dict;

  [defaults removeObjectForKey:@"PCXcodeBuildSelections"];
  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(APP,COPY);buildConfigurationList=PL;};"
        "PL={isa=XCConfigurationList;buildConfigurations=(PD);};"
        "PD={isa=XCBuildConfiguration;name=Debug;buildSettings={};};"
        "APP={isa=PBXNativeTarget;name=App;productName=App;productType=\"com.apple.product-type.application\";};"
        "COPY={isa=PBXNativeTarget;name=\"App copy\";productName=\"App copy\";productType=\"com.apple.product-type.application\";};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  dict = [PCXcodeProject projectAtPath:bundle error:&problem];
  Check(dict != nil, [NSString stringWithFormat:@"two application targets open: %@", problem]);
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"App"] && [[dict objectForKey:@"PROJECT_NAME"] isEqual:@"App"],
        @"the first application target when nothing is chosen");
  Check([[[[PCXcodeProject buildSelectionForProject:dict] objectForKey:@"Scheme"] objectForKey:@"RunTarget"] isEqual:@"App"],
        @"its scheme is the default");

  [PCXcodeProject selectScheme:@"App copy" configuration:nil destination:nil forProject:dict];
  dict = [PCXcodeProject projectAtPath:bundle error:&problem];
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"App copy"],
        @"the run target of the scheme chosen in the toolbar");
  Check([[[[PCXcodeProject buildSelectionForProject:dict] objectForKey:@"Scheme"] objectForKey:@"RunTarget"] isEqual:@"App copy"],
        @"the chosen scheme stays selected");

  /* A Linux target made from the copy: each platform opens with its own. */
  [defaults removeObjectForKey:@"PCXcodeBuildSelections"];
  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(COPY,APP);buildConfigurationList=PL;};"
        "PL={isa=XCConfigurationList;buildConfigurations=(PD);};"
        "PD={isa=XCBuildConfiguration;name=Debug;buildSettings={};};"
        "APP={isa=PBXNativeTarget;name=App;productName=App;productType=\"com.apple.product-type.application\";};"
        "COPY={isa=PBXNativeTarget;name=\"App Linux\";productName=App;buildConfigurationList=CL;productType=\"com.apple.product-type.application\";};"
        "CL={isa=XCConfigurationList;buildConfigurations=(CD);};"
        "CD={isa=XCBuildConfiguration;name=Debug;buildSettings={SDKROOT=gnustep;};};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  dict = [PCXcodeProject projectAtPath:bundle error:&problem];
#ifdef GNUSTEP
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"App Linux"] && [[dict objectForKey:@"PROJECT_NAME"] isEqual:@"App"],
        @"GNUstep opens with the Linux target, named after its product");
#else
  Check([[dict objectForKey:@"XCODE_TARGET"] isEqual:@"App"], @"macOS opens with the Mac target");
#endif

  Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(TOOL);};"
        "TOOL={isa=PBXNativeTarget;name=Tool;productType=\"com.apple.product-type.tool\";};"
        "ROOT={isa=PBXGroup;children=();sourceTree=\"<group>\";};};}");
  Check([[[PCXcodeProject projectAtPath:bundle error:&problem] objectForKey:@"XCODE_TARGET"] isEqual:@"Tool"],
        [NSString stringWithFormat:@"a project without an application target opens with its tool: %@", problem]);

  if (savedDefault) [defaults setObject:savedDefault forKey:@"PCXcodeBuildSelections"];
  else [defaults removeObjectForKey:@"PCXcodeBuildSelections"];
  [savedDefault release];
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

/* The General pane's Supported Destinations: a target made a GNUstep
 * (Linux) target and back into a Mac target. */
/* Settings as Xcode resolves them: xcconfig files (with #include,
 * #include?, += and $(inherited)) under the project's and the target's own. */
static void TestResolvedSettings(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSString *problem = nil;

  Write(root, @"Sample.xcodeproj/project.pbxproj", @"// !$*UTF8*$!\n{objectVersion=77; rootObject=PROJ; objects={"
        "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(PHONE,MAC,CYCLE,MISSING);buildConfigurationList=PLIST;};"
        "PLIST={isa=XCConfigurationList;buildConfigurations=(PDEBUG);};"
        "PDEBUG={isa=XCBuildConfiguration;name=Debug;baseConfigurationReference=PXC;"
        "buildSettings={OTHER_CFLAGS=\"$(inherited) -DPROJECT\";};};"
        "PHONE={isa=PBXNativeTarget;name=Phone;productType=\"com.apple.product-type.application\";buildConfigurationList=PHONE_LIST;};"
        "PHONE_LIST={isa=XCConfigurationList;buildConfigurations=(PHONE_DEBUG);};"
        "PHONE_DEBUG={isa=XCBuildConfiguration;name=Debug;baseConfigurationReference=TXC;"
        "buildSettings={OTHER_CFLAGS=(\"$(inherited)\",\"-DTARGET\");};};"
        "MAC={isa=PBXNativeTarget;name=Mac;productType=\"com.apple.product-type.tool\";buildConfigurationList=MAC_LIST;};"
        "MAC_LIST={isa=XCConfigurationList;buildConfigurations=(MAC_DEBUG);};"
        "MAC_DEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={SDKROOT=macosx;};};"
        "CYCLE={isa=PBXNativeTarget;name=Cycle;productType=\"com.apple.product-type.tool\";buildConfigurationList=CYCLE_LIST;};"
        "CYCLE_LIST={isa=XCConfigurationList;buildConfigurations=(CYCLE_DEBUG);};"
        "CYCLE_DEBUG={isa=XCBuildConfiguration;name=Debug;baseConfigurationReference=CXC;buildSettings={};};"
        "MISSING={isa=PBXNativeTarget;name=Missing;productType=\"com.apple.product-type.tool\";buildConfigurationList=MISSING_LIST;};"
        "MISSING_LIST={isa=XCConfigurationList;buildConfigurations=(MISSING_DEBUG);};"
        "MISSING_DEBUG={isa=XCBuildConfiguration;name=Debug;baseConfigurationReference=MXC;buildSettings={};};"
        "ROOT={isa=PBXGroup;children=(CONFIG);sourceTree=\"<group>\";};"
        "CONFIG={isa=PBXGroup;path=Config;children=(PXC,TXC,CXC,MXC);sourceTree=\"<group>\";};"
        "PXC={isa=PBXFileReference;path=Project.xcconfig;sourceTree=\"<group>\";};"
        "TXC={isa=PBXFileReference;path=Target.xcconfig;sourceTree=\"<group>\";};"
        "CXC={isa=PBXFileReference;path=Cycle.xcconfig;sourceTree=\"<group>\";};"
        "MXC={isa=PBXFileReference;path=Missing.xcconfig;sourceTree=\"<group>\";};};}");
  Write(root, @"Config/Shared.xcconfig", @"SDKROOT = iphoneos\nOTHER_CFLAGS = -DSHARED\n");
  Write(root, @"Config/Project.xcconfig",
        @"// The project's settings\n#include \"Shared.xcconfig\"\n#include? \"Local.xcconfig\"\n"
        "OTHER_CFLAGS = $(inherited) -DPROJECT_XC // a comment\n"
        "GCC_PREPROCESSOR_DEFINITIONS += FROM_XCCONFIG=5 \\\nCONTINUED=6\n");
  Write(root, @"Config/Target.xcconfig", @"OTHER_CFLAGS = $(inherited) -DTARGET_XC\nENABLE_OPTION = YES\n");
  Write(root, @"Config/Cycle.xcconfig", @"#include \"Cycle.xcconfig\"\nCYCLE = 1\n");

  NSDictionary *overview = [PCXcodeProject overviewOfProjectAtPath:bundle error:&problem];
  Check(overview != nil, problem);
  NSDictionary *project = [[overview objectForKey:@"Configurations"] firstObject];
  NSDictionary *phone = [[[[overview objectForKey:@"Targets"] objectAtIndex:0] objectForKey:@"Configurations"] firstObject];
  NSDictionary *resolved = [phone objectForKey:@"ResolvedSettings"];
  Check([[[resolved objectForKey:@"OTHER_CFLAGS"] componentsJoinedByString:@" "]
         isEqual:@"-DSHARED -DPROJECT_XC -DPROJECT -DTARGET_XC -DTARGET"],
        [NSString stringWithFormat:@"each level over the one below, $(inherited) put in: %@", [resolved objectForKey:@"OTHER_CFLAGS"]]);
  Check([[resolved objectForKey:@"GCC_PREPROCESSOR_DEFINITIONS"] isEqual:@"FROM_XCCONFIG=5 CONTINUED=6"]
        && [[resolved objectForKey:@"SDKROOT"] isEqual:@"iphoneos"]
        && [[resolved objectForKey:@"ENABLE_OPTION"] isEqual:@"YES"],
        [NSString stringWithFormat:@"includes, += and continued lines: %@", resolved]);
  Check([[[phone objectForKey:@"InheritedSettings"] objectForKey:@"OTHER_CFLAGS"] isEqual:@"-DSHARED -DPROJECT_XC -DPROJECT -DTARGET_XC"]
        && [[[phone objectForKey:@"InheritedSettings"] objectForKey:@"ENABLE_OPTION"] isEqual:@"YES"],
        @"what is below the target's own settings");
  Check([[phone objectForKey:@"Settings"] objectForKey:@"SDKROOT"] == nil
        && [[[project objectForKey:@"ResolvedSettings"] objectForKey:@"OTHER_CFLAGS"] isEqual:@"-DSHARED -DPROJECT_XC -DPROJECT"]
        && ![[phone objectForKey:@"ResolvedIncomplete"] boolValue],
        @"Settings stay the target's own; the project resolves without the target");
  NSArray *targets = [PCXcodeTarget targetsOfOverview:overview];
  Check([[[targets objectAtIndex:0] buildSetting:@"SDKROOT"] length] == 0
        && [[[targets objectAtIndex:3] overviewEntry][@"Configurations"][0][@"ResolvedIncomplete"] boolValue]
        && [[[targets objectAtIndex:2] overviewEntry][@"Configurations"][0][@"ResolvedIncomplete"] boolValue]
        && [[[targets objectAtIndex:2] overviewEntry][@"Configurations"][0][@"ResolvedSettings"][@"CYCLE"] isEqual:@"1"],
        @"a missing or cyclic xcconfig file makes the settings incomplete");

  NSMutableDictionary *cross = [NSMutableDictionary dictionary];
  for (NSDictionary *scheme in [PCXcodeProject schemesOfProjectAtPath:bundle])
    [cross setObject:@([[scheme objectForKey:@"AllowsCrossToolchain"] boolValue]) forKey:[scheme objectForKey:@"Name"]];
  Check(![[cross objectForKey:@"Phone"] boolValue] && [[cross objectForKey:@"Mac"] boolValue],
        [NSString stringWithFormat:@"an iOS SDK from an xcconfig file: no cross toolchains: %@", cross]);

  NSDictionary *dict = [PCXcodeProject projectAtPath:bundle error:&problem];
  Check(dict != nil, problem);
  [PCXcodeProject selectScheme:@"Phone" configuration:@"Debug" destination:nil forProject:dict];
  NSDictionary *conditions = [PCXcodeProject conditionalCompilerSettingsForFile:@"main.m" inProject:dict atPath:bundle];
  Check([conditions[@"Definitions"][@"FROM_XCCONFIG"] isEqual:@"5"] && [conditions[@"Definitions"][@"TARGET_XC"] isEqual:@"1"]
        && ![conditions[@"ExternalDefinitions"] boolValue],
        [NSString stringWithFormat:@"conditional highlighting reads xcconfig files: %@", conditions]);
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

static void TestTargetSDK(void)
{
  NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
  NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
  NSString *error = nil;
  PCXcodeTarget *target;
  NSString *(^project)(NSString *) = ^NSString *(NSString *projectSettings) {
    return [NSString stringWithFormat:@"// !$*UTF8*$!\n{\n\tobjectVersion = 77;\n\trootObject = PROJ;\n\tobjects = {\n"
            "\t\tPROJ = {isa = PBXProject; mainGroup = ROOT; targets = (APP, COPY); buildConfigurationList = PL; };\n"
            "\t\tPL = {isa = XCConfigurationList; buildConfigurations = (PD); };\n"
            "\t\tPD = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n%@\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n"
            "\t\tAPP = {isa = PBXNativeTarget; name = App; productType = \"com.apple.product-type.application\"; buildConfigurationList = TL; };\n"
            "\t\tCOPY = {isa = PBXNativeTarget; name = \"App copy\"; productType = \"com.apple.product-type.application\"; buildConfigurationList = CL; };\n"
            "\t\tTL = {isa = XCConfigurationList; buildConfigurations = (TD); };\n"
            "\t\tTD = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n\t\t\t\tPRODUCT_NAME = App;\n\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n"
            "\t\tCL = {isa = XCConfigurationList; buildConfigurations = (CD); };\n"
            "\t\tCD = {\n\t\t\tisa = XCBuildConfiguration;\n\t\t\tbuildSettings = {\n\t\t\t\tPRODUCT_NAME = App;\n\t\t\t};\n\t\t\tname = Debug;\n\t\t};\n"
            "\t\tROOT = {isa = PBXGroup; children = (); sourceTree = \"<group>\"; };\n\t};\n}\n", projectSettings];
  };
  PCXcodeTarget *(^copyTarget)(void) = ^PCXcodeTarget *(void) {
    return [PCXcodeTarget targetNamed:@"App copy" ofProjectAtPath:bundle];
  };
  PCXcodeTarget *(^withSDKROOT)(NSString *) = ^PCXcodeTarget *(NSString *sdk) {
    return [PCXcodeTarget targetWithOverviewEntry:@{@"Configurations": @[@{@"Settings": @{@"SDKROOT": sdk}}]}];
  };

  Write(root, @"Sample.xcodeproj/project.pbxproj", project(@"\t\t\t\tSDKROOT = macosx;\n"));
  target = copyTarget();
  Check([[target SDK] isEqual:PCTargetSDKMacOS], @"a duplicated target starts as a Mac target");
  Check([[withSDKROOT(@"linux") SDK] isEqual:PCTargetSDKMacOS]
        && [[withSDKROOT(@"GNUstep") SDK] isEqual:PCTargetSDKGNUstep],
        @"SDKROOT is macosx or gnustep: linux is not an SDK");
  Check([target setSDK:PCTargetSDKGNUstep ofProjectAtPath:bundle error:&error], error);
  target = copyTarget();
  Check([target buildsWithGNUstep]
        && [[target buildSetting:@"SDKROOT"] isEqual:@"gnustep"]
        && [[target buildSetting:@"SUPPORTED_PLATFORMS"] isEqual:@"gnustep"],
        @"GNUstep: SDKROOT and SUPPORTED_PLATFORMS are gnustep");
  Check([[[PCXcodeTarget targetNamed:@"App" ofProjectAtPath:bundle] SDK] isEqual:PCTargetSDKMacOS],
        @"the other target stays a Mac target");
  Check([target setSDK:PCTargetSDKMacOS ofProjectAtPath:bundle error:&error], error);
  target = copyTarget();
  Check([[target SDK] isEqual:PCTargetSDKMacOS]
        && [target buildSetting:@"SDKROOT"] == nil
        && [target buildSetting:@"SUPPORTED_PLATFORMS"] == nil,
        @"Mac: the target's SDKROOT and SUPPORTED_PLATFORMS are removed, the project's SDK applies");
  Check(![target setSDK:@"windows" ofProjectAtPath:bundle error:&error] && [error length]
        && ![target setSDK:PCOperatingSystemLinux ofProjectAtPath:bundle error:&error],
        @"only macosx and gnustep are SDKs: an operating system is not one");

  /* Without macOS as the project's SDK, the Mac target names it. */
  Write(root, @"Sample.xcodeproj/project.pbxproj", project(@""));
  target = copyTarget();
  Check([target setSDK:PCTargetSDKGNUstep ofProjectAtPath:bundle error:&error]
        && [copyTarget() setSDK:PCTargetSDKMacOS ofProjectAtPath:bundle error:&error], error);
  Check([[copyTarget() buildSetting:@"SDKROOT"] isEqual:@"macosx"],
        @"Mac without a project SDK: SDKROOT = macosx");
  [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
}

int main(int argc, char **argv)
{
  @autoreleasepool
  {
    if (argc == 2 && strcmp(argv[1], "--theme-settings") == 0)
    {
      TestGNUstepSettings();
      NSLog(@"Project theme settings/build environment tests passed");
      return 0;
    }
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSProcessInfo processInfo] globallyUniqueString]];
    NSString *bundle = [root stringByAppendingPathComponent:@"Sample.xcodeproj"];
    NSString *fixture = @"// !$*UTF8*$!\n{objectVersion=77; rootObject=PROJ; objects={"
    "PROJ={isa=PBXProject;mainGroup=ROOT;targets=(TARGET,AGG);developmentRegion=en;knownRegions=(en,Base);buildConfigurationList=PLIST;};"
    "PLIST={isa=XCConfigurationList;buildConfigurations=(PDEBUG);};"
    "PDEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={MACOSX_DEPLOYMENT_TARGET=11;};};"
    "TARGET={isa=PBXNativeTarget;name=Sample;productName=Sample;productType=\"com.apple.product-type.application\";"
    "buildConfigurationList=TLIST;buildPhases=(SOURCES,SCRIPT);dependencies=(DEP);};"
    "TLIST={isa=XCConfigurationList;buildConfigurations=(TDEBUG,TRELEASE);};"
    "TDEBUG={isa=XCBuildConfiguration;name=Debug;buildSettings={PRODUCT_BUNDLE_IDENTIFIER=org.example.Sample;GCC_PREPROCESSOR_DEFINITIONS=(\"DEBUG=1\",\"$(inherited)\");};};"
    "TRELEASE={isa=XCBuildConfiguration;name=Release;baseConfigurationReference=XCCONFIG;buildSettings={PRODUCT_BUNDLE_IDENTIFIER=org.example.Sample;};};"
    "XCCONFIG={isa=PBXFileReference;path=release.xcconfig;sourceTree=\"<group>\";};"
    "SOURCES={isa=PBXSourcesBuildPhase;files=(BMAIN);};"
    "BMAIN={isa=PBXBuildFile;fileRef=MAIN;};"
    "SCRIPT={isa=PBXShellScriptBuildPhase;name=\"Make Version\";shellScript=\"echo hi\";files=();};"
    "DEP={isa=PBXTargetDependency;target=AGG;};"
    "AGG={isa=PBXAggregateTarget;name=Scripts;};"
    "ROOT={isa=PBXGroup;children=(SRC,SYNC,SDK,VARIANT,ROOT);sourceTree=\"<group>\";tabWidth=4;};"
    "SRC={isa=PBXGroup;path=Sources;sourceTree=\"<group>\";children=(MAIN,HEADER,ABS);usesTabs=0;};"
    "MAIN={isa=PBXFileReference;fileEncoding=4;path=\"Café file.m\";sourceTree=\"<group>\";usesTabs=1;indentWidth=4;};"
    "HEADER={isa=PBXFileReference;fileEncoding=30;path=Include/Header.h;sourceTree=SOURCE_ROOT;};"
    "ABS={isa=PBXFileReference;path=\"/not/a/real/file.m\";sourceTree=\"<absolute>\";};"
    "SYNC={isa=PBXFileSystemSynchronizedRootGroup;path=Modern;sourceTree=\"<group>\";};"
    "SDK={isa=PBXFileReference;path=AppKit.framework;sourceTree=SDKROOT;};"
    "VARIANT={isa=PBXVariantGroup;name=MainMenu.xib;children=(EN);sourceTree=\"<group>\";};"
    "EN={isa=PBXFileReference;path=Base.lproj/MainMenu.xib;sourceTree=\"<group>\";};"
    "};}";
    Write(root, @"Sample.xcodeproj/project.pbxproj", fixture);
    Write(root, @"Sources/Café file.m", @"// source");
    Write(root, @"Include/Header.h", @"// header");
    Write(root, @"Modern/Nested/New.m", @"// synchronized folder");
    Write(root, @"Modern/Images.xcassets/Icon.imageset/image.png", @"image");
    Write(root, @"Modern/.ignored/Hidden.m", @"hidden");
    Write(root, @"Base.lproj/MainMenu.xib", @"<xml/>");
    Write(root, @"GNUmakefile", @"# preserve this\n");
    NSString *error = nil;
    NSDictionary *dict = [PCXcodeProject projectAtPath:bundle error:&error];
    Check(dict != nil, error);
    Check([[dict objectForKey:@"CLASS_FILES"] containsObject:@"Sources/Café file.m"], @"Unicode and spaces in group-relative source");
    Check([[dict objectForKey:@"HEADER_FILES"] containsObject:@"Include/Header.h"], @"SOURCE_ROOT reference");
    Check([[dict objectForKey:@"CLASS_FILES"] containsObject:@"Modern/Nested/New.m"], @"Xcode synchronized folder");
    Check([[dict objectForKey:@"CLASS_FILES"] count] == 2, @"cycles and hidden files excluded");
    Check([[dict objectForKey:@"IMAGES"] containsObject:@"Modern/Images.xcassets"], @"asset catalog stays a package");
    Check([[dict objectForKey:@"INTERFACES"] containsObject:@"Base.lproj/MainMenu.xib"], @"localized variant group");
    Check([[dict objectForKey:@"SUPPORTING_FILES"] containsObject:@"GNUmakefile"], @"existing build file");
    NSDictionary *encodings = [dict objectForKey:@"XCODE_FILE_ENCODINGS"];
    Check([[encodings objectForKey:[[root stringByAppendingPathComponent:@"Sources/Café file.m"] stringByStandardizingPath]]
           unsignedIntegerValue] == NSUTF8StringEncoding
          && [[encodings objectForKey:[[root stringByAppendingPathComponent:@"Include/Header.h"] stringByStandardizingPath]]
              unsignedIntegerValue] == NSMacOSRomanStringEncoding
          && [encodings count] == 2, @"file encodings by path");
    NSDictionary *indentation = [dict objectForKey:@"XCODE_FILE_INDENTATION"];
    NSString *sourcePath = [[root stringByAppendingPathComponent:@"Sources/Café file.m"] stringByStandardizingPath];
    NSString *headerPath = [[root stringByAppendingPathComponent:@"Include/Header.h"] stringByStandardizingPath];
    NSString *synchronizedPath = [[root stringByAppendingPathComponent:@"Modern/Nested/New.m"] stringByStandardizingPath];
    Check([[indentation objectForKey:sourcePath] isEqual:(@{@"usesTabs": @YES, @"tabWidth": @4, @"indentWidth": @4})],
          @"file indentation overrides group settings and inherits group tab width");
    Check([[indentation objectForKey:headerPath] isEqual:(@{@"usesTabs": @NO, @"tabWidth": @4})],
          @"source-root reference inherits indentation from its containing group");
    Check([[indentation objectForKey:synchronizedPath] isEqual:@{@"tabWidth": @4}],
          @"synchronized file inherits project tab width");
    NSArray *groups = [dict objectForKey:@"XCODE_GROUPS"];
    Check([[groups valueForKey:@"Name"] isEqual:(@[@"Sources", @"Modern", @"MainMenu.xib"])], @"group tree keeps Xcode order and drops SDK references");
    NSArray *sources = [[groups objectAtIndex:0] objectForKey:@"Children"];
    Check([[sources valueForKey:@"File"] isEqual:(@[@"Sources/Café file.m", @"Include/Header.h"])], @"group files keep project-relative paths; missing files dropped");
    NSArray *modern = [[groups objectAtIndex:1] objectForKey:@"Children"];
    Check([[modern valueForKey:@"Name"] isEqual:(@[@"Images.xcassets", @"Nested"])], @"synchronized folder is a sorted tree without hidden entries");
    Check([[[[modern objectAtIndex:1] objectForKey:@"Children"] valueForKey:@"File"] isEqual:@[@"Modern/Nested/New.m"]], @"synchronized subfolder file");
    Check([[[[groups objectAtIndex:2] objectForKey:@"Children"] valueForKey:@"File"] isEqual:@[@"Base.lproj/MainMenu.xib"]], @"variant group localization");
    Check([PCXcodeProject projectAtPath:[bundle stringByAppendingPathComponent:@"project.pbxproj"] error:&error] != nil, @"pbxproj entry point");
    NSDictionary *overview = [PCXcodeProject overviewOfProjectAtPath:bundle error:&error];
    Check([[overview objectForKey:@"Name"] isEqual:@"Sample"] && [[overview objectForKey:@"DevelopmentRegion"] isEqual:@"en"], @"overview project name and region");
    Check([[[[overview objectForKey:@"Configurations"] objectAtIndex:0] objectForKey:@"Settings"] objectForKey:@"MACOSX_DEPLOYMENT_TARGET"] != nil, @"overview project build settings");
    NSArray *overviewTargets = [overview objectForKey:@"Targets"];
    Check([[overviewTargets valueForKey:@"Name"] isEqual:(@[@"Sample", @"Scripts"])] && [[[overviewTargets objectAtIndex:1] objectForKey:@"Kind"] isEqual:@"Aggregate"], @"overview lists all targets");
    NSDictionary *sampleTarget = [overviewTargets objectAtIndex:0];
    Check([[[sampleTarget objectForKey:@"Configurations"] valueForKey:@"Name"] isEqual:(@[@"Debug", @"Release"])]
          && [[[[sampleTarget objectForKey:@"Configurations"] objectAtIndex:1] objectForKey:@"Base"] isEqual:@"release.xcconfig"], @"overview target configurations and base xcconfig");
    Check([[[[[sampleTarget objectForKey:@"Configurations"] objectAtIndex:0] objectForKey:@"Settings"] objectForKey:@"GCC_PREPROCESSOR_DEFINITIONS"] count] == 2, @"list-valued build setting");
    NSArray *samplePhases = [sampleTarget objectForKey:@"Phases"];
    Check([[samplePhases valueForKey:@"Name"] isEqual:(@[@"Compile Sources", @"Make Version"])]
          && [[[samplePhases objectAtIndex:0] objectForKey:@"Files"] isEqual:@[@"Café file.m"]]
          && [[[samplePhases objectAtIndex:1] objectForKey:@"Script"] isEqual:@"echo hi"], @"overview build phases");
    Check([[sampleTarget objectForKey:@"Dependencies"] isEqual:@[@"Scripts"]], @"overview target dependencies");
    Write(root, @"GNUstep/ProjectCenter.plist", @"{TargetName=Sample;BuildScript=build.sh;Executable=output/Sample.app/Sample;}");
    dict = [PCXcodeProject projectAtPath:bundle error:&error];
    Check([[dict objectForKey:@"XCODE_BuildScript"] isEqual:[root stringByAppendingPathComponent:@"build.sh"]], @"build script path resolution");
    Check([[dict objectForKey:@"XCODE_Executable"] isEqual:[root stringByAppendingPathComponent:@"output/Sample.app/Sample"]], @"debug executable path resolution");
    Write(root, @"GNUstep/ProjectCenter.plist", @"{TargetName=Missing;}");
    Check([PCXcodeProject projectAtPath:bundle error:&error] == nil && [error length], @"missing target error");
    Write(root, @"GNUstep/ProjectCenter.plist", @"{BuildScript=(bad);}");
    Check([PCXcodeProject projectAtPath:bundle error:&error] == nil && [error length], @"malformed settings error");
    Write(root, @"Sample.xcodeproj/project.pbxproj", @"{objects=();rootObject=Missing;}");
    Check([PCXcodeProject projectAtPath:bundle error:&error] == nil && [error length], @"malformed project error");
    [[NSFileManager defaultManager] removeItemAtPath:root error:NULL];
    if (argc > 1)
    {
      dict = [PCXcodeProject projectAtPath:[NSString stringWithUTF8String:argv[1]] error:&error];
      Check(dict != nil, error);
      Check([[dict objectForKey:@"CLASS_FILES"] count] > 40, @"EditGlyphData source files");
      Check([[dict objectForKey:@"CLASS_FILES"] containsObject:@"EditGlyphData/GSWindowController.m"], @"EditGlyphData main controller");
      NSLog(@"EditGlyphData: %lu source files, %lu headers, %lu interfaces", (unsigned long)[[dict objectForKey:@"CLASS_FILES"] count], (unsigned long)[[dict objectForKey:@"HEADER_FILES"] count], (unsigned long)[[dict objectForKey:@"INTERFACES"] count]);
    }
    TestBuildSelection();
    TestSubprojectSchemes();
    TestProjectWithoutApplication();
    TestManagedSchemesAndDestinations();
    TestSeveralApplicationTargets();
    TestTargetSDK();
    TestResolvedSettings();
    TestConvertToXIB();
    TestGNUstepSettings();
    TestNestedProjects();
    TestDeployment();
    TestCrossToolchain();
    TestProjectEditing();
    TestFileTargetMembership();
    TestGNUstepOnMac();
    TestGormArchives();
    TestInterfaceDocument();
    TestConstraintNames();
    TestInterfaceDocumentRoundTrip();
    TestDefinitionFinder();
    NSLog(@"Xcode project adapter tests passed");
  }
  return 0;
}
