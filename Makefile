.PHONY: core build bundle release icon intro run install test test-real

# The app links core/ (Rust) as a static library; needs cargo and cmake.
core:
	bash scripts/build-core.sh

build: core
	swift build -c release --product Sawt

bundle:
	bash scripts/bundle.sh

# Packs build/Sawt-<version>.zip and its SHA-256 for a GitHub release.
release:
	bash scripts/release.sh

# Regenerates assets/brand/AppIcon.icns and icon-512.png from Sources/SawtKit/SadMark.swift.
icon:
	mkdir -p .build
	swiftc -O scripts/make-icon/main.swift Sources/SawtKit/SadMark.swift -o .build/make-icon
	rm -rf .build/AppIcon.iconset
	.build/make-icon .build/AppIcon.iconset assets/brand/icon-512.png
	iconutil -c icns .build/AppIcon.iconset -o assets/brand/AppIcon.icns

# Renders the launch film to build/sawt-intro.mp4, 1080p60 with sound. SCALE=2 renders 4K.
# Needs ffmpeg. The film reuses the app's mark, water and cue sounds, so those files must
# keep compiling on their own, without the rest of SawtKit.
intro:
	mkdir -p .build build
	swiftc -O scripts/intro/*.swift Sources/SawtKit/SadMark.swift Sources/SawtKit/WaterModel.swift \
		Sources/SawtKit/CaptionText.swift \
		Sources/SawtKit/VoiceLevel.swift Sources/SawtKit/CueSound.swift Sources/SawtKit/Cues.swift -o .build/make-intro
	.build/make-intro build/sawt-intro.mp4 --scale $(or $(SCALE),1)

run: bundle
	open build/Sawt.app

install: bundle
	rm -rf /Applications/Sawt.app
	cp -R build/Sawt.app /Applications/Sawt.app

test: core
	cargo test --release --manifest-path core/Cargo.toml
	swift test --enable-swift-testing --disable-xctest

# Runs real models. Needs them downloaded, and macOS for its speech voices.
test-real:
	cargo test --release --manifest-path core/Cargo.toml -- --ignored
