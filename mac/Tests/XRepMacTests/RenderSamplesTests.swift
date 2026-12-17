import AppKit
import Foundation
import Testing
@testable import XRepMacCore

/// Writes every image look in every size to a folder, to check layouts by eye. Off unless
/// XREP_RENDER_SAMPLES is set to a folder path:
///   XREP_RENDER_SAMPLES=/tmp/xrep-samples swift test --filter renderSamples
/// Optional XREP_RENDER_PICTURE=<png or jpg> uses a real picture instead of the stand-in.
@MainActor
@Test("Render samples of every image look", .enabled(if: ProcessInfo.processInfo.environment["XREP_RENDER_SAMPLES"] != nil))
func renderSamples() throws {
    let env = ProcessInfo.processInfo.environment
    let dir = URL(fileURLWithPath: try #require(env["XREP_RENDER_SAMPLES"]), isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    var pictureData: Data?
    if let path = env["XREP_RENDER_PICTURE"] { pictureData = try Data(contentsOf: URL(fileURLWithPath: path)) }
    let picture = pictureData.flatMap(NSImage.init(data:)) ?? standInPicture()
    let speaker = pictureData.flatMap { PostImageCanvas.speaker(in: $0) }

    let quote = "*Five agents.* 500 data points. Still no decision."
    for format in [PostImageFormat.portrait, .landscape] {
        for style in PostImageStyle.allCases {
            let png = try PostImageCanvas(style: style, quote: quote, footer: "EasyDP", picture: picture,
                                          format: format, speaker: speaker).png()
            try png.write(to: dir.appendingPathComponent("\(format.rawValue)-\(style.rawValue).png"))
        }
    }
    print("Render samples written to \(dir.path)")
}

/// A cream picture with a teal figure where a character would stand.
private func standInPicture() -> NSImage {
    NSImage(size: NSSize(width: 1080, height: 1350), flipped: false) { r in
        NSColor(calibratedRed: 0.97, green: 0.95, blue: 0.9, alpha: 1).setFill(); r.fill()
        NSColor(calibratedRed: 0.16, green: 0.55, blue: 0.56, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 340, y: 200, width: 400, height: 640)).fill()
        return true
    }
}
