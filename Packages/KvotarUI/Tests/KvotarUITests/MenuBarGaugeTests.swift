import XCTest
import KvotarCore
@testable import KvotarUI

/// **The gauge styles** (`MenuBarStyle.paceBars` / `.paceRings`, issue #41) draw the same reading
/// as the text row: the quota left in the limit the text shows, against the time left before that
/// limit resets, in the row's own colour, with a word whenever the row is not calm. These pin the
/// numbers, frames and words the formatter hands the view, on synthetic readings.
@MainActor
final class MenuBarGaugeTests: XCTestCase {

    private let now = LongLimitFixture.now
    private let day: TimeInterval = 86_400

    private func reading(primaryUsed: Double?, resetMinutes: Double? = 112,
                         weeklyUsed: Double = 20, weekLeft: TimeInterval = 5 * 86_400,
                         primaryWindow: Int = 18_000) -> QuotaSnapshot {
        QuotaSnapshot(tool: .claude, primaryUsedPct: primaryUsed,
                      primaryResetsAt: resetMinutes.map { now.addingTimeInterval($0 * 60) },
                      primaryWindowSeconds: primaryWindow,
                      secondaryUsedPct: weeklyUsed,
                      secondaryResetsAt: now.addingTimeInterval(weekLeft),
                      rateLimitReached: false, extraUsage: .disabled,
                      source: .oauth, planType: "max")
    }

