using System.Diagnostics;
using System.Net;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;

string? speedometer = null;
if (args.Length == 5 && args[0] == "--speedometer") {
    speedometer = Path.GetFullPath(args[1]);
    args = args[2..];
}
bool profiles = args.Length == 4 && args[0] == "--profiles";
if (args.Length is < 3 or > 4 || !int.TryParse(args[profiles ? 3 : 2], out int rounds) || rounds < 1) {
    Console.Error.WriteLine("Compare.exe <angl.exe or -> <cefclient.exe or -> <rounds> [bare.exe]");
    Console.Error.WriteLine("Compare.exe --profiles <bare.exe> <named.exe> <rounds>");
    Console.Error.WriteLine("Compare.exe --speedometer <source directory> <angl.exe> <cefclient.exe> <rounds>");
    return 2;
}

var choices = profiles
    ? new[] { ("default", args[1]), ("named", args[2]) }
    : new[] { ("angl", args[0]), ("cefclient", args[1]), ("bare", args.ElementAtOrDefault(3) ?? "-") };
var browsers = choices
    .Where(pair => pair.Item2 != "-")
    .Select(pair => (name: pair.Item1, file: Path.GetFullPath(pair.Item2))).ToArray();
if (browsers.Length == 0 || browsers.Any(b => !File.Exists(b.file)))
    throw new ArgumentException("Expected at least one existing executable.");
var builder = WebApplication.CreateSlimBuilder();
builder.Logging.ClearProviders();
builder.WebHost.ConfigureKestrel(options => {
    options.Listen(IPAddress.Loopback, 0);
    options.Limits.MaxRequestBodySize = 32 * 1024;
});
await using var server = builder.Build();
string Embedded(string file)
{
    using var stream = new StreamReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("Compare." + file)!);
    return stream.ReadToEnd();
}
var fixture = Embedded("fixture.html");
if (speedometer != null) {
    if (!File.Exists(Path.Combine(speedometer, "resources", "perf.webkit.org", "public", "v3", "index.html")))
        throw new InvalidDataException("Expected the extracted Speedometer 3.1 suite.");
    var resources = new Microsoft.Extensions.FileProviders.PhysicalFileProvider(Path.Combine(speedometer, "resources"));
    server.Lifetime.ApplicationStopped.Register(resources.Dispose);
    var types = new Microsoft.AspNetCore.StaticFiles.FileExtensionContentTypeProvider();
    types.Mappings[".mjs"] = "text/javascript";
    // The Perf-Dashboard suite uses an index document and extensionless JSON data.
    server.UseDefaultFiles(new DefaultFilesOptions { FileProvider = resources, RequestPath = "/resources" });
    server.UseStaticFiles(new StaticFileOptions {
        FileProvider = resources, RequestPath = "/resources", ContentTypeProvider = types
    });
    const string apiPath = "resources/perf.webkit.org/public/api";
    var data = new Microsoft.Extensions.FileProviders.PhysicalFileProvider(Path.Combine(speedometer, apiPath));
    server.Lifetime.ApplicationStopped.Register(data.Dispose);
    server.UseStaticFiles(new StaticFileOptions {
        FileProvider = data, RequestPath = "/" + apiPath,
        ServeUnknownFileTypes = true, DefaultContentType = "application/json"
    });
    fixture = File.ReadAllText(Path.Combine(speedometer, "index.html"))
        .Replace("<head>", "<head><base href='/'>")
        .Replace("</body>", Embedded("speedometer.html") + "</body>");
}

const string tile = """<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><path stroke="#55c3e8" stroke-width="4" fill="none" d="M4 27L20 11L36 27M10 30L20 20L30 30"/></svg>""";
Trial? trial = null;
server.MapGet("/{id:guid}/tile.svg", (string id, HttpResponse response) => {
    if (trial?.Id != id) return Results.NotFound();
    response.Headers.CacheControl = "private, max-age=600";
    return Results.Content(tile, "image/svg+xml");
});
server.MapGet("/{id:guid}/{phase}", (string id, string phase, HttpResponse response) => {
    var active = trial;
    if (active?.Id != id || phase is not ("fresh" or "warm")) return Results.NotFound();
    response.Headers.CacheControl = "no-store";
    return Results.Content(speedometer != null ? fixture : active.Get(phase, fixture), "text/html");
});
server.MapPost("/{id:guid}/{kind}", async (string id, string kind, HttpRequest request) => {
    var active = trial;
    if (active?.Id != id) return Results.NotFound();
    await active.Report(kind, request);
    return Results.Ok();
});
await server.StartAsync();
var origin = server.Urls.Single();
var path = $"comparison-{DateTime.UtcNow:yyyyMMdd-HHmmss-fff}.jsonl";
Console.WriteLine($"Output: {path}");
using var output = new StreamWriter(path);
output.AutoFlush = true;
using var desktop = new Desktop();
var hashes = browsers.ToDictionary(b => b.name, b => {
    using var binary = File.OpenRead(b.file);
    return Convert.ToHexString(SHA256.HashData(binary));
});

// Chromium suppresses paints on a non-input desktop. Apply the same temporary
// override to both engines. Nothing is added to the shipping app or the OS.
const string render = "--disable-features=CalculateNativeWinOcclusion";
Environment.SetEnvironmentVariable("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", render);

