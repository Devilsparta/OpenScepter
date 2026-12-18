import Testing

// Synchronous NSHostingView rendering can occupy the main actor longer than the
// live-copy timeout. Keep bitmap snapshots and timed pasteboard gestures apart.
@Suite("AppKit integration", .serialized)
enum AppKitIntegrationTests {}
