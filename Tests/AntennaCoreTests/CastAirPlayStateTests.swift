import AntennaCore
import Testing

@Suite struct CastAirPlayStateTests {
    @Test func idleIgnoresRouteChangesAndStopsAndFailures() {
        var state: CastAirPlayState = .idle

        #expect(state.handle(.routeChanged(active: true, name: "Living Room TV")) == nil)
        #expect(state == .idle)

        #expect(state.handle(.routeChanged(active: true, name: nil)) == nil)
        #expect(state == .idle)

        #expect(state.handle(.routeChanged(active: false, name: "Living Room TV")) == nil)
        #expect(state == .idle)

        #expect(state.handle(.stop(reason: "AirPlay stopped")) == nil)
        #expect(state == .idle)

        #expect(state.handle(.failure("Transient error")) == nil)
        #expect(state == .idle)
    }

    @Test func preparedActivatesOnRouteSelection() {
        var state: CastAirPlayState = .idle

        #expect(state.handle(.prepare) == nil)
        #expect(state == .prepared)

        let update = state.handle(.routeChanged(active: true, name: "Living Room TV"))
        #expect(update == .changed(active: true, message: "Living Room TV"))
        #expect(state == .active("Living Room TV"))
    }

    @Test func unnamedAndBlankRoutesFallBackToAirPlay() {
        var nilState: CastAirPlayState = .idle
        #expect(nilState.handle(.prepare) == nil)
        #expect(nilState.handle(.routeChanged(active: true, name: nil)) == .changed(active: true, message: "AirPlay"))
        #expect(nilState == .active("AirPlay"))

        var emptyState: CastAirPlayState = .idle
        #expect(emptyState.handle(.prepare) == nil)
        #expect(emptyState.handle(.routeChanged(active: true, name: "")) == .changed(active: true, message: "AirPlay"))
        #expect(emptyState == .active("AirPlay"))

        var whitespaceState: CastAirPlayState = .idle
        #expect(whitespaceState.handle(.prepare) == nil)
        #expect(whitespaceState.handle(.routeChanged(active: true, name: "  \t\n  ")) == .changed(active: true, message: "AirPlay"))
        #expect(whitespaceState == .active("AirPlay"))
    }

    @Test func namedRouteTrimsSurroundingWhitespace() {
        var state: CastAirPlayState = .idle
        #expect(state.handle(.prepare) == nil)

        let first = state.handle(.routeChanged(active: true, name: "  Bedroom Apple TV \n\t"))
        #expect(first == .changed(active: true, message: "Bedroom Apple TV"))
        #expect(state == .active("Bedroom Apple TV"))

        let switched = state.handle(.routeChanged(active: true, name: "\tOffice TV  "))
        #expect(switched == .changed(active: true, message: "Office TV"))
        #expect(state == .active("Office TV"))
    }

    @Test func activeReprepareRetainsExistingRoute() {
        var state: CastAirPlayState = .idle
        #expect(state.handle(.prepare) == nil)
        #expect(state.handle(.routeChanged(active: true, name: "Living Room TV")) == .changed(active: true, message: "Living Room TV"))

        #expect(state.handle(.prepare) == nil)
        #expect(state == .active("Living Room TV"))
    }

    @Test func duplicateRouteCallbackEmitsNoUpdate() {
        var state: CastAirPlayState = .idle
        #expect(state.handle(.prepare) == nil)
        #expect(state.handle(.routeChanged(active: true, name: "Living Room TV")) == .changed(active: true, message: "Living Room TV"))

        #expect(state.handle(.routeChanged(active: true, name: "Living Room TV")) == nil)
        #expect(state == .active("Living Room TV"))

        #expect(state.handle(.routeChanged(active: true, name: "  Living Room TV\n")) == nil)
        #expect(state == .active("Living Room TV"))

        var fallbackState: CastAirPlayState = .idle
        #expect(fallbackState.handle(.prepare) == nil)
        #expect(fallbackState.handle(.routeChanged(active: true, name: nil)) == .changed(active: true, message: "AirPlay"))
        #expect(fallbackState.handle(.routeChanged(active: true, name: "   ")) == nil)
        #expect(fallbackState == .active("AirPlay"))
    }

