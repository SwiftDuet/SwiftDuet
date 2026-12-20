/// Whether SwiftDuet was compiled for a debug build, as the application that depends on it was: SwiftPM builds every
/// package of a product in the same configuration.
#if DEBUG
    package let isDebugBuild = true
#else
    package let isDebugBuild = false
#endif
