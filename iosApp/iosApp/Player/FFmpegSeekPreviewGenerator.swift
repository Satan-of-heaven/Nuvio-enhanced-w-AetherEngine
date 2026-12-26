import ComposeApp
import Foundation

// MARK: - Seek-bar preview frames (stubbed without MPVKit FFmpeg)

/// Safe no-op stub for the libmpv/FFmpeg seek-bar thumbnail generator.
/// MPVKit's FFmpeg frameworks are intentionally removed to avoid duplicate symbol
/// collisions with AetherEngine's embedded FFmpeg stack.
final class FFmpegSeekPreviewGeneratorCreator: NSObject, NuvioSeekPreviewGeneratorCreator {
    func createGenerator(url: String, headers: [String: String]) -> (any NuvioSeekPreviewGenerator)? {
        nil
    }
}
