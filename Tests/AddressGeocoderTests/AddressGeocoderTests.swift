import Testing
import Contacts
import CoreLocation
import MapKit
import Synchronization
@testable import AddressGeocoder

private final class StubGeocoder: Geocoder {
    enum Outcome: Sendable { case coordinate(Double), noMatch, failure(GeocodingError) }
    let outcome: Outcome
    private let callCount = Mutex(0)
    var calls: Int { callCount.withLock { $0 } }

    init(_ outcome: Outcome) { self.outcome = outcome }

    func coordinate(for postalAddress: CNPostalAddress) async throws(GeocodingError) -> CLLocationCoordinate2D? {
        callCount.withLock { $0 += 1 }
        switch outcome {
        case .coordinate(let value): return CLLocationCoordinate2D(latitude: value, longitude: value)
        case .noMatch: return nil
        case .failure(let error): throw error
        }
    }
}

private let address = CNPostalAddress()

@Suite struct FailoverGeocoderTests {
    @Test func returnsFirstMatch() async throws {
        let first = StubGeocoder(.coordinate(1)), second = StubGeocoder(.coordinate(2))
        let result = try await FailoverGeocoder(providers: [first, second]).coordinate(for: address)
        #expect(result?.latitude == 1)
        #expect(second.calls == 0)
    }

    @Test func failsOverOnNoMatchAndOnErrors() async throws {
        let providers: [StubGeocoder] = [.init(.noMatch), .init(.failure(.unavailable)), .init(.coordinate(3))]
        let result = try await FailoverGeocoder(providers: providers).coordinate(for: address)
        #expect(result?.latitude == 3)
    }

    @Test func invalidRequestDoesNotFailOver() async {
        let first = StubGeocoder(.failure(.invalidRequest)), second = StubGeocoder(.coordinate(2))
        await #expect(throws: GeocodingError.invalidRequest) {
            try await FailoverGeocoder(providers: [first, second]).coordinate(for: address)
        }
        #expect(second.calls == 0)
    }

    @Test func offlineDoesNotFailOver() async {
        let first = StubGeocoder(.failure(.offline)), second = StubGeocoder(.coordinate(2))
        await #expect(throws: GeocodingError.offline) {
            try await FailoverGeocoder(providers: [first, second]).coordinate(for: address)
        }
        #expect(second.calls == 0)
    }

    @Test func recognizesOfflineURLErrors() {
        #expect(isOfflineError(URLError(.notConnectedToInternet)))
        #expect(isOfflineError(URLError(.dataNotAllowed)))
        #expect(!isOfflineError(URLError(.networkConnectionLost)))
        #expect(!isOfflineError(URLError(.timedOut)))
        let wrapped = NSError(domain: MKErrorDomain, code: 4,
                              userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        #expect(isOfflineError(wrapped))
    }

    @Test func noProvidersIsAConfigurationErrorNotNoMatch() async {
        await #expect(throws: GeocodingError.unauthorized) {
            try await FailoverGeocoder(providers: []).coordinate(for: CNPostalAddress())
        }
    }

    @Test func allNoMatchReturnsNil() async throws {
        let result = try await FailoverGeocoder(providers: [StubGeocoder(.noMatch), StubGeocoder(.noMatch)])
            .coordinate(for: address)
        #expect(result == nil)
    }

    @Test func rethrowsLastErrorWhenNothingMatches() async {
        let providers: [StubGeocoder] = [.init(.noMatch), .init(.failure(.unauthorized))]
        await #expect(throws: GeocodingError.unauthorized) {
            try await FailoverGeocoder(providers: providers).coordinate(for: address)
        }
    }

    @Test func rateLimitedProviderIsLeftOutUntilCleared() async throws {
        let limited = StubGeocoder(.failure(.rateLimited)), backup = StubGeocoder(.coordinate(2))
        let geocoder = FailoverGeocoder(providers: [limited, backup])

        _ = try await geocoder.coordinate(for: address)
        _ = try await geocoder.coordinate(for: address)
        #expect(limited.calls == 1)

        await geocoder.clearRateLimits()
        _ = try await geocoder.coordinate(for: address)
        #expect(limited.calls == 2)
    }

    @Test func aRateLimitedOnlyProviderIsNotAskedAgainAndNothingWaits() async {
        let limited = StubGeocoder(.failure(.rateLimited))
        let geocoder = FailoverGeocoder(providers: [limited])

        for _ in 0..<3 {
            await #expect(throws: GeocodingError.rateLimited) { try await geocoder.coordinate(for: address) }
        }

        #expect(limited.calls == 1)
    }

    /// The provider that is left out might have found it, so the address must not be stored as a no match.
    @Test func noMatchWhileAnotherProviderIsLeftOutLeavesTheAddressForLater() async {
        let limited = StubGeocoder(.failure(.rateLimited))
        let geocoder = FailoverGeocoder(providers: [StubGeocoder(.noMatch), limited])

        await #expect(throws: GeocodingError.rateLimited) { try await geocoder.coordinate(for: address) }
        await #expect(throws: GeocodingError.rateLimited) { try await geocoder.coordinate(for: address) }
        #expect(limited.calls == 1)
    }
}

