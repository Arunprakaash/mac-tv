import AppKit

extension NSImage {
    /// The image drawn once into pixels, at its largest size.
    var bitmap: NSBitmapImageRep? { tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)) }

    var pngData: Data? { bitmap?.representation(using: .png, properties: [:]) }
    /// For photos and film frames, which are many times larger as PNGs.
    var jpegData: Data? { bitmap?.jpegData }
}

extension NSBitmapImageRep {
    var jpegData: Data? { representation(using: .jpeg, properties: [.compressionFactor: 0.85]) }
}
