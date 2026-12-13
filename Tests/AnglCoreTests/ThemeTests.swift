import XCTest
@testable import AnglCore

final class ThemeTests: XCTestCase {
    func testContrastRatioMatchesWCAG() throws {
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#000000", "#ffffff")), 21, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#777777", "#777777")), 1, accuracy: 0.001)
        XCTAssertNil(contrastRatio("nope", "#ffffff"))
        // A translucent foreground is measured as drawn: blended into the surface.
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#ffffff00", "#1d1d1d")), 1, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#00000080", "#ffffff")), try XCTUnwrap(contrastRatio("#7f7f7f", "#ffffff")), accuracy: 0.01)
    }

    /// Default text, including the status colours toasts and pages draw as text, reads at WCAG AA
    /// (4.5:1) on every background it's drawn over, dark and light; Increase Contrast lifts every token to its floor.
    func testIncreasedContrastLiftsDefaultsToTheirFloors() throws {
        for p in [Theme.Colors(), Theme.Colors.light] {
            for bg in [p.bg.base, p.bg.sidebar, p.bg.raised] {
                for fg in [p.fg.primary, p.fg.secondary, p.fg.muted, p.accent, p.ok, p.warn, p.danger] {
                    XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(fg, bg)), 4.5, "\(fg) on \(bg)")
                }
            }
        }
        let c = Theme.Colors()
        let hc = c.increasedContrast
        for bg in [c.bg.base, c.bg.sidebar, c.bg.raised] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hc.fg.muted, bg)), 4.5)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hc.fg.secondary, bg)), 7)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hc.resolvedBorder, bg)), 3)
        }
        // Still a hierarchy: muted stays dimmer than secondary, secondary than primary.
        XCTAssertLessThan(try XCTUnwrap(contrastRatio(hc.fg.muted, c.bg.base)), try XCTUnwrap(contrastRatio(hc.fg.secondary, c.bg.base)))
        XCTAssertLessThan(try XCTUnwrap(contrastRatio(hc.fg.secondary, c.bg.base)), try XCTUnwrap(contrastRatio(hc.fg.primary, c.bg.base)))
        // A primary that can't carry the floors itself: the lift goes on toward white.
        var dim = Theme.Colors()
        dim.fg = .init(primary: "#8c8c8b", secondary: "#8c8c8b", muted: "#8c8c8b")
        let hd = dim.increasedContrast
        for bg in [dim.bg.base, dim.bg.sidebar, dim.bg.raised] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hd.fg.muted, bg)), 4.5)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hd.fg.secondary, bg)), 7)
        }
        // Transparent tokens count as invisible, not as their opaque colour.
        var clear = Theme.Colors()
        clear.fg.muted = "#ffffff00"; clear.fg.secondary = "#ffffff00"; clear.border = "#ffffff00"
        let hcl = clear.increasedContrast
        for bg in [clear.bg.base, clear.bg.sidebar, clear.bg.raised] {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hcl.fg.muted, bg)), 4.5)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hcl.fg.secondary, bg)), 7)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(hcl.resolvedBorder, bg)), 3)
        }
        // Black against a (near-)white surface leaves only a sliver of passing colours (#757575/#767676);
        // the lift finds it instead of giving up on an extreme that is ~1:1 against one of them.
        // #fffefe → black only passes at #757474, where the channels round apart.
        for (sidebar, primary, muted) in [("#ffffff", "#dedede", "#8c8c8c"), ("#fbfbfb", "#fffefe", "#fffefe")] {
            var split = Theme.Colors()
            split.bg = .init(base: "#000000", sidebar: sidebar, raised: "#000000", selected: "#222222")
            split.fg = .init(primary: primary, secondary: "#a3a29f", muted: muted)
            let band = split.increasedContrast.fg.muted
            for bg in ["#000000", sidebar] {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(band, bg)), 4.5, band)
            }
        }
        // Two channels crossing a rounding boundary at the same point, in opposite directions, give a
        // colour only that point has: #747474 → #737574 first passes (on black) at #747574.
        var near = Theme.Colors()
        near.bg = .init(base: "#000000", sidebar: "#000000", raised: "#000000", selected: "#222222")
        near.fg = .init(primary: "#737574", secondary: "#a3a29f", muted: "#747474")
        XCTAssertEqual(near.increasedContrast.fg.muted, "#747574")
    }

    /// A light theme moves toward its own (dark) primary; tokens that already pass are left alone.
    func testIncreasedContrastKeepsPassingColoursAndFollowsPrimary() {
        var c = Theme.Colors()
        c.bg = .init(base: "#ffffff", sidebar: "#f4f4f4", raised: "#fafafa", selected: "#e8e8e8")
        c.fg = .init(primary: "#111111", secondary: "#333333", muted: "#9a9a9a")
        c.border = "#222222"
        let hc = c.increasedContrast
        XCTAssertEqual(hc.fg.secondary, "#333333")
        XCTAssertEqual(hc.border, "#222222")
        XCTAssertNotEqual(hc.fg.muted, "#9a9a9a")
        XCTAssertGreaterThanOrEqual(contrastRatio(hc.fg.muted, "#f4f4f4") ?? 0, 4.5)
    }

    /// `color` draws dark; only its appearance-neutral keys (accent, Space colours) reach light, where
    /// `colorLight` keys win. Backgrounds, text and status colours chosen for dark stay out of light.
    func testColorLayersUnderColorLight() throws {
        let t = try Theme.layered(user: [
            "color": ["accent": "#ffffff", "workspaces": ["#123456"], "warn": "#111111", "bg": ["base": "#101010"], "fg": ["primary": "#f0f0f0"]],
            "colorLight": ["warn": "#222222", "bg": ["sidebar": "#eeeeee"]],
        ])
        XCTAssertEqual(t.color.accent, "#ffffff")
        XCTAssertEqual(t.color.warn, "#111111")
        XCTAssertEqual(t.color.bg.base, "#101010")
        XCTAssertEqual(t.colorLight.accent, "#ffffff")
        XCTAssertEqual(t.colorLight.workspaces, ["#123456"])
        XCTAssertEqual(t.colorLight.warn, "#222222")
        XCTAssertEqual(t.colorLight.bg.sidebar, "#eeeeee")
        XCTAssertEqual(t.colorLight.bg.base, Theme.Colors.light.bg.base)
        XCTAssertEqual(t.colorLight.fg, Theme.Colors.light.fg)
        XCTAssertEqual(t.resolved(dark: true).color, t.color)
        XCTAssertEqual(t.resolved(dark: false).color.warn, "#222222")
    }

    /// Every accent swatch Settings offers, picked for dark, reads as link text in light (4.5:1 on the
    /// light backgrounds) and still marks the selected row (3:1). An accent that already passes is drawn as written.
    func testLightAccentReadsAsText() throws {
        for hex in ["#ffffff", "#77a7ff", "#55c3e8", "#f5d90a", "#ff4fa3"] {
            let light = try Theme.layered(user: ["color": ["accent": hex]]).resolved(dark: false).color
            for bg in [light.bg.base, light.bg.sidebar, light.bg.raised] {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(light.accent, bg)), 4.5, hex)
            }
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(light.accent, light.bg.selected)), 3, hex)
        }
        XCTAssertEqual(try Theme.layered(user: ["color": ["accent": "#ffffff"]]).resolved(dark: true).color.accent, "#ffffff")
        XCTAssertEqual(Theme().resolved(dark: false).color.accent, Theme.Colors.light.accent)
    }

    func testNeutralStructureAndSelectedTextContrast() throws {
        for var colors in [Theme.Colors(), Theme.Colors.light] {
            let separator = colors.resolvedBorder
            colors.accent = "#ff4fa3"
            XCTAssertEqual(colors.resolvedBorder, separator)
            colors.border = "#123456"
            XCTAssertEqual(colors.resolvedBorder, "#123456")
            for text in [colors.fg.primary, colors.fg.secondary, colors.fg.muted] {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(text, colors.bg.selected)), 4.5)
            }
        }
    }

    func testRowSelectionContrastAndCustomColors() throws {
        for light in [false, true] {
            var colors = Theme().resolved(dark: !light).color
            let solid = colors.rowSelection(glass: false, light: light)
            XCTAssertEqual(solid.fill, colors.bg.selected)
            let glass = colors.rowSelection(glass: true, light: light)
            XCTAssertEqual(glass.cue, colors.accent)
            XCTAssertLessThan(try XCTUnwrap(parseHexColor(glass.fill)).a, 1)
            for surface in [colors.bg.base, colors.bg.sidebar, colors.bg.raised] {
                for fg in [colors.fg.primary, colors.fg.secondary] {
                    XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(fg, glass.fill, backing: surface)), 4.5)
                }
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(contrastRatio(glass.cue, glass.fill, backing: surface)), 3)
            }
            colors.accent = "#ffffff00"
            XCTAssertEqual(colors.rowSelection(glass: true, light: light).cue, colors.fg.primary)
            colors.bg.selected = "#78787840"
            colors.accent = colors.bg.sidebar
            let custom = colors.rowSelection(glass: true, light: light)
            XCTAssertEqual(custom.fill, colors.bg.selected)
            XCTAssertEqual(custom.cue, colors.fg.primary)
        }
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#000", "#ffffff00", backing: "#000")), 1)
        XCTAssertEqual(try XCTUnwrap(contrastRatio("#000", "#ffffff00", backing: "#fff")), 21)
    }

    func testRadiusAndGlassDefaultsAndOverrides() throws {
        let def = Theme()
        XCTAssertEqual(def.radius, 8)
        XCTAssertTrue(def.window.glass)
        XCTAssertTrue(def.cssVariables.contains("--radius: 8.0px;"))

        let sharp = try Theme.layered(user: ["radius": 0, "window": ["glass": false]])
        XCTAssertEqual(sharp.radius, 0)
        XCTAssertFalse(sharp.window.glass)
        XCTAssertTrue(sharp.cssVariables.contains("--radius: 0.0px;"))

        // Legacy theme.json omitting radius and glass gets the defaults; negative radius clamps to 0 in CSS.
        let legacy = try Theme.layered(user: ["window": ["address": "palette", "newTab": "mark"]])
        XCTAssertEqual(legacy.radius, 8)
        XCTAssertTrue(legacy.window.glass)
        XCTAssertEqual(legacy.window.newTab, .mark)

        let negative = try Theme.layered(user: ["radius": -4])
        XCTAssertEqual(negative.radius, 0)
        XCTAssertTrue(negative.cssVariables.contains("--radius: 0.0px;"))
    }
}