@Suite struct ResponseParsingTests {
    @Test func mapsi() throws {
        let json = #"{"results":[{"coordinates":{"lat":48.8584,"lon":2.2945},"formatted_address":"x"}]}"#
        let c = try MapsiGeocoder.parse(Data(json.utf8))
        #expect(c?.latitude == 48.8584 && c?.longitude == 2.2945)
        #expect(try MapsiGeocoder.parse(Data(#"{"results":[]}"#.utf8)) == nil)
    }

    @Test func googleOK() throws {
        let json = #"{"status":"OK","results":[{"geometry":{"location":{"lat":37.4,"lng":-122.1}}}]}"#
        let c = try GoogleGeocoder.parse(Data(json.utf8))
        #expect(c?.latitude == 37.4 && c?.longitude == -122.1)
    }

    @Test func googleZeroResultsIsNoMatch() throws {
        #expect(try GoogleGeocoder.parse(Data(#"{"status":"ZERO_RESULTS","results":[]}"#.utf8)) == nil)
    }

    @Test(arguments: [
        ("OVER_QUERY_LIMIT", GeocodingError.rateLimited),
        ("REQUEST_DENIED", .unauthorized),
        ("INVALID_REQUEST", .invalidRequest),
        ("UNKNOWN_ERROR", .unavailable),
    ])
    func googleErrorStatuses(status: String, expected: GeocodingError) {
        #expect(throws: expected) {
            try GoogleGeocoder.parse(Data(#"{"status":"\#(status)"}"#.utf8))
        }
    }
}

@Suite struct GoogleRequestTests {
    private let address: CNPostalAddress = {
        let a = CNMutablePostalAddress()
        a.street = "1 Infinite Loop"
        a.city = "Cupertino"
        return a
    }()

    @Test func sendsBundleIdentifierHeader() {
        let geocoder = GoogleGeocoder(apiKey: "k", bundleIdentifier: "com.example.app")
        let request = geocoder.makeRequest(for: address)
        #expect(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier") == "com.example.app")
        #expect(request.url?.absoluteString.contains("key=k") == true)
    }

    @Test func omitsHeaderWithoutBundleIdentifier() {
        let geocoder = GoogleGeocoder(apiKey: "k", bundleIdentifier: nil)
        #expect(geocoder.makeRequest(for: address).value(forHTTPHeaderField: "X-Ios-Bundle-Identifier") == nil)
    }
}

private struct CancelledSecondProviderGeocoder: Geocoder {
    func coordinate(for address: CNPostalAddress) async throws(GeocodingError) -> CLLocationCoordinate2D? {
        // Like URLSession and MapKit, report cancellation as an ordinary failure.
        do { try await Task.sleep(for: .seconds(60)) } catch { throw .unavailable }
        return nil
    }
}

@Suite struct FailoverCancellationTests {
    @Test func cancelledTaskDoesNotReachTheNextProvider() async {
        let backup = StubGeocoder(.coordinate(2))
        let geocoder = FailoverGeocoder(providers: [CancelledSecondProviderGeocoder(), backup])
        let task = Task { try await geocoder.coordinate(for: address) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()

        await #expect(throws: GeocodingError.cancelled) { try await task.value }
        #expect(backup.calls == 0)
    }
}
