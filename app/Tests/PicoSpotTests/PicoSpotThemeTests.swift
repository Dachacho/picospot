import AppKit
import Testing
@testable import PicoSpot

@MainActor
struct PicoSpotThemeTests {
    /// Make the same kind of sRGB thumbnail that the player gets from ArtworkCache.
    static func cover(_ colors: Int...) throws -> NSImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                                            bytesPerRow: 512, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let width = 128 / colors.count
        for (index, hex) in colors.enumerated() {
            bitmap.setFillColor(PicoSpotTheme.srgb(hex).cgColor)
            bitmap.fill(CGRect(x: index * width, y: 0, width: width, height: 128))
        }
        return NSImage(cgImage: try #require(bitmap.makeImage()), size: NSSize(width: 128, height: 128))
    }

    private func resolve(_ color: NSColor, in name: NSAppearance.Name) throws -> NSColor {
        let appearance = try #require(NSAppearance(named: name))
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return try #require(resolved)
    }

    @Test func warmAndCoolCoversKeepTheirHueAcrossAppearances() throws {
        let warm = PicoSpotTheme.extractAccent(from: try Self.cover(0xE99A17))
        let cool = PicoSpotTheme.extractAccent(from: try Self.cover(0x1283D7))
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            let amber = try resolve(warm, in: name)
            let blue = try resolve(cool, in: name)
            #expect((0.09...0.12).contains(amber.hueComponent))
            #expect((0.55...0.59).contains(blue.hueComponent))
        }
    }

    @Test func vividMidtoneWinsOverShadowsAndDesaturatedAreas() throws {
        let cover = try Self.cover(0x001122, 0xDBDFDF, 0x25C27A, 0xEEDDCC)
        let color = try resolve(PicoSpotTheme.extractAccent(from: cover), in: .darkAqua)
        #expect((0.39...0.45).contains(color.hueComponent))
    }

    @Test func missingMonochromeAndNearlyGrayArtworkUseBraunAmber() throws {
        let gray = try Self.cover(0x010101, 0x777777, 0xBBBBBB, 0xFFFFFF)
        let muted = try Self.cover(0x0D0012, 0x818789, 0xFDFBF0, 0xCCCCCC)
        for image in [gray, muted, nil] {
            let accent = PicoSpotTheme.extractAccent(from: image)
            #expect(try resolve(accent, in: .darkAqua) == PicoSpotTheme.srgb(0xFF945E))
            #expect(try resolve(accent, in: .aqua) == PicoSpotTheme.srgb(0xC2410C))
        }
    }

    @Test func contrastHoldsOnSelectedRowsForSaturatedHues() throws {
        func luminance(_ color: NSColor) -> CGFloat {
            func linear(_ v: CGFloat) -> CGFloat {
                v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                + 0.0722 * linear(color.blueComponent)
        }
        for hex in [0xFF0000, 0xFFFF00, 0x00FF00, 0x00FFFF, 0x0000FF, 0xFF00FF] {
            let accent = PicoSpotTheme.extractAccent(from: try Self.cover(hex))
            let dark = try resolve(accent, in: .darkAqua)
            let light = try resolve(accent, in: .aqua)
            #expect(dark.brightnessComponent > light.brightnessComponent)
            #expect(dark.saturationComponent < light.saturationComponent)
            let darkRatio = (luminance(dark) + 0.05) / (luminance(PicoSpotTheme.srgb(0x3B3B3B)) + 0.05)
            let lightRatio = (luminance(PicoSpotTheme.srgb(0xD8D8D8)) + 0.05) / (luminance(light) + 0.05)
            #expect(darkRatio >= 4.5)
            #expect(lightRatio >= 4.5)
        }
    }

    @Test func darkChromeIsNeutral() throws {
        let highlight = try resolve(PicoSpotTheme.surfaceHighlight, in: .darkAqua)
        #expect(highlight == PicoSpotTheme.srgb(0xFFFFFF, alpha: 0.03))
        for color in [PicoSpotTheme.surfaceTint, PicoSpotTheme.solidSurface, PicoSpotTheme.actionsSurface] {
            let resolved = try resolve(color, in: .darkAqua)
            #expect(resolved.redComponent == resolved.greenComponent)
            #expect(resolved.greenComponent == resolved.blueComponent)
        }
    }

    @Test func cancelDraggingResetsScrubberDragState() throws {
        let scrubbingView = NowPlayingView(frame: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height))
        scrubbingView.setTrack(EngineTrack(
            uri: "spotify:track:t",
            title: "Track",
            artist: "Artist",
            album: "Album",
            artworkURL: "",
            durationMs: 120_000
        ))
        scrubbingView.setDuration(120_000)
        let scrubber = try #require(scrubbingView.subviews.compactMap { $0 as? TickScrubberView }.first)
        #expect(scrubber.hasKnownDuration)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: NowPlayingView.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = scrubbingView
        defer { window.close() }

        let point = scrubber.convert(NSPoint(x: scrubber.bounds.midX, y: scrubber.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: point,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ))
        scrubber.mouseDown(with: down)
        #expect(scrubber.isDragging)

        scrubbingView.cancelScrubbing()
        #expect(!scrubber.isDragging)
        scrubber.update(fraction: 0.2, hasKnownDuration: true)
        #expect(scrubber.highlightedTickIndex == 14)
    }
}
