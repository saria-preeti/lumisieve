import Foundation

/// Where a forwarded or saved item most likely came from.
enum ForwardedSource: String, CaseIterable, Identifiable {
    case whatsApp = "WhatsApp"
    case telegram = "Telegram"
    case signal = "Signal"
    case facebook = "Facebook & Messenger"
    case savedImage = "Saved & forwarded images"
    case receivedVideo = "Received videos"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .whatsApp, .telegram, .signal, .facebook: "Saved from \(rawValue)"
        case .savedImage: "No camera info: forwards, memes, downloads, generated images"
        case .receivedVideo: "Small, compressed videos with no location"
        }
    }
}

struct ForwardedGroup: Identifiable {
    let source: ForwardedSource
    let items: [MediaItem]
    let bytes: Int64
    var id: String { source.id }
}

/// Decides whether an item was forwarded or saved from an app rather than shot on a camera.
/// Signals, strongest first:
/// 1. The file name follows a messaging app's pattern (IMG-20240101-WA0001.jpg,
///    "WhatsApp Image 2024-01-01 at 10.00.00.jpeg", …).
/// 2. A photo has no camera make or lens in its metadata, no location, and is at most
///    2560 px on its longest side (messengers recompress to this size or less).
/// 3. A video has no location and is at most 1280 px on its longest side.
func classifyForwarded(_ item: MediaItem) async -> ForwardedSource? {
    if let name = item.filename()?.lowercased(), let source = sourceFromFilename(name) {
        return source
    }
    guard item.longestSide > 0, !item.hasLocation else { return nil }
    // Someone else's screenshot, passed on in a chat: forwarded clutter, not one of the
    // user's own screenshots.
    if item.isScreenshot { return item.isReceivedScreenshot() ? .savedImage : nil }
    if item.isVideo {
        return item.longestSide <= 1280 ? .receivedVideo : nil
    }
    guard !item.isScreenshot, item.longestSide <= 2560 else { return nil }
    return await item.cameraInfo() == false ? .savedImage : nil
}

private func sourceFromFilename(_ name: String) -> ForwardedSource? {
    func matches(_ pattern: String) -> Bool {
        name.range(of: pattern, options: .regularExpression) != nil
    }

    if name.contains("whatsapp") || matches(#"-wa\d{3,}"#) { return .whatsApp }
    if name.contains("telegram") || matches(#"^(photo|video)_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}"#) { return .telegram }
    if matches(#"^signal-\d{4}-\d{2}-\d{2}"#) { return .signal }
    if name.hasPrefix("fb_img_") || name.hasPrefix("received_") { return .facebook }
    return nil
}