// Alternate order. For three apps, cycle through all six permutations.
// Preserve the discarded warm-up round so the renderer probe can be checked.
var geometry = new Dictionary<(string, bool), (int width, int height)>();
for (int round = speedometer == null ? 0 : 1; round <= rounds; ++round) {
    int offset = browsers.Length == 3 ? ((round + 1) / 2) % 3 : 0;
    var order = browsers.Skip(offset).Concat(browsers.Take(offset));
    foreach (var (name, file) in round % 2 == 1 ? order : order.Reverse()) {
        string id = Guid.NewGuid().ToString("N");
        string profile = Path.GetFullPath($"trial-{id}");
        Directory.CreateDirectory(profile);
        Environment.SetEnvironmentVariable("ANGL_PROFILE_DIR", name == "cefclient" ? null : profile);
        Console.Write($"round {round,2} {name,-9} ");
        var rows = new List<object>();
        try {
            foreach (bool restart in new[] { false, true }) {
                if (speedometer != null && restart) break;
                var active = new Trial(id, desktop, restart, round == 0, speedometer != null);
                trial = active;
                string url = $"{origin}/{id}/" + (restart ? "warm" : "fresh");
                // angl restores the active tab from SQLite on a plain launch.
                string command = name switch {
                    "cefclient" => $"{render} --url={url} \"--cache-path={profile}\"",
                    "angl" when restart => "",
                    _ => url
                };
                active.Clock.Start();
                using var browser = desktop.Start(file, command);
                active.Browser = browser;
                try {
                    // Learn each shell's border/sidebar offsets once. Size the window
                    // before web content paints in all measured launches.
                    if (geometry.TryGetValue((name, restart), out var initial) && initial != (784, 485)) {
                        browser.WaitForInputIdle(5000);
                        desktop.MatchViewport(browser, initial.width, initial.height);
                    }
                    using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(speedometer == null ? 35 : 240));
                    var exited = browser.WaitForExitAsync(cancel.Token);
                    if (await Task.WhenAny(active.Done.Task, exited) == exited) {
                        cancel.Token.ThrowIfCancellationRequested();
                        throw new InvalidOperationException($"Browser exited early ({browser.ExitCode:X8}).");
                    }
                    await active.Done.Task;
                    if (round == 0) geometry[(name, restart)] = active.Initial;
                    if (!Directory.EnumerateFileSystemEntries(profile).Any())
                        throw new InvalidDataException("Browser ignored disposable profile.");
                    rows.AddRange(active.Rows);
                } finally {
                    trial = null;
                    desktop.Stop(browser);
                    await Task.Delay(1000); // let descendants flush data before reopening
                }
            }
            output.WriteLine(JsonSerializer.Serialize(new { round, name, sha256 = hashes[name], rows }));
            Console.WriteLine("OK");
        } finally {
            for (int attempt = 0; attempt < 20; ++attempt) {
                try { Directory.Delete(profile, recursive: true); break; }
                catch (IOException) when (attempt < 19) { await Task.Delay(250); }
            }
        }
    }
}
await server.StopAsync();
return 0;

sealed class Trial(string id, Desktop desktop, bool restart, bool probe, bool speedometer)
{
    public string Id => id;
    public readonly Stopwatch Clock = new();
    public Process? Browser;
    public (int, int) Initial { get; private set; }
    public readonly TaskCompletionSource Done = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public readonly List<object> Rows = [];
    string Phase => restart ? "restart" : Rows.Count == 0 ? "fresh" : "warm";
    double requestTime, paintTime;

    public string Get(string phase, string fixture)
    {
        if (phase != (restart ? "warm" : Phase))
            Done.TrySetException(new InvalidDataException("Unexpected navigation."));
        requestTime = Clock.Elapsed.TotalMilliseconds;
        Console.Write($"{Phase} ");
        return fixture.Replace("__PHASE__", Phase).Replace("__PROBE__", probe ? "true" : "false");
    }

    public async Task Report(string kind, HttpRequest request)
    {
        double time = Clock.Elapsed.TotalMilliseconds;
        try {
            var result = await JsonSerializer.DeserializeAsync<JsonElement>(request.Body);
            if (kind == "failure") throw new InvalidOperationException(result.ToString());
            if (speedometer && kind == "size") {
                Console.WriteLine("preparing Speedometer");
                desktop.MatchViewport(Browser!, result.GetProperty("width").GetInt32(),
                                      result.GetProperty("height").GetInt32(), 1024, 768);
                return;
            }
            if (speedometer && kind == "score") {
                Rows.Add(result);
                Console.Write(result.GetProperty("displayed").GetString() + " ");
                Done.TrySetResult();
                return;
            }
            if (result.GetProperty("phase").GetString() != Phase)
                throw new InvalidOperationException("Unexpected phase.");
            if (kind == "paint") {
                paintTime = time;
                int width = result.GetProperty("startWidth").GetInt32();
                int height = result.GetProperty("startHeight").GetInt32();
                if (Rows.Count == 0) Initial = (width, height);
                if (probe) desktop.MatchViewport(Browser!, width, height);
                else if ((width, height) != (784, 485))
                    throw new InvalidDataException($"Unexpected viewport {width} x {height}.");
                return;
            }
            if (kind != "done" || paintTime <= requestTime ||
                    result.GetProperty("initiallyVisible").GetString() != "visible" ||
                    result.GetProperty("changedVisibility").GetBoolean())
                throw new InvalidOperationException("Unexpected event order or visibility.");
            await Task.Delay(500);
            var memory = Desktop.Memory(Browser!);
            Rows.Add(new { requestTime, paintTime, page = result, memory });
            if (restart || Rows.Count == 2) Done.TrySetResult();
        } catch (Exception error) {
            Done.TrySetException(error);
        }
    }
}
