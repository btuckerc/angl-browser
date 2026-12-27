# iOS performance checks

The reference is a plain WKWebView. Each pair shares the website data store, loopback origin and page area. The browser retains its normal navigation delegates, rule list and native controls. All tests run on a disposable simulator in an optimized Release configuration with test visibility enabled. They run outside the distribution archive.

## Results for angl 0.7.0

On the iPad Pro simulator, the median Speedometer 3.1 score was **28.77 for angl** and **28.51 for a plain WKWebView**. angl led in 6 of 6 alternating pairs. The individual scores ranged from 28.56 to 28.93 for angl and 28.29 to 28.71 for the plain view. Both hosts use the same WebKit engine.

The table shows medians in milliseconds. The grid measures a local page through a second animation-frame callback. The last column measures the synchronous work to switch between two live tabs in a 30-tab tree.

| Simulator | Grid in angl | Grid in plain WKWebView | Tab switch in angl |
| --- | ---: | ---: | ---: |
| iPad Pro 13″ · iPadOS 26.0 | 26.0 | 24.5 | 6.07 |
| iPhone 17 Pro · iOS 26.0 | 27.0 | 24.5 | 5.11 |
| iPhone SE (3rd gen) · iOS 18.5 | 24.5 | 23.0 | 2.88 |

The simulator measurements ran on an Apple M2 Max using Xcode 27.2 on macOS 27.0. They use the source snapshot for TestFlight build `202612131219` (`eba3f9055e25d7e8333045778e6f72305caff228`). The signed device archive and the iOS 27 and iPadOS 27 functional tests used the Apple M4 Mini and Xcode 27.0. Simulator executables and the signed device executable are different binaries.

Download the [page and tab measurements](interaction.jsonl) and [individual Speedometer iterations](speedometer.jsonl). To validate them and print the medians, run the following command from the repository root.

```sh
python3 Benchmarks/iOS/summarize.py Benchmarks/iOS/interaction.jsonl Benchmarks/iOS/speedometer.jsonl
```

## Local page and tab switching

From the repository root on macOS, run the following with Xcode 27 and XcodeGen 2.46 installed.

```sh
iOS/scripts/build.sh performance "$SIMULATOR_ID"
```

[BrowserPerformanceTests](../../iOS/SupportTests/BrowserPerformanceTests.swift) records twelve measured navigations per host after one warm-up pair. Each round alternates who loads first. [The local page](../../iOS/TestKit/LoopbackServer.swift) creates a 600-item grid, changes 200 items on the first animation callback and reads layout. It reports elapsed page time through the second callback. This metric includes frame scheduling. It is distinct from first contentful paint, total app launch time and input latency.

The same test then switches between two live tabs with 30 tabs in the tree. It drops two warm-up observations and captures forty synchronous selection and view-update durations. Paint and compositing can continue afterward. Background tabs are lazy.

## Speedometer

Run the following from the repository root with an iPad Pro simulator at its normal screen size.

```sh
python3 Benchmarks/iOS/speedometer.py "$SIMULATOR_ID" --rounds 6
```

The runner checks the SHA-256 of the pinned [Speedometer 3.1 archive](https://github.com/WebKit/Speedometer/tree/1386415be8fef2f6b6bbdbe1828872471c5d802a), serves its files on loopback, and adds a test to a temporary project. Use `--archive PATH` to supply the same tarball offline. The runner removes the temporary project when it exits. It does not change the browser sources.

Two live web views alternate first position across rounds. Both get the full page area with the iPad sidebar collapsed. The test rejects interrupted, hidden or resized runs and requires matching viewports, all 20 suites and ten scores per run. Each observation is the average of those ten iterations. The summary reports the median of the observations for each host. Higher scores indicate better benchmark performance.

These local simulator comparisons measure host overhead and regressions under controlled conditions. They cannot establish physical device latency, network behavior, battery impact or a ranking against Safari or non-WebKit engines. Avoid comparing these scores to the Windows results on different hardware.
