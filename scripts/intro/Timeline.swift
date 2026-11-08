import Foundation

/// When everything happens, in seconds. Picture and sound both read from here,
/// so every drip lands on its frame.
enum Timeline {
    static let fps = 60.0
    static let duration = 34.4

    // 1. A window at dusk. Drops land on the glass.
    struct Drop {
        var time: Double
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
        var pan: Double
    }

    static let drops = [
        Drop(time: 0.9, x: 474, y: 540, radius: 54, pan: -0.4),
        Drop(time: 1.55, x: 1478, y: 280, radius: 26, pan: 0.45),
        Drop(time: 2.15, x: 1420, y: 790, radius: 34, pan: 0.35),
    ]

    // 2. Breath fogs the glass, a finger writes ص, and the glass becomes the icon.
    static let fogStart = 2.6
    static let fogLength = 1.3
    static let loopStart = 3.9
    static let loopLength = 0.85
    static let bowlStart = 4.8
    static let bowlLength = 1.0
    static let dripStart = 5.85
    static let dripLength = 0.55
    static let shrinkStart = 6.7
    static let shrinkLength = 1.35
    static let wordmarkIn = 7.55
    static let sublineIn = 8.3
    static let lockupOut = 9.9
    static let lockupOutLength = 0.6

    // 3. sawt at work: two takes, English then Arabic.
    struct Take {
        var keyDown: Double
        /// The hold registers and the water appears.
        var listen: Double
        var keyUp: Double
        /// The text lands and the bead runs down.
        var paste: Double
        var text: String
        var rightToLeft: Bool
    }

    static let desktopIn = 10.5
    static let desktopInLength = 0.8
    static let captions: [(time: Double, text: String)] = [
        (10.9, "Hold Option and speak."),
        (14.95, "Let go. It\u{2019}s written."),
        (16.75, "In Arabic, too."),
    ]
    static let takes = [
        Take(
            keyDown: 11.6, listen: 11.9, keyUp: 14.8, paste: 15.6,
            text: "Let\u{2019}s move the launch to Thursday.",
            rightToLeft: false
        ),
        Take(
            keyDown: 17.25, listen: 17.55, keyUp: 19.15, paste: 19.95,
            text: "صوتك يبقى على جهازك، دائمًا.",
            rightToLeft: true
        ),
    ]
    static let desktopOut = 21.0
    static let desktopOutLength = 0.7

    // 4. What it promises.
    struct Card {
        var time: Double
        var symbol: String
        var title: String
        var detail: String
    }

    static let cardLength = 2.5
    static let cards = [
        Card(time: 21.6, symbol: "lock", title: "Your voice stays on your Mac.", detail: "Transcribed on-device. Never uploaded."),
        Card(time: 24.1, symbol: "globe", title: "Seven speech models.", detail: "Arabic and other languages included."),
        Card(time: 26.6, symbol: "text.cursor", title: "Works wherever you can paste.", detail: "Any app. Any text field."),
    ]

    // 5. The end card.
    static let endIn = 29.3
    static let fadeOut = 33.5
    static let fadeOutLength = 0.8
}
