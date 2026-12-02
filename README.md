# AddressGeocoder

A small Swift package that turns a `CNPostalAddress` into a coordinate. It has a `Geocoder` protocol, three providers (MapKit, Google, Mapsi) and a failover that tries them in order.

It doesn't cache, count, limit or store anything. Whatever calls it decides when to ask, and how often.

## Requirements

- iOS 26
- Swift 6.3 / Xcode 26

## Installation

Add the package in Xcode (File > Add Package Dependencies), or in `Package.swift`:

```swift
.package(url: "https://github.com/shrtlist/AddressGeocoder", branch: "main")
```

then add the `AddressGeocoder` product to your target.

## Usage

```swift
import AddressGeocoder

let geocoder = GeocoderFactory.makeDefault(mapsiAPIKey: nil, googleAPIKey: "…")

do {
    if let coordinate = try await geocoder.coordinate(for: postalAddress) {
        // Found.
    } else {
        // No provider knows the address.
    }
} catch {
    // `error` is a `GeocodingError`.
}
```

`GeocoderFactory.makeDefault` builds a `FailoverGeocoder` of MapKit, then Google, then Mapsi. A provider without a key is left out, so with no keys the chain is MapKit only. Pass `includesMapKit: false` to leave MapKit out too. The package never reads a plist or the environment, so your app passes the keys in.

To choose the providers yourself, build the chain directly:

```swift
let geocoder = FailoverGeocoder(providers: [
    GoogleGeocoder(apiKey: googleKey),
    MapsiGeocoder(apiKey: mapsiKey),
])
```

## The `Geocoder` protocol

```swift
public protocol Geocoder: Sendable {
    func coordinate(for postalAddress: CNPostalAddress) async throws(GeocodingError) -> CLLocationCoordinate2D?
}
```

`coordinate(for:)` returns `nil` when the address has no match, and throws a `GeocodingError` when the service fails. Conform your own type to it to add a provider, or to mock one in tests.

| `GeocodingError` | Meaning |
|---|---|
| `rateLimited` | Quota or throttling hit. Ask again later. |
| `unavailable` | Network failure or server error. |
| `unauthorized` | Bad or missing credentials. Another provider may still work. |
| `invalidRequest` | The address itself is malformed. Every provider would reject it. |
| `offline` | No network connection. Every provider would fail. |
| `cancelled` | The calling task was cancelled before an answer arrived. |

## Failover

`FailoverGeocoder` tries each provider in order and returns the first coordinate found.

- It fails over on no match and on `rateLimited`, `unavailable` and `unauthorized`.
- It doesn't fail over on `invalidRequest` or `offline`, because every provider would fail the same way.
- A provider that reports `rateLimited` isn't asked again until `clearRateLimits()`. While one is left out, an address the others can't find throws `rateLimited` and not `nil`, so you don't record "no match" for an address the left-out provider might have found.
- Once the calling task is cancelled it throws `cancelled` and stops, so a cancelled caller never reaches the next, possibly billed, provider.
- With no providers at all it throws `unauthorized`, so a misconfiguration isn't mistaken for "no match".

## Request limits

There aren't any here. If you want to cap how many requests you make, count them in your app and don't call the geocoder once you're at the cap. Every request that reaches a provider can be billed, and the package has no way to know your budget.

## Providers

| Provider | Needs | Notes |
|---|---|---|
| `MapKitGeocoder()` | Nothing | Uses `MKGeocodingRequest`. |
| `GoogleGeocoder(apiKey:session:bundleIdentifier:)` | A Google Geocoding API key | Sends `X-Ios-Bundle-Identifier` (the host app's bundle identifier by default), so a key restricted to iOS apps is accepted. |
| `MapsiGeocoder(apiKey:session:)` | A Mapsi API key | |

The Google and Mapsi providers take a `URLSession`, so you can give them your own configuration or a stub in tests.

## Logging

The package logs through `OSLog` (subsystem `com.shrtlist.AddressGeocoder`, category `Geocoding`) when a provider is skipped for lack of a key, or when no provider is configured at all. It never logs an address.

## Tests

```
xcodebuild test -scheme AddressGeocoder -destination 'platform=iOS Simulator,name=<an iOS 26 simulator>'
```

## License

MIT. See [LICENSE](LICENSE).
