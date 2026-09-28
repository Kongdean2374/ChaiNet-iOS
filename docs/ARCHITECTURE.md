# Architecture and measurement contract

The workspace started empty; there was no existing iOS project or repository to migrate. `project.yml` defines the app and test target. Source modules are arranged by responsibility, leaving the live HTTP provider behind `MeasurementProviding`.

## State machine

`idle → discovery → latency → download → upload → analysis → completed`; cancellation and errors lead to `cancelled` or `failed`. HTTP latency probes run concurrently during each throughput stage. `NWPathMonitor` records observed interface changes. DNS timing comes from `URLSessionTaskMetrics` only when an actual lookup occurs; a reused connection yields unavailable. HTTP failures must not be classified as IP packet loss. Loaded HTTP latency deltas are evidence of congestion only for the tested server path.

## Algorithms

For each direction, a policy supplies minimum, target and maximum time; after the minimum, sufficient stable samples can finish early. At target time, unreliable measurements extend in small steps until the hard maximum. Each throughput sample uses its measured wall-clock interval, not an assumed 200 ms interval. Statistics retain percentiles and sustained windows alongside all raw samples. Reliability combines sample count, post-ramp coefficient of variation, rolling trend, percentile spread and connection failures. The chart expands immediately and shrinks toward the current range gradually.

Estimate uses policy plus either historical throughput, a brief non-result preflight, or broad no-history assumptions. The preflight includes connection setup, so its throughput is a rough tier, not a calibrated speed estimate. Server discovery loads up to 12 HTTPS manifest entries, probes each three times and ranks available servers. It has one built-in provider; independently hosted entries are necessary for a meaningful two-server comparison. Multi-server aggregate stress remains unavailable.

## Integrity boundaries

HTTP request RTT includes HTTP/TLS setup and is not ICMP RTT. Failed HTTP probes indicate request failure, not IP packet loss. Public IP, Wi-Fi names, radio metrics, TLS metrics and ASN remain absent unless collected by a lawful explicit source. Tests require an actual iOS build and device measurements before results can be considered validated.