    @Test func routeDisconnectEndsActiveSessionAndIgnoresPrepared() {
        var preparedState: CastAirPlayState = .idle
        #expect(preparedState.handle(.prepare) == nil)
        #expect(preparedState.handle(.routeChanged(active: false, name: nil)) == nil)
        #expect(preparedState == .prepared)

        var activeState: CastAirPlayState = .idle
        #expect(activeState.handle(.prepare) == nil)
        #expect(activeState.handle(.routeChanged(active: true, name: "Living Room TV")) == .changed(active: true, message: "Living Room TV"))

        let update = activeState.handle(.routeChanged(active: false, name: nil))
        #expect(update == .changed(active: false, message: "AirPlay disconnected"))
        #expect(activeState == .idle)
    }

    @Test func explicitStopEndsActiveSessionWithProvidedReason() {
        var state: CastAirPlayState = .idle
        #expect(state.handle(.prepare) == nil)
        #expect(state.handle(.routeChanged(active: true, name: "Living Room TV")) == .changed(active: true, message: "Living Room TV"))

        let update = state.handle(.stop(reason: "AirPlay stopped"))
        #expect(update == .changed(active: false, message: "AirPlay stopped"))
        #expect(state == .idle)

        #expect(state.handle(.stop(reason: "AirPlay stopped")) == nil)
        #expect(state == .idle)
    }

    @Test func failureTransitionsPreparedAndActiveToIdle() {
        var preparedState: CastAirPlayState = .idle
        #expect(preparedState.handle(.prepare) == nil)
        #expect(preparedState.handle(.failure("AirPlay disconnected before playback started")) == .failed("AirPlay disconnected before playback started"))
        #expect(preparedState == .idle)

        var activeState: CastAirPlayState = .idle
        #expect(activeState.handle(.prepare) == nil)
        #expect(activeState.handle(.routeChanged(active: true, name: "Living Room TV")) == .changed(active: true, message: "Living Room TV"))
        #expect(activeState.handle(.failure("The AirPlay stream could not play")) == .failed("The AirPlay stream could not play"))
        #expect(activeState == .idle)
    }

    @Test func canceledPickerStopFromPreparedResetsSilently() {
        var state: CastAirPlayState = .idle
        #expect(state.handle(.prepare) == nil)
        #expect(state == .prepared)

        #expect(state.handle(.stop(reason: "AirPlay stopped")) == nil)
        #expect(state == .idle)
    }

    private func switching() -> CastAirPlayState {
        var state: CastAirPlayState = .idle
        _ = state.handle(.prepare)
        _ = state.handle(.routeChanged(active: true, name: nil))
        #expect(state.handle(.itemReplaced) == nil)
        return state
    }

    // cast-8
    @Test func routeLostByAntennasOwnChangeWaitsForItsReturn() {
        var state = switching()
        #expect(state.handle(.routeChanged(active: false, name: nil)) == nil)
        #expect(state.isWaiting)
        #expect(state.isConnected)
        #expect(state.handle(.itemReplaced) == nil)
        #expect(state.isWaiting, "another channel does not bring the TV back")
        #expect(state.handle(.playing) == nil)
        #expect(state.isWaiting, "playing without the TV does not either")
        #expect(state.handle(.routeChanged(active: true, name: nil)) == nil)
        #expect(state == .active("AirPlay"))
        #expect(state.handle(.returnTimeOver) == nil, "a late timer ends nothing")
        #expect(state.handle(.routeChanged(active: false, name: nil)) == .changed(active: false, message: "AirPlay disconnected"))
    }

    // cast-8
    @Test func routeThatStaysAwayEndsAfterTheWait() {
        var state = switching()
        #expect(state.handle(.returnTimeOver) == nil)
        _ = state.handle(.routeChanged(active: false, name: nil))
        #expect(state.handle(.returnTimeOver) == .changed(active: false, message: "AirPlay disconnected"))
        #expect(state == .idle)
    }

    // cast-8
    @Test func routeLostAfterTheNewChannelPlaysEndsAtOnce() {
        var state = switching()
        #expect(state.handle(.playing) == nil)
        #expect(state == .active("AirPlay"))
        #expect(state.handle(.routeChanged(active: false, name: nil)) == .changed(active: false, message: "AirPlay disconnected"))
    }

    // cast-8
    @Test func stopAndFailureEndTheWait() {
        var stopped = switching()
        _ = stopped.handle(.routeChanged(active: false, name: nil))
        var failed = stopped
        #expect(stopped.handle(.stop(reason: "AirPlay stopped")) == .changed(active: false, message: "AirPlay stopped"))
        #expect(failed.handle(.failure("broken")) == .failed("broken"))
        #expect(stopped == .idle && failed == .idle)
        #expect(stopped.handle(.returnTimeOver) == nil)
    }
}
