# gorm2xib

Writes the Interface Builder document (`.xib`) of a Gorm interface (`.gorm`).
ProjectCenter's own interfaces are XIBs only; their former `.gorm` files are
kept in `Tests/Gorm` as test data. To convert a Gorm interface by hand:

```sh
clang -fno-objc-arc -IFramework -framework Foundation \
  Framework/PCGormArchive.m Framework/PCGormXIBWriter.m Tools/gorm2xib/gorm2xib.m \
  -o /tmp/gorm2xib
/tmp/gorm2xib Interface.gorm [Interface.xib]
```

For a whole project, use ProjectCenter's **Edit → Convert → To XIB...**, which
converts the same way (`PCGormXIBWriter`).

The work is done by two Foundation-only classes of ProjectCenter.framework,
which its interface editor uses too:

- `Framework/PCGormArchive` reads `objects.gorm`, a GNUstep `NSArchiver`
  archive, without instantiating anything. Every value keeps its archived type
  tag, width and bytes; objects are split into the fields their non-keyed
  `-initWithCoder:` reads in libs-gui and libs-base. Writing numbers objects,
  classes and selectors in the order it writes them, as NSArchiver does, so an
  unchanged archive is written back byte for byte, and an edited one (new
  strings, changed frames) stays consistent. `XcodeProjectTests` checks this
  for every `.gorm` in the repository (`Tests/Gorm`).
- `Framework/PCGormXIBWriter` writes the object graph as a XIB 3.0 document
  with autoresizing masks and Gorm's frames. Each object gets the id
  `g<identifier>`, so an edit of the XIB can be made in the archive.

Not converted to XIB (gorm2xib prints a warning):

- Images embedded in a gorm without a name. Set them in code, or add them as
  named resources.
- GNUstep theme images such as `common_ret`. Switch and radio images become
  checkbox and radio button types.
