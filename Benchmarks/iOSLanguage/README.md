# Swift and Objective-C host costs on iOS

Both hosts use UIKit and WebKit. This experiment asks how much implementing the calls in Swift or Objective-C changes the time to create a browser view, navigate, and switch live tabs. Each app contains only the small host under test and the same native driver.

## Results on December 13, 2026

**Retain Swift for this release.** Objective-C reached the first rendered page marker earlier in 8 of 12 pairs. Swift finished the synchronous work to issue the first request earlier in 8 of 12 pairs. The warm and second-view render measurements each split evenly. These results give no consistent reason to rewrite the Swift host.

The Mac mini had an Apple M4, macOS 26.7, Xcode 27.0, Swift 6.4 and Clang 21.0.0. Both apps ran on the same iPhone 17e simulator with iOS 27.0. Every measured page reported a 390 × 719 CSS viewport at 3× and 7,596 CSS pixels of content height. After calibration, 24 app processes completed 72 verified page loads and 960 timed selections.

| Duration in ms | Swift median | Objective-C median | Median paired difference, Swift minus Objective-C | Middle half of differences |
| --- | ---: | ---: | ---: | ---: |
| First view through issuing the request | 151.32 | 155.03 | −3.78 | −13.39 to +35.23 |
| First view through rendered marker | 797.00 | 775.68 | +22.61 | −14.88 to +67.62 |
| Warm navigation through rendered marker | 46.76 | 47.19 | +3.92 | −16.11 to +12.50 |
| Second view through issuing the request | 13.22 | 8.34 | +4.09 | −0.02 to +6.61 |
| Second view through rendered marker | 472.36 | 463.56 | −0.15 | −14.62 to +15.96 |
| Live switch, per-process median | 1.873 | 1.837 | −0.155 | −0.292 to +0.186 |
| Live switch, per-process p95 | 4.771 | 4.322 | −0.098 | −2.062 to +2.516 |

Order and run-to-run variation matter. The median paired difference in live switch time was −0.244 ms with Swift first and +0.207 ms with Objective-C first. The first rendered marker favored Objective-C in both orders by about 21–23 ms, but the combined first-page median across both apps fell from 849.5 ms in the first six measured pairs to 696.3 ms in the last six. Every paired interquartile range crossed zero. The browser engine and simulator account for much of the work, and the measurements cannot identify the language as the sole cause.

See the [per-process CSV](observations.csv) and [complete observations with toolchain, executable and source digests](observations.jsonl).

## Controls

- The [Swift implementation](Host.swift) uses Swift 6 with `-O` and whole-module optimization. The [Objective-C implementation](Host.m) uses Clang with `-O2` and ARC. Both target arm64 iOS Simulator, with the same SDK, deployment target, UI and device class.
- A shared [Objective-C driver](Driver.m) performs the same protocol dispatch, timing, checks, lifecycle handling, layout and result writing in both executables. Calls into the Swift host include Objective-C interoperability and URL conversions. Each implementation creates and configures its own views, loads its own requests, swaps views and updates the native address label.
- The [runner](run.py) creates a disposable iPhone 17e simulator and installs distinct apps. Every launch has a new process and a new ephemeral website data store shared by the two views. The first pair is calibration. The runner alternates which language goes first in each measured pair. It terminates each app before launching the next.
- Each process loads the [same local fixture](fixture.html) three times with caching disabled. The first load creates a view and store. The second reuses that view, and the third adds another view in the same store. The page builds 600 cards, changes 200 after the first animation callback and forces layout. A second animation callback publishes the page name, CSS viewport, scale and content height in the title. There are no JavaScript bridges.
- The driver checks navigation completion, title, address, active window, attached view, dimensions and store identity. It alternates the two rendered tabs 42 times, checking the visible page and address after every selection. It drops the first two switches. The server requires exactly three requests to the built-in pages per launch.
- The [summary](summarize.py) checks source digests, pairing and order, app identity, content and viewport equality, valid timings and completeness. The raw results retain both calibration observations. The CSV excludes calibration.

## What the columns mean

All durations are milliseconds. `issue` ends when the native load call returns. `ready` uses the same start and runs through navigation completion and observation of the final title. This includes scheduling and WebKit work. `first` includes store setup, view creation and presentation. `again` is a warm navigation. `other` creates a second view. A switch times the synchronous detach, attach, frame assignment and address label update. The per-process p95 uses nearest rank. Paired differences subtract Objective-C from Swift, so negative values favor Swift. Quartiles use inclusive interpolation. Each process has equal weight in the summary.

These are simulator measurements. Timing starts after the scene becomes active. App startup, physical display latency, energy, thermal throttling and network performance on a real phone are outside the test. The synthetic host doesn't run angl's model, history, filters or tab tree. See the [full iOS application measurements](../iOS/README.md) for that comparison.

## Run again

Use an Apple silicon Mac with Xcode and its iOS 27 simulator runtime, the iPhone 17e device type, and Python 3.10 or newer. Run from this directory with an otherwise quiet host. The command builds ad hoc simulator executables with the active Xcode toolchain and deletes only its own fresh simulator. It refuses to overwrite data.

```sh
python3 run.py --rounds 12 --output new.jsonl
python3 summarize.py new.jsonl --csv new.csv
```

To recompute the archived results without Xcode, run `python3 summarize.py`.
