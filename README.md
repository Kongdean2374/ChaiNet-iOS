# ChaiNet

Native SwiftUI network measurement app, iOS 26+. XcodeGen generates the Xcode project from `project.yml`. Build and test on macOS with Xcode and XcodeGen:

```sh
xcodegen generate
xcodebuild test -project ChaiNet.xcodeproj -scheme ChaiNet -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO
```

The live path uses Cloudflare's public `__down` and `__up` endpoints. HTTP request RTT and failure rate must not be called ICMP ping or IP packet loss. A single edge provider does not constitute multi-server verification: selecting multi-server mode reports unavailable until independently verifiable endpoints are provided. Public IP is observed from Cloudflare's trace endpoint when available; SSID/BSSID remain unavailable without the required iOS conditions and permissions. Export redacts network addresses by default. `MockMeasurementProvider` is for tests and development; the main app uses `LiveMeasurementProvider`.

The GitHub Actions workflow builds for Simulator, runs tests, then builds an unsigned iOS device `.app` and packages it as `ChaiNet-unsigned.ipa`. It cannot be installed without subsequent signing outside CI.

To run an independently verifiable multi-server comparison, deploy the included `measurement-server` in at least two locations and supply an HTTPS manifest URL in the app. The built-in Cloudflare edge is one provider and must not be counted as a regional multi-server deployment.
