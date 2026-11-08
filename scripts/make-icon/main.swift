// Renders the sawt app icon. Compiled together with SadMark.swift; see `make icon`.
//
//   swiftc -O scripts/make-icon/main.swift Sources/SawtKit/SadMark.swift -o .build/make-icon
//   .build/make-icon <iconset-dir> <icon-512.png>
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func writePNG(_ image: CGImage, to path: String) {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("cannot create \(path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(path)") }
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-icon <iconset-dir> <icon-512.png>\n".utf8))
    exit(2)
}
let iconset = arguments[1]
try FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)

for point in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let name = factor == 1 ? "icon_\(point)x\(point).png" : "icon_\(point)x\(point)@2x.png"
        writePNG(SadMark.appIcon(pixels: point * factor, pointSize: point), to: "\(iconset)/\(name)")
    }
}
writePNG(SadMark.appIcon(pixels: 512, pointSize: 512), to: arguments[2])
