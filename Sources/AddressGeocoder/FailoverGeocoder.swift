//
//  FailoverGeocoder.swift
//  AddressGeocoder
//

@preconcurrency import Contacts
import CoreLocation

/// A geocoder that stops asking providers which report rate limiting.
public protocol RateLimitClearing: Geocoder {
    /// Asks every provider again from the next lookup on.
    func clearRateLimits() async
}

/// Tries each provider in order and returns the first coordinate found.
///
/// Fails over on no-match and on recoverable errors, but not on `.invalidRequest` or `.offline`.
/// A provider that reports `.rateLimited` isn't asked again until `clearRateLimits()`, which the caller
/// uses to start over, for example at the start of a batch. While one is left out, an address the others can't find throws `.rateLimited`
/// rather than counting as no match, so it is asked again later.
/// Stops without trying further providers once the calling task is cancelled.
/// With no providers at all it throws `.unauthorized`, so nothing is recorded as "no match".
public actor FailoverGeocoder: RateLimitClearing {
    private let providers: [any Geocoder]
    private var rateLimited: Set<Int> = []

    public init(providers: [any Geocoder]) {
        self.providers = providers
    }

    public func clearRateLimits() {
        rateLimited = []
    }

    public func coordinate(for postalAddress: CNPostalAddress) async throws(GeocodingError) -> CLLocationCoordinate2D? {
        guard !providers.isEmpty else { throw .unauthorized }
        var lastError: GeocodingError?

        for (index, provider) in providers.enumerated() where !rateLimited.contains(index) {
            do throws(GeocodingError) {
                if let coordinate = try await provider.coordinate(for: postalAddress) {
                    return coordinate
                }
            } catch .invalidRequest {
                throw .invalidRequest
            } catch .offline {
                throw .offline
            } catch {
                // Providers report a cancelled request as an ordinary failure, so ask the task
                // itself. Otherwise a cancelled caller would carry on to the next, possibly billed, provider.
                if Task.isCancelled { throw .cancelled }
                lastError = error
                if error == .rateLimited { rateLimited.insert(index) }
            }
        }

        if let lastError { throw lastError }
        if !rateLimited.isEmpty { throw .rateLimited }
        return nil
    }
}
