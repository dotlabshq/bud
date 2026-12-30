import Foundation

/// All constants of the design. Source: design/reference/reference.html (`K`) and design/SPEC.md.
/// Do not "improve" or round these values; the golden.json tests depend on them.
/// Measured in a reference space where the Dock is 60 pt high; y grows downward.
enum K {
    // Layout
    static let D = 290.0            // right edge of the Dock's glass
    static let CY = 132.0           // vertical center of the Dock's glass
    static let dockH = 60.0
    static let dockRadius = 19.0
    static let left = 30.0
    static let gap = 16.0
    static let dropH = 44.0
    static let dropW = 44.0
    static let openW = 178.0
    static let askW = 170.0
    static let codexOpenW = 104.0
    static let maxTextW = 320.0     // the widest the drop gets for text
    static let idleX = -26.0
    static let idleMain = 40.0
    static let idleSub = 16.0
    static let subW = 18.0
    static let subDX = 22.0
    static let subDX2 = 24.0
    static let subDY = [-11.0, 13.0, -2.0]
    static let maxX = 374.0

    // Motion
    static let tickHz = 60.0
    static let maxFrameTime = 0.1
    static let stiff = 0.055
    static let damp = 0.79
    static let levelEase = 0.1
    static let stretchK = 0.9
    static let stretchMax = 10.0
    static let squash = 0.7
    static let restEpsilon = 0.01

    // Liquid
    static let inset = 7.0
    static let waveA = 1.6
    static let waveK = 0.16
    static let waveW = 3.2
    static let slosh = 0.5
    static let liquidHiddenAbove = 70.0

    // Merging glass
    static let blurSigma = 7.0
    static let threshold = 10.5 / 22    // midpoint of the curve alpha' = 22·alpha − 10

    /// How far the bridge reaches into the Dock, so that the Dock's own edge line stays under it.
    static let dockOverlap = 2.0

    // Text and buttons
    static let textDelay = 0.2
    static let textFade = 0.2
    static let fontSize = 12.0
    static let textPadding = 18.0
    static let checkSize = 20.0
    static let buttonSize = 28.0
    static let buttonGap = 6.0
    static let buttonIcon = 15.0
    static let textToButton = 10.0
    static let requestPadding = 20.0
    /// 320 in the design; a permission request may grow to this if there is room, so the whole command is readable.
    static let maxRequestW = 420.0
    /// A click while the drop is still opening or the request is changing does not count as an answer.
    static let buttonGuard = 0.7

    // Time
    static let doneSeconds = 1.7

    // Hover area
    static let hoverIdle = (from: -8.0, to: 18.0)
    static let hoverFrom = 10.0
    static let hoverOver = 4.0

    // Corner layout (no room next to the Dock): the bottom edge of the screen and the drop's right limit
    static let cornerEdgeY = CY + dockH / 2
    static let cornerRight = D + maxX
    /// Distance from the bottom edge. 14 + 44 < 60: here too the drop stays below the Dock's top line.
    static let cornerGap = 14.0
}
