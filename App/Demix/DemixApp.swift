import SwiftUI

#if os(macOS)
  import Darwin
#endif

@main
struct DemixApp: App {
  init() {
    #if os(macOS)
      // Keep `[Demix] ...` logs visible when launched from a terminal.
      setbuf(stdout, nil)
      if ProcessInfo.processInfo.environment["DEMIX_MIC_TEST"] == "1" {
        MicProbe.run()
      }
    #endif
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
    }
    #if os(macOS)
    .defaultSize(width: 580, height: 980)
    #endif
  }
}
