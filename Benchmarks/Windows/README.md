# Windows browser measurements

## Winbox results for angl 0.7.0

The Windows build scored **48.51** on Speedometer 3.1 versus **40.85** for the CEF sample. Its median was **18.7% higher**. angl scored higher in 6 of 6 alternating pairs. The full set of trials is included.

These are the medians from a separate 12-round launch and navigation test. Lower values are better in this table. FCP is first contentful paint.

| Measurement | angl | Minimal WebView2 | CEF sample |
| --- | ---: | ---: | ---: |
| Fresh launch to paint report | 814.5 ms | 757.1 ms | 838.4 ms |
| Restart to paint report | 528.3 ms | 520.7 ms | 468.4 ms |
| Warm page FCP | 22.0 ms | 20.0 ms | 28.0 ms |
| Warm edit and layout | 1.50 ms | 1.60 ms | 1.80 ms |
| Warm private commit | 271.9 MiB | 270.2 MiB | 366.5 MiB |

Compared with the CEF sample, angl used less private memory after warm navigation in 12 of 12 rounds and reached warm FCP sooner in 10. It started faster with a fresh profile in 7 rounds. **CEF restarted faster in 12 rounds.** On restart, angl restored a saved tab from SQLite, while both controls received an explicit URL. All 12 automatic restores succeeded. These results favor WebView2 for page responsiveness and memory use on this machine. They do not establish a universal engine ranking.

See the [per-launch scores](speedometer.csv), [raw Speedometer iterations](data/speedometer.jsonl.gz), [per-page observations](winbox.csv) and [raw launch trials](data/winbox.jsonl.gz).

## Test machine and builds

The December 13, 2026 tests ran on Winbox, a Windows 11 Pro 25H2 machine (build 26200) with an AMD Ryzen 9 9950X3D and GeForce RTX 4090 (driver 32.0.16.2124). The WebGL probe reported ANGLE on Direct3D 11 on the RTX 4090 in all three applications. Windows reported a refresh rate near 600 Hz. Frame intervals on this private desktop cannot predict smoothness on a typical monitor.

The x64 angl 0.7.0 and minimal hosts used optimized C++ builds with MSVC, WebView2 SDK 1.0.4370.26 and Evergreen runtime 158.0.4370.61. The comparison used the official x64 CEF sample 158.0.7+g8900448 with Chromium 158.0.8127.108. Both engines reported Chromium major 158. Their patches, host code and default features differ. The .NET 8 runner is separate from the applications.

The tested `angl.exe` had SHA-256 `f0e96fdfc45b43ec0925039d0cccd1bf6e37dcb250f38efdf10b6d073eab34ff`. The raw records include the digest of each control executable. The [C++ and Rust comparison](../WindowsLanguage/README.md) separately measures two minimal WebView2 hosts.

## Profile choice

Leaving the first container's profile name unset reduced median fresh launch to paint report from **1,386 ms to 914 ms** in a minimal WebView2 host. It was faster in all 10 paired rounds. Median restart times were 523 ms and 510 ms respectively. In each pair both programs used their own new user data folder. The only change was whether the host called `put_ProfileName(L"angl-1")`. angl now uses the default profile within its own folder for container 1. Additional containers and private browsing retain their distinct profile names.

See [profile observations](profiles.csv) and [raw profile trials](data/profiles.jsonl.gz).

## What the comparison measures

The benchmark launches an optimized angl executable, a minimal WebView2 host built with the same SDK, and the Chromium Embedded Framework sample client. The minimal host isolates the cost of creating a native WebView2 window. The CEF sample is a different host with different defaults, so this comparison measures the complete applications. It cannot isolate a universal engine or language speed ranking.

Each round uses a new directory for each application. One preliminary round calibrates the window size and checks the WebGL adapter. The runner excludes it from the summary. It alternates order for pairs and rotates all six permutations for three applications. Each measured page uses a **784 × 485 CSS pixel viewport at 100% scaling** on a private Windows desktop. The process-local Chromium flag `--disable-features=CalculateNativeWinOcclusion` lets windows on this desktop paint without taking over the user's display. The distributed browser uses its normal runtime defaults.

1. **Fresh** — Start the process and load one loopback page in an empty profile. OS file caches may already be warm.
2. **Warm** — Navigate again in the same tab and process. The HTML is uncached. A small SVG is served from the browser cache.
3. **Restart** — Close normally, wait one second and reopen with the same profile. angl must restore the active tab on its own. The control applications receive the same URL again.

The fixture builds 480 rows. It separately times 30 rounds of parsing, searching and ranking 1,800 records. For each of 60 animation callbacks, the page edits 160 rows and reads layout. This exercises JavaScript, DOM updates and layout. Frame intervals include browser scheduling. The test uses synthetic work and a loopback origin, so it does not characterize WAN latency, input-to-display latency, battery life or general browsing compatibility.

