@testable import SwiftDuetBundler
import Testing

/// The libraries that `MacOSAppBundle` copies into `Contents/Frameworks`, from a binary's load commands.
struct LibraryTests {
    /// Load commands, as `otool -l` prints them, abridged.
    private let loadCommands = """
    /Build/App:
    Load command 12
              cmd LC_LOAD_DYLIB
          cmdsize 56
             name @rpath/libModel.dylib (offset 24)
       time stamp 2 Thu Jan  1 01:00:02 1970
    Load command 13
              cmd LC_LOAD_WEAK_DYLIB
          cmdsize 72
             name @rpath/Charts.framework/Versions/A/Charts (offset 24)
    Load command 14
              cmd LC_LOAD_DYLIB
          cmdsize 88
             name /System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (offset 24)
    Load command 15
              cmd LC_ID_DYLIB
          cmdsize 56
             name @rpath/libSelf.dylib (offset 24)
    Load command 16
              cmd LC_RPATH
          cmdsize 32
             path @loader_path (offset 12)
    Load command 17
              cmd LC_LOAD_DYLIB
          cmdsize 56
             name @rpath/libModel.dylib (offset 24)
    """

    @Test func `The libraries loaded through @rpath, each once, without the binary's own name`() {
        #expect(MacOSAppBundle.rpathLibraries(inLoadCommands: loadCommands) == ["libModel.dylib", "Charts.framework"])
    }

    @Test func `A binary that loads nothing through @rpath has no libraries to copy`() {
        #expect(MacOSAppBundle
            .rpathLibraries(inLoadCommands: "cmd LC_LOAD_DYLIB\nname /usr/lib/libSystem.B.dylib (offset 24)")
            .isEmpty)
    }
}
