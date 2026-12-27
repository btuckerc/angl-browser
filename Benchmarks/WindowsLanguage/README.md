# Windows host language experiment

This comparison measures the user-visible impact of choosing a native C++ or Rust host for the same WebView2 actions. It asks whether startup and the first paint differ materially when the WebView2 work stays fixed. Both programs initialize OLE, launch an empty Win32 window, create a WebView2 environment and controller, navigate, process messages, close the controller, and exit. Neither includes angl's tab tree, storage, palette or filtering.

## Winbox results, December 13, 2026

**Keep the C++ host.** The experiment found no consistent performance advantage from switching to Rust. Fresh launches generally favored C++, restarts were close and the warm page painted in the same median time. Rust used about 0.05 MiB less private memory in the host process. The rest of the process tree varied by much more.

| Measurement | C++ median | Rust median | Median paired difference, Rust minus C++ | Middle half of differences |
| --- | ---: | ---: | ---: | ---: |
| Fresh launch to paint report | 742.9 ms | 794.0 ms | +37.9 ms | −17.4 to +132.5 ms |
| Restart to paint report | 515.8 ms | 510.9 ms | −3.3 ms | −10.9 to +3.8 ms |
| Warm page FCP | 20 ms | 20 ms | 0 ms | 0 to +4 ms |
| Warm host private commit | 5.64 MiB | 5.57 MiB | −0.05 MiB | −0.12 to −0.01 MiB |
| Warm total private commit | 270.16 MiB | 270.25 MiB | −0.02 MiB | −0.91 to +1.79 MiB |

The C++ host reached the fresh paint report first in 14 of 20 pairs. The median paired gap varied from 2 ms when C++ ran first to 86 ms when Rust ran first. Startup includes WebView2 profile initialization and process scheduling, so attributing that whole gap to language runtime overhead would be misleading. The two minimal executables were 162,304 bytes for C++ and 274,432 bytes for Rust.

See [per-trial results](trials.csv) and [compressed raw observations](trials.jsonl.gz), including the calibration runs and executable hashes.

## Controls

- The C++ executable is [bare.cpp](../Windows/bare.cpp) built by [build.cmd](../Windows/build.cmd) with MSVC x64, `/O2`, whole-program optimization and static CRT. [bare.rs](bare.rs) uses Rust 1.100.0 x64 MSVC with release optimization, LTO, one codegen unit, abort on panic and static CRT. [Cargo.lock](Cargo.lock) pins the Win32 and WebView2 bindings.
- Both use the same **WebView2 SDK 1.0.4370.26** static x64 loader, SHA-256 `4548e52f78e651651b96b42640b1c75c22e66568c7ac2966bddda2be9d23e45e`. The Rust build places Microsoft's SDK ahead of the bindings' bundled loader in the native search path. All nine loader object files were verified byte-for-byte inside the Rust binding archive.
- Winbox ran Windows 11 Pro on a Ryzen 9 9950X3D with an RTX 4090 and Evergreen 158.0.4370.61. The shared [Windows runner](../Windows/README.md) uses a private desktop, 784 × 485 CSS pixels at 100% scaling, identical visibility settings, and a loopback page. Its pair mode assigns the labels `default` and `named` to the two argument positions. Here they mean C++ and Rust respectively. **Both leave the profile name unset** in separate new data directories.
- After a discarded calibration pair, 20 rounds alternate launch order. Each round includes one process launch per host with a fresh profile, one subsequent in-process navigation and one restart in that profile. Each restart receives its own prior navigation URL. OS file caches may already be warm.
- Time to paint report includes process creation, engine startup, page work and delivery of its paint observation. Warm FCP is the page's own navigation-relative first contentful paint. Host private commit excludes WebView2 subprocesses. Total private commit includes the process tree. Both are sampled 500 ms after page work, excluding the runner, shared pages and GPU memory.

## Reproduce

In a VS 2022 x64 tools PowerShell on a logged-in Windows desktop, use .NET 8, Rust stable for x64 MSVC and Python 3.10 or newer. Start at the repository root.

```powershell
.\Windows\build.ps1
.\Benchmarks\Windows\build.cmd
.\Benchmarks\WindowsLanguage\build.ps1
cd Benchmarks\WindowsLanguage
$runner = "..\Windows\bin\Release\net8.0-windows\Compare.exe"
& $runner --profiles ..\Windows\bin\bare.exe .\target\x86_64-pc-windows-msvc\release\bare-rust.exe 20
$raw = Get-ChildItem comparison-*.jsonl | Sort-Object LastWriteTime -Descending | Select-Object -First 1
python paired.py $raw.Name --csv new.csv
```

Run `python paired.py trials.jsonl.gz` on the archived observations. It validates executable identity across rounds, pairs and order, workload digests, browser major, graphics adapter, process names, visibility, cache state, viewport and sample counts. It prints each median, the median and middle half of per-round Rust minus C++ differences, and the median paired gaps split by launch order. Negative differences favor Rust. Values are descriptive measurements on one machine. Both programs use Chromium for the page itself, so JavaScript and DOM timings do not rank Rust against C++.
