# Measuring angl

Each comparison changes one part of the browser where possible. The engine
and host comparisons answer different questions. [The platform
guide](../docs/ports.md) explains the compatibility and distribution
constraints behind each choice.

| Question | Experiment | Evidence |
| --- | --- | --- |
| How does the shipping Windows app perform on Winbox? | [angl, a minimal WebView2 host and the CEF sample](Windows/README.md) | [Launch, page and memory observations](Windows/winbox.csv) and [Speedometer](Windows/speedometer.csv) |
| What does angl add to a plain WKWebView? | [iPhone and iPad simulators](iOS/README.md) | [Page and tab timings](iOS/interaction.jsonl) and [Speedometer](iOS/speedometer.jsonl) |
| Does a Rust host improve WebView2 performance? | [C++ and Rust with matched controls](WindowsLanguage/README.md) | [20 pairs](WindowsLanguage/trials.csv) |
| Would rewriting the iOS host in Objective-C help? | [Swift and Objective-C with matched controls](iOSLanguage/README.md) | [12 pairs](iOSLanguage/observations.csv) |
| How should the first WebView2 profile start? | [Profile selection on Winbox](Windows/README.md#profile-choice) | [10 pairs](Windows/profiles.csv) |

## Rebuild the interactive report

Use Python 3.11 or newer at the repository root. The report contains the
measured values and works offline. Switch between experiments, then enable
individual trials to see their spread.

```sh
python3 Benchmarks/report.py performance.html
```

The report builder regenerates the five CSV files in a temporary directory
and compares them with the supplied tables. It also validates the simulator
samples and each Speedometer run, including alternating order, suite count
and matching viewports. To check that the Windows results were collected
from your copy of the release, pass the executable extracted from the ZIP.

```sh
python3 Benchmarks/report.py performance.html --exe /path/to/angl.exe
```

## Reading the results

- Higher Speedometer scores indicate more work completed per unit of time.
  Lower durations and memory values are preferable.
- Compare hosts within one experiment. The Windows machine and the Mac
  simulators have different processors, platforms and screen sizes.
- First launch includes work such as profile creation. A warm navigation
  reuses already-running processes. A switch between live tabs measures
  synchronous UI work. It excludes the final screen refresh.
- The application comparisons include the browser's controls and settings.
  The language comparisons use minimal hosts. A difference in a language
  experiment cannot be applied directly to the complete browser.
- All workloads use local fixtures. Network variability, compatibility with
  particular sites and power consumption on a physical iPhone remain separate
  questions. Each experiment's guide describes the setup and its limits.