    private var calmForecast: Forecast {
        Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: 600, burnRatePerMin: 0.05,
                 isEstimate: false, pollCount: 10)
    }

    /// Through the real classifier and formatter.
    private func menu(_ snapshot: QuotaSnapshot) -> ToolMenuBarDisplay {
        let state = StateEngine.classify(
            StateInputs(tool: .claude, snapshot: snapshot, health: .healthy,
                        forecast: calmForecast, trigger: .poll, now: now),
            isStale: false)
        return DisplayFormatter.toolMenuBar(tool: .claude, state: state, snapshot: snapshot,
                                            forecast: calmForecast, now: now)
    }

    /// The builder on a text row shaped as the formatter shapes it.
    private func gauge(_ dot: StatusDot, _ percent: String, _ slot: String?,
                       tone: MenuBarSlotTone = .plain, snapshot: QuotaSnapshot? = nil,
                       blocked: Bool = false, stale: Bool = false) -> MenuBarGauge {
        let display = ToolMenuBarDisplay(prefix: "CL", dot: dot, percentText: percent,
                                         timeSlot: slot, timeSlotTone: tone)
        return DisplayFormatter.menuBarGauge(
            display: display, snapshot: snapshot ?? reading(primaryUsed: 38), decision: nil,
            blocked: blocked, stale: stale, now: now)
    }

    // MARK: Everyday

    func testCalmIsTheFiveHourQuotaAgainstItsTimeWithNoWord() throws {
        let g = try XCTUnwrap(menu(reading(primaryUsed: 38)).gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.62, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(g.timeLeft), 112.0 / 300.0, accuracy: 0.0001)
        XCTAssertEqual(g.tone, .calm)
        XCTAssertEqual(g.frame, .plain)
        XCTAssertNil(g.word, "a calm row carries no word")
    }

    func testAnAmberFiveHourSaysItsReset() {
        let g = gauge(.amber, "30%", "↻3h10m")
        XCTAssertEqual(g.tone, .ahead)
        XCTAssertEqual(g.word, "↻3h10m", "not calm, no runway shown: the reset")
    }

    func testTheRunwayIsTheWordWhenTheTextShowsOne() {
        let g = gauge(.red, "4%", "◔~11m", tone: .runway)
        XCTAssertEqual(g.tone, .critical)
        XCTAssertEqual(g.word, "~11m")
    }

    func testAWindowNotStartedIsFullWithNoTick() throws {
        let g = try XCTUnwrap(menu(reading(primaryUsed: 0, resetMinutes: nil)).gauge)
        XCTAssertEqual(g.left, 1)
        XCTAssertNil(g.timeLeft)
    }

    // MARK: Weekly

    func testAWeeklyAheadOfPaceTakesTheGaugeAndSaysWk() throws {
        let display = menu(reading(primaryUsed: 29, resetMinutes: 226, weeklyUsed: 70,
                                   weekLeft: 4 * day))
        XCTAssertEqual(display.timeSlotTone, .weekly, "precondition: the weekly owns the slot")
        let g = try XCTUnwrap(display.gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.30, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(g.timeLeft), 4.0 / 7.0, accuracy: 0.001)
        XCTAssertEqual(g.tone, .ahead)
        XCTAssertEqual(g.word, "wk")
    }

    func testARedWeeklySaysWkWithItsReset() throws {
        let g = gauge(.red, "⚠wk 9%", "↻4d",
                      snapshot: reading(primaryUsed: 20, weeklyUsed: 91, weekLeft: 4 * day))
        XCTAssertEqual(g.frame, .plain)
        XCTAssertEqual(g.tone, .critical)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.09, accuracy: 0.0001)
        XCTAssertEqual(g.word, "wk ↻4d")
    }

    func testAWeeklyOnlyPlanSaysItsResetWithoutWk() {
        let weekly = reading(primaryUsed: 85, resetMinutes: 39 * 60, primaryWindow: 7 * 86_400)
        let g = gauge(.amber, "15%", "↻39h00m", snapshot: weekly)
        XCTAssertEqual(g.word, "↻39h", "the week is already the main window, and 00m drops")
    }

    // MARK: Blocks and money

    func testABlockIsAnEmptyRedOutlineWithItsReset() {
        let fiveHour = gauge(.red, "0%", "↻48m", snapshot: reading(primaryUsed: 100), blocked: true)
        XCTAssertEqual(fiveHour.frame, .blocked)
        XCTAssertEqual(fiveHour.left, 0)
        XCTAssertEqual(fiveHour.word, "↻48m")

        let weekly = gauge(.red, "⚠wk 0%", "↻3d",
                           snapshot: reading(primaryUsed: 20, weeklyUsed: 100, weekLeft: 3 * day),
                           blocked: true)
        XCTAssertEqual(weekly.frame, .blocked)
        XCTAssertEqual(weekly.left, 0)
        XCTAssertEqual(weekly.word, "wk ↻3d")
        XCTAssertNotNil(weekly.timeLeft, "the tick stays")
    }

    func testPayingWithCreditsIsAnOrdinaryTrackWithARedWord() {
        let spent = gauge(.red, "0%", "↻38h00m", snapshot: reading(primaryUsed: 100), blocked: true)
        let paying = spent.paying(word: "€ ↻38h")
        XCTAssertEqual(paying.frame, .plain, "it must not look blocked: the user can still work")
        XCTAssertEqual(paying.tone, .calm)
        XCTAssertEqual(paying.wordTone, .critical)
        XCTAssertEqual(paying.timeLeft, spent.timeLeft)
        XCTAssertEqual(paying.word, "€ ↻38h")
    }

    func testTakingTheChargingReplacementBackKeepsTheQuotaGauge() {
        let quota = gauge(.red, "0%", "↻48m", snapshot: reading(primaryUsed: 100), blocked: true)
        var charged = ToolMenuBarDisplay(prefix: "CL", dot: .red, percentText: "€",
                                         timeSlot: "↻48m", percentTone: .money)
            .with(gauge: quota.paying(word: "€ ↻48m"))
        charged.chargingUnderlay = .init(percentText: "0%", glyph: .none, percentTone: .plain,
                                         gauge: quota)
        XCTAssertEqual(charged.withoutChargingReplacement().gauge, quota)
    }

    // MARK: Reading quality

    func testAKnownMissingWindowIsABlueOutline() {
        let live = gauge(.neutral, "——", "est")
        XCTAssertEqual(live.frame, .noWindow)
        XCTAssertEqual(live.word, "——")
        let stale = gauge(.grey, "——", "est", stale: true)
        XCTAssertEqual(stale.frame, .noReading, "a stale session that ended is no reading")
        XCTAssertEqual(stale.word, "––")
    }

    func testNoReadingAndLoadingAreDashed() throws {
        let idle = gauge(.grey, "––", "est")
        XCTAssertEqual(idle.frame, .noReading)
        XCTAssertEqual(idle.word, "––")
        let loading = try XCTUnwrap(DisplayFormatter.loadingMenuBar(.codex).gauge)
        XCTAssertEqual(loading.frame, .noReading)
        XCTAssertEqual(loading.word, "…")
        XCTAssertNil(loading.left)
    }

    func testAStaleReadingIsGreyAtTheTextsLevelWithNoTick() throws {
        let display = DisplayFormatter.staleMenuBar(tool: .claude,
                                                    snapshot: reading(primaryUsed: 38), now: now)
        let g = try XCTUnwrap(display.gauge)
        XCTAssertEqual(try XCTUnwrap(g.left), 0.62, accuracy: 0.0001)
        XCTAssertNil(g.timeLeft, "a cached countdown would lie")
        XCTAssertEqual(g.tone, .stale)
        XCTAssertNil(g.word)
    }

    func testAStaleConfirmedBlockStaysRedWithItsName() {
        let g = gauge(.red, "⚠wk 0%", nil,
                      snapshot: reading(primaryUsed: 20, weeklyUsed: 100, weekLeft: 3 * day),
                      blocked: true, stale: true)
        XCTAssertEqual(g.frame, .blocked)
        XCTAssertEqual(g.word, "wk")
        XCTAssertNil(g.timeLeft)
    }

    // MARK: Monthly

    func testAMonthlyWarningSaysMoWithItsRunwayOrReset() {
        let monthly = LongLimitFixture.monthlySnapshot(usedAmount: 3_000, monthElapsed: 0.4,
                                                       primaryUsed: nil)
        XCTAssertEqual(gauge(.amber, "40%", "◔~4d", snapshot: monthly).word, "mo ~4d")
        XCTAssertEqual(gauge(.amber, "40%", "↻17d", snapshot: monthly).word, "mo ↻17d")
        XCTAssertNil(gauge(.green, "40%", "↻17d", snapshot: monthly).word, "on pace: no word")
    }

    func testAStaleMonthlyKeepsItsResetAsAGreyWord() {
        let monthly = LongLimitFixture.monthlySnapshot(usedAmount: 3_000, monthElapsed: 0.4,
                                                       primaryUsed: nil)
        let g = gauge(.grey, "40%", "↻17d", snapshot: monthly, stale: true)
        XCTAssertEqual(g.word, "↻17d")
        XCTAssertEqual(g.wordTone, .stale)
        XCTAssertNil(g.timeLeft)
    }

    // MARK: Words and the render

    func testWholeHoursDropTheirMinutes() {
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻38h00m"), "↻38h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻10h00m"), "↻10h")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻3h10m"), "↻3h10m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻48m"), "↻48m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("◔~11m"), "~11m")
        XCTAssertEqual(DisplayFormatter.gaugeWord("↻3d"), "↻3d")
    }

    func testValuesAreClampedToTheGauge() {
        let g = MenuBarGauge(left: 1.2, timeLeft: -0.1, tone: .calm, word: nil)
        XCTAssertEqual(g.left, 1)
        XCTAssertEqual(g.timeLeft, 0)
    }

    func testTheRenderCarriesTheStyleAndDrawsGaugesOnlyWithTheirNumbers() {
        let display = menu(reading(primaryUsed: 38))
        let bars = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceBars,
                                                  claude: display, codex: nil)
        XCTAssertEqual(bars.style, .paceBars)
        XCTAssertTrue(bars.drawsGauges)

        let text = DisplayFormatter.menuBarRender(mode: .bothStacked, claude: display, codex: nil)
        XCTAssertEqual(text.style, .classic)
        XCTAssertFalse(text.drawsGauges)

        let handBuilt = ToolMenuBarDisplay(prefix: "CL", dot: .green, percentText: "62%",
                                           timeSlot: "↻1h52m")
        let fallback = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceRings,
                                                      claude: handBuilt, codex: nil)
        XCTAssertFalse(fallback.drawsGauges, "a line without numbers falls back to text")
    }

    func testThePhasesKeepTheStyle() {
        let render = DisplayFormatter.menuBarRender(mode: .bothStacked, style: .paceRings,
                                                    claude: menu(reading(primaryUsed: 38)),
                                                    codex: nil)
            .pulsing(until: now.addingTimeInterval(5), on: 0)
        XCTAssertEqual(MenuBarWidth.steadyForm(render).style, .paceRings)
        XCTAssertEqual(render.showingReminder(nil, on: 0).style, .paceRings)
    }

    func testSettingsStringsAndLabels() {
        XCTAssertEqual(MenuBarStyle.allCases.map(\.rawValue), ["classic", "pace_bars", "pace_rings"])
        XCTAssertEqual(MenuBarStyle.settingsKey, "menu_bar_style")
        XCTAssertEqual(MenuBarStyle.allCases.map(\.label), ["Text", "Pace Bars", "Pace Rings"])
        XCTAssertEqual(MenuBarDisplayMode.bothStacked.label, "Both")
    }
}
