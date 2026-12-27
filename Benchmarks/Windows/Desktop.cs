using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

// Separate window surface for the benchmark applications. Never switch the
// user's desktop, change display settings, or send input to existing windows.
sealed class Desktop : IDisposable
{
    readonly string name = "angl-benchmark-" + Guid.NewGuid().ToString("N");
    readonly nint handle;

    public Desktop()
    {
        // Read/write objects, create windows/menus and enumerate this desktop.
        handle = CreateDesktop(name, null, 0, 0, 0xC7, 0);
        if (handle == 0) throw new Win32Exception();
    }

    public Process Start(string exe, string args)
    {
        var info = new Startup { size = Marshal.SizeOf<Startup>(), desktop = name };
        if (!CreateProcess(exe, new StringBuilder($"\"{exe}\" {args}"), 0, 0, false,
                0, 0, Path.GetDirectoryName(exe), ref info, out var child))
            throw new Win32Exception();
        try { return Process.GetProcessById(child.pid); }
        finally { CloseHandle(child.thread); CloseHandle(child.process); }
    }

    // HWND operations must execute on the benchmark desktop too.
    void WithWindows(Process child, Action<nint> visitor)
    {
        Exception? error = null;
        var thread = new Thread(() => {
            if (!SetThreadDesktop(handle)) {
                error = new Win32Exception();
                return;
            }
            EnumDesktopWindows(handle, (hwnd, _) => {
                GetWindowThreadProcessId(hwnd, out var pid);
                if (pid == child.Id && IsWindowVisible(hwnd)) {
                    try { visitor(hwnd); }
                    catch (Exception ex) { error = ex; return false; }
                }
                return true;
            }, 0);
        });
        thread.Start();
        thread.Join();
        if (error != null) throw error;
    }

    public void MatchViewport(Process child, int width, int height, int targetWidth = 784, int targetHeight = 485)
    {
        if (width == targetWidth && height == targetHeight) return;
        WithWindows(child, hwnd => {
            if (!GetWindowRect(hwnd, out var r) || r.right - r.left < width || r.bottom - r.top < height)
                return;
            // SWP_ASYNCWINDOWPOS | SWP_NOACTIVATE | SWP_NOZORDER | SWP_NOMOVE
            if (!SetWindowPos(hwnd, 0, 0, 0, r.right - r.left + targetWidth - width,
                              r.bottom - r.top + targetHeight - height, 0x4016))
                throw new Win32Exception();
        });
    }

    public void Stop(Process child)
    {
        if (child.HasExited) return;
        try {
            WithWindows(child, hwnd => PostMessage(hwnd, 0x0010 /* WM_CLOSE */, 0, 0));
            if (!child.WaitForExit(6000))
                throw new TimeoutException("The benchmark browser did not close cleanly.");
        } finally {
            if (!child.HasExited) {
                child.Kill(entireProcessTree: true);
                child.WaitForExit();
            }
        }
    }

    // Sum private commit for our fresh PID and descendants only. A dedicated
    // profile keeps its renderer, GPU and network processes separate from
    // other instances. Do not sum working sets, which count shared pages twice.
    public static object Memory(Process browser)
    {
        nint snapshot = CreateToolhelp32Snapshot(2 /* TH32CS_SNAPPROCESS */, 0);
        if (snapshot == -1) throw new Win32Exception();
        var parents = new Dictionary<int, int>();
        try {
            var item = new Entry { size = Marshal.SizeOf<Entry>() };
            if (!Process32First(snapshot, ref item)) throw new Win32Exception();
            do { parents[item.pid] = item.parent; } while (Process32Next(snapshot, ref item));
        } finally { CloseHandle(snapshot); }
        var ids = new HashSet<int> { browser.Id };
        int prior;
        do {
            prior = ids.Count;
            foreach (var (pid, parent) in parents)
                if (ids.Contains(parent)) ids.Add(pid);
        } while (ids.Count > prior);
        var processes = new List<object>();
        long bytes = 0;
        foreach (int pid in ids) {
            using var p = Process.GetProcessById(pid);
            long commit = p.PrivateMemorySize64;
            processes.Add(new {name = p.ProcessName, commit});
            bytes += commit;
        }
        if (ids.Count < 2 || browser.HasExited) throw new InvalidOperationException("Incomplete process tree");
        return new { bytes, processes };
    }

    public void Dispose() => CloseDesktop(handle);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Startup {
        public int size;
        public string? reserved, desktop, title;
        public int x, y, width, height, charsX, charsY, fill, flags;
        public short show, reserved2;
        public nint reserved3, input, output, error;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Created { public nint process, thread; public int pid, tid; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Entry {
        public int size, usage, pid;
        public nuint heap;
        public int module, threads, parent, priority, flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)] public string exe;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Rect { public int left, top, right, bottom; }
    [DllImport("user32")] static extern bool GetWindowRect(nint hwnd, out Rect r);
    [DllImport("user32", SetLastError = true)]
    static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int w, int h, int flags);
    delegate bool Window(nint hwnd, nint arg);
    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern nint CreateDesktop(string name, string? device, nint mode, int flags, int access, nint attributes);
    [DllImport("user32", SetLastError = true)] static extern bool SetThreadDesktop(nint desktop);
    [DllImport("user32")] static extern bool CloseDesktop(nint desktop);
    [DllImport("user32")] static extern bool EnumDesktopWindows(nint desktop, Window callback, nint arg);
    [DllImport("user32")] static extern int GetWindowThreadProcessId(nint hwnd, out int pid);
    [DllImport("user32")] static extern bool IsWindowVisible(nint hwnd);
    [DllImport("user32", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool PostMessage(nint hwnd, int message, nint w, nint l);
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string app, StringBuilder command, nint pa, nint ta, bool inherit,
        int flags, nint environment, string? cwd, ref Startup info, out Created result);
    [DllImport("kernel32")] static extern bool CloseHandle(nint handle);
    [DllImport("kernel32", SetLastError = true)] static extern nint CreateToolhelp32Snapshot(int flags, int pid);
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool Process32First(nint snapshot, ref Entry item);
    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern bool Process32Next(nint snapshot, ref Entry item);
}