The host stopwatch starts just before process creation. **Time to paint report** ends when the loopback server receives the page's first contentful paint report, including callback and delivery latency. **FCP** is the browser's own navigation-relative timestamp. **Private MiB** sums the host's private commit and its live descendants' private commit in a process snapshot 500 ms after page work. It excludes the measurement server. Shared pages and GPU memory are outside this measure. The warm test may retain earlier resources.

The summary checks workload digests, profile caching, visible documents, frame counts, engine majors, graphics adapters and viewport sizes. Times are milliseconds. Each run contributes one observation per phase. The reported edit and frame times are medians of per-page medians. The p95 columns use each page's nearest-rank 95th percentile. Launch p90 uses nearest rank across trials.

## Repeat the test

Use a logged-in Windows desktop with a large enough display at 100% scaling, VS 2022 x64 C++ tools, the .NET 8 SDK, and Python 3 for the summary. Build the Windows browser first. In a VS x64 developer shell, from the repository root, run the following commands.

```powershell
cd Benchmarks\Windows
.\build.cmd
$runner = ".\bin\Release\net8.0-windows\Compare.exe"
```

For CEF, select a matching Chromium major from the [official index](https://cef-builds.spotifycdn.com/index.html#windows64). These commands fetch the x64 sample used for Winbox. The runner uses a dedicated CEF cache directory. The CEF sample may write its own debug log next to its executable.

```powershell
New-Item -ItemType Directory -Force bin\cef | Out-Null
curl.exe -fSL 'https://cef-builds.spotifycdn.com/cef_binary_158.0.7%2Bg8900448%2Bchromium-158.0.8127.108_windows64_client.tar.bz2' -o bin\cef.tar.bz2
if ($LASTEXITCODE -or (Get-FileHash -Algorithm SHA1 bin\cef.tar.bz2).Hash -ne '98dcc87ef261ada3c5ebbaf9bd4b8a65d096713f' -or
   (Get-FileHash bin\cef.tar.bz2).Hash -ne 'c366b8ddbf10458cb77640a0050f5ee2248eb6f562152c9ddb8e770ed22dd55c') { throw 'Bad CEF archive' }
tar.exe -xjf bin\cef.tar.bz2 -C bin\cef --strip-components 1
& $runner ..\..\Windows\build\angl.exe bin\cef\Release\cefclient.exe 12 bin\bare.exe
& $runner --profiles bin\bare.exe bin\named.exe 10
```

The runner prints a new `comparison-*.jsonl` filename for each invocation. Run `python summarize.py FILE.jsonl --csv NEW.csv` to validate and compact the observations. To check the recorded runs on any machine with Python 3.9 or newer, use the following commands from this directory.

```sh
python summarize.py data/winbox.jsonl.gz
python summarize.py data/speedometer.jsonl.gz
python summarize.py data/profiles.jsonl.gz
```

Only supply the browser executables specified above. The application command line and profile locations are browser-specific. For additional background see Microsoft's [WebView2 profile documentation](https://learn.microsoft.com/en-us/microsoft-edge/webview2/concepts/multi-profile-support), [Windows commit accounting](https://learn.microsoft.com/en-us/windows/win32/api/psapi/ns-psapi-process_memory_counters_ex) and the [CEF sample command line](https://github.com/chromiumembedded/cef/blob/8900448/tests/cefclient/browser/main_context_impl.cc).

## Application responsiveness

The second workload uses the [Speedometer 3.1 release](https://github.com/WebKit/Speedometer/tree/1386415be8fef2f6b6bbdbe1828872471c5d802a), served from loopback. Use the pinned archive to repeat the comparison. Only supply a separate, unmodified Speedometer checkout, since the runner serves its resource folder to local requests.

```powershell
New-Item -ItemType Directory -Force bin\speed | Out-Null
curl.exe -fSL 'https://codeload.github.com/WebKit/Speedometer/tar.gz/1386415be8fef2f6b6bbdbe1828872471c5d802a' -o bin\speed.tar.gz
if ($LASTEXITCODE -or (Get-FileHash bin\speed.tar.gz).Hash -ne 'cfefa818d7789ed2f2b9f3f1bf608cc35e4e8241489eef47049296ce92791313') { throw 'Bad Speedometer archive' }
tar.exe -xzf bin\speed.tar.gz -C bin\speed --strip-components 1
& $runner --speedometer bin\speed ..\..\Windows\build\angl.exe bin\cef\Release\cefclient.exe 6
```

The server adds a base URL and a small driver to the entry page in memory. The driver sizes the viewport to 1024 × 768, lets it settle for one second, starts the default 20 suites with 10 iterations, and records all 10 iteration scores after the client calculates its result. The benchmark workloads and scoring code are unchanged. A size or visibility change during the benchmark invalidates the run. Each round launches each application once with a fresh profile, reversing order between pairs. The median combines the per-launch means. Higher scores indicate faster responses. These are local comparative results on an isolated desktop with the occlusion override. The [official instructions](https://browserbench.org/Speedometer3.1/instructions.html) recommend a focused browser under default settings and no other background programs.
