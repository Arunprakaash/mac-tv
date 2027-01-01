import SwiftUI

/// Corner radii, smallest to largest. Shapes are continuous, like the system's.
enum Radius {
    /// Small buttons and menu rows inside a row or panel.
    static let button: CGFloat = 14
    /// Rows, fields and sliders in a sheet.
    static let row: CGFloat = 20
    /// App tiles.
    static let tile: CGFloat = 22
    /// QR codes and other cards.
    static let card: CGFloat = 28
    /// Control Center's tiles and floating menus.
    static let control: CGFloat = 32
    /// Sheets.
    static let sheet: CGFloat = 44
    /// The home screen's dock.
    static let dock: CGFloat = 48
}

extension RoundedRectangle {
    /// A continuous rounded rectangle with one of `Radius`'s corners.
    static func tv(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}

/// Distances that line screens up with one another, in canvas points.
enum Inset {
    /// From the sides of the screen to its content: what older TVs may crop, plus a little air.
    static let screen: CGFloat = 96
    /// From the top of the screen to the status row and the notices that take its place.
    static let statusRow: CGFloat = 56
    /// From a sheet's edge to its content.
    static let sheet: CGFloat = 56
}

extension Color {
    /// Switches that are on, and things that worked.
    static let tvOn = Color(hex: "#3DDC84")
    /// The focus platter of something that can't be undone.
    static let tvDestructive = Color(hex: "#FF453A")
    /// A message about something that failed, readable on dark panels.
    static let tvError = Color(hex: "#FF8A80")
}

extension Font {
    /// Symbols beside text. Large artwork symbols set their own size.
    enum SymbolSize: CGFloat {
        /// Chevrons and ticks at the end of a row.
        case small = 22
        /// A row's or button's symbol.
        case medium = 26
        /// A Control Center tile's symbol.
        case large = 34
    }

    static func symbol(_ size: SymbolSize, weight: Font.Weight = .semibold) -> Font {
        .system(size: size.rawValue, weight: weight)
    }
}
