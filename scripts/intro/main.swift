import AppKit

// Renders sawt's launch film: picture through ffmpeg, sound from Soundtrack.
//
//   make-intro <out.mp4> [--scale 2]          the film; scale 2 is 4K
//   make-intro --stills <dir> <t> [<t> ...]   PNG frames at those seconds, for checking
//   make-intro --sound <out.wav>              the soundtrack alone

func writePNG(_ image: CGImage, to url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

@MainActor
func renderStills(into directory: URL, at times: [Double], scale: CGFloat) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let film = Film(scale: scale)
    let frame = Frame(scale: scale)
    // Scenes carry state, like the water, so every frame up to the last still is drawn.
    let last = Int((times.max() ?? 0) * Timeline.fps)
    let wanted = Set(times.map { Int(($0 * Timeline.fps).rounded()) })
    for index in 0 ... last {
        let t = Double(index) / Timeline.fps
        film.render(t, index: index, into: frame)
        if wanted.contains(index) {
            let url = directory.appendingPathComponent(String(format: "still-%05.2f.png", t))
            writePNG(frame.ctx.makeImage()!, to: url)
            print(url.path)
        }
    }
}

@MainActor
func renderFilm(to output: URL, scale: CGFloat) throws {
    let sound = output.deletingPathExtension().appendingPathExtension("wav")
    try Soundtrack.render().write(to: sound)

    let frame = Frame(scale: scale)
    let ffmpeg = Process()
    ffmpeg.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    ffmpeg.arguments = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(frame.width)x\(frame.height)", "-r", "60", "-i", "-",
        "-i", sound.path,
        "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p",
        "-c:v", "libx264", "-preset", "slow", "-crf", scale > 1 ? "17" : "15", "-profile:v", "high",
        "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
        "-c:a", "aac", "-b:a", "256k", "-movflags", "+faststart", "-shortest", output.path,
    ]
    let pipe = Pipe()
    ffmpeg.standardInput = pipe
    try ffmpeg.run()

    let film = Film(scale: scale)
    let count = Int(Timeline.duration * Timeline.fps)
    let started = Date()
    for index in 0 ..< count {
        film.render(Double(index) / Timeline.fps, index: index, into: frame)
        pipe.fileHandleForWriting.write(Data(bytesNoCopy: frame.bytes, count: frame.width * frame.height * 4, deallocator: .none))
        if index % 120 == 0 {
            print(String(format: "%4.1f s of %.1f, %.0f s in", Double(index) / Timeline.fps, Timeline.duration, Date().timeIntervalSince(started)))
        }
    }
    try pipe.fileHandleForWriting.close()
    ffmpeg.waitUntilExit()
    try? FileManager.default.removeItem(at: sound)
    guard ffmpeg.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    print("Wrote \(output.path)")
}

var arguments = Array(CommandLine.arguments.dropFirst())
var scale: CGFloat = 1
if let flag = arguments.firstIndex(of: "--scale"), flag + 1 < arguments.count {
    scale = CGFloat(Double(arguments[flag + 1]) ?? 1)
    arguments.removeSubrange(flag ... flag + 1)
}
if arguments.first == "--sound", arguments.count == 2 {
    try Soundtrack.render().write(to: URL(fileURLWithPath: arguments[1]))
} else if arguments.first == "--stills", arguments.count >= 3 {
    MainActor.assumeIsolated {
        renderStills(into: URL(fileURLWithPath: arguments[1]), at: arguments.dropFirst(2).compactMap(Double.init), scale: scale)
    }
} else if let path = arguments.first {
    try MainActor.assumeIsolated { try renderFilm(to: URL(fileURLWithPath: path), scale: scale) }
} else {
    print("usage: make-intro <out.mp4> [--scale 2] | --stills <dir> <seconds>...")
    exit(2)
}
exit(0)
