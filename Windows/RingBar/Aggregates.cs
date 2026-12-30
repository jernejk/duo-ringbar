using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.ApplicationDirectory | DllImportSearchPath.System32)]
namespace RingBar;

// Transport only. Every native shell gets the same evaluated fields from ringcore.
internal enum LimitState { Missing, Fresh, Stale, Reset, Expired }
internal sealed record Reading(string Provider, int? Account, string Window, bool Unlimited,
    string State, string? Pace, double? Remaining, double? ProjectedAtReset, double? RunoutSeconds,
    long? ObservedAt, long? AgeSeconds, long? ResetAt)
{
    public LimitState DecodeState() => State switch {
        "fresh" => LimitState.Fresh, "stale" => LimitState.Stale, "missing" => LimitState.Missing,
        "reset" => LimitState.Reset, "expired" => LimitState.Expired, _ => throw new InvalidDataException()
    };

    public void Validate()
    {
        _ = DecodeState();
        if (Provider is not ("codex" or "claude" or "copilot" or "grok" or "gemini" or "foundry" or "antigravity" or "cursor" or "opencode" or "pi" or "muse") ||
            Window is not ("session" or "daily" or "weekly" or "monthly" or "other") ||
            Pace is not (null or "under" or "onPace" or "over" or "farOver" or "burn") ||
            Account is <= 0 || AgeSeconds is < 0 || ObservedAt is < 0 or > 253402300799 ||
            ResetAt is < 0 or > 253402300799 || Remaining is < 0 or > 1 || ProjectedAtReset is < 0 or > 1 ||
            RunoutSeconds is double t && (t < 0 || !double.IsFinite(t)) || Unlimited && Remaining != null)
            throw new InvalidDataException();
    }
}

internal sealed record Aggregate(string Format, int Version, string Kind, string Source, long GeneratedAt,
    string? Provider, long Rejected, double Rate, string Coverage, Reading[] Rows)
{
    static readonly JsonSerializerOptions Options = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        RespectNullableAnnotations = true, RespectRequiredConstructorParameters = true,
        AllowDuplicateProperties = false, MaxDepth = 5
    };

    public static Aggregate Decode(ReadOnlySpan<byte> bytes, bool personalT3)
    {
        var report = JsonSerializer.Deserialize<Aggregate>(bytes,Options);
        if (report == null || report.Format != "ringbar-aggregates" || report.Version != 1 ||
            report.Kind != "limits" || report.Provider != null || report.Rate != 1 ||
            (personalT3 ? report.Source != "t3" : report.Source is not ("ringbar" or "bundle" or "t3")) ||
            report.GeneratedAt is < 0 or > 253402300799 || report.Rejected is < 0 or > 9007199254740991 ||
            report.Rows.Length > 256 || report.Rows.Any(r => r == null) ||
            report.Coverage is not ("available" or "partial" or "missing") ||
            (report.Rejected > 0 && report.Coverage != "partial") ||
            (report.Coverage == "missing" && report.Rows.Length != 0) ||
            (report.Coverage == "available" && report.Rows.Length == 0))
            throw new InvalidDataException();
        foreach (var row in report.Rows) row.Validate();
        return report;
    }
}

[StructLayout(LayoutKind.Sequential, Pack = 8)]
internal struct LimitView
{
    internal LimitState State;
    internal int Pace;
    internal double Remaining, Projected, Runout;

    const string Core = "ringcore.dll";
    [DllImport(Core, CallingConvention = CallingConvention.Cdecl)] static extern int blood_thread_enter();
    [DllImport(Core, CallingConvention = CallingConvention.Cdecl)] static extern void blood_thread_leave();
    [DllImport(Core, CallingConvention = CallingConvention.Cdecl)] static extern int blood_last_trap_code();
    [DllImport(Core, CallingConvention = CallingConvention.Cdecl)]
    static extern int rb_limit_view_v1(LimitState state, double remaining, double forecast, long at,
        long reset, long now, int failed, out LimitView result);

    public static LimitView Evaluate(Reading r, long now, bool failed)
    {
        if (Marshal.SizeOf<LimitView>() != 32 || blood_thread_enter() != 0)
            throw new InvalidOperationException();
        try {
            int code = rb_limit_view_v1(r.DecodeState(),r.Unlimited ? -2 : r.Remaining ?? -1,
                r.ProjectedAtReset ?? -1,r.ObservedAt ?? -1,r.ResetAt ?? -1,now,failed ? 1 : 0,out var v);
            if (blood_last_trap_code() != 0 || code != 1) throw new InvalidDataException();
            return v;
        }
        finally { blood_thread_leave(); }
    }
}

internal enum Source { None, PersonalT3, File, Demo }

internal static class Input
{
    static async Task<Aggregate> DecodeStream(Stream input, bool fromT3, CancellationToken token)
    {
        byte[] bytes = new byte[256 * 1024];
        int n = await input.ReadAtLeastAsync(bytes,bytes.Length,false,token);
        if (n == bytes.Length) throw new InvalidDataException();
        return Aggregate.Decode(bytes.AsSpan(0,n),fromT3);
    }

    public static async Task<Aggregate> FileSnapshot(string file, CancellationToken token)
    {
        // Only an explicitly selected local JSON file, never an implicit store or a remote share.
        var path = Path.GetFullPath(file);
        if (path.StartsWith(@"\\") || Path.GetExtension(path).ToLowerInvariant() != ".json" ||
            path.AsSpan(2).Contains(':') || new DriveInfo(path).DriveType != DriveType.Fixed)
            throw new InvalidDataException();
        for (string? part = path; part != null; part = Path.GetDirectoryName(part))
            if ((File.GetAttributes(part) & FileAttributes.ReparsePoint) != 0) throw new InvalidDataException();
        await using var stream = new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite | FileShare.Delete);
        return await DecodeStream(stream,false,token);
    }

    static void Verify(string path, string name)
    {
        var pin = typeof(Input).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>()
            .Single(x => x.Key == name).Value;
        if (pin?.Length != 64) throw new InvalidDataException();
        using var input = File.OpenRead(path);
        if (Convert.ToHexStringLower(SHA256.HashData(input)) != pin) throw new InvalidDataException();
    }

    // The optional CLI is an independent input adapter. No default source is ever requested.
    public static async Task<Aggregate> PersonalT3(CancellationToken token)
    {
        string dir = Path.Combine(AppContext.BaseDirectory,"reader");
        string exe = Path.Combine(dir,"ringbar.exe");
        Verify(exe,"ReaderHash");
        Verify(Path.Combine(dir,"ringcore.dll"),"CoreHash");
        token.ThrowIfCancellationRequested();
        var info = new ProcessStartInfo(exe) {
            WorkingDirectory = dir, CreateNoWindow = true, UseShellExecute = false,
            RedirectStandardOutput = true, RedirectStandardError = true,
            ArgumentList = { "export", "limits", "--t3" }
        };
        using var child = Process.Start(info) ?? throw new InvalidOperationException();
        using var interrupt = token.Register(() => {
            try { if (!child.HasExited) child.Kill(entireProcessTree:true); }
            catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { }
        });
        try {
            var discard = child.StandardError.BaseStream.CopyToAsync(Stream.Null,token);
            var report = await DecodeStream(child.StandardOutput.BaseStream,true,token);
            await Task.WhenAll(discard,child.WaitForExitAsync(token));
            if (child.ExitCode != 0) throw new InvalidDataException();
            return report;
        }
        finally { if (!child.HasExited) child.Kill(entireProcessTree:true); }
    }

    public static Aggregate Demo(long now)
    {
        Reading Row(string provider,string window,double? left,double? forecast,int age,int duration) =>
            new(provider,null,window,false,left == null ? "missing" : "fresh",null,left,forecast,null,
                left == null ? null : now-age,left == null ? null : age,now+duration);
        return new("ringbar-aggregates",1,"limits","demo",now,null,0,1,"available",[
            Row("codex","weekly",.76,.58,120,171000),
            Row("claude","session",.42,.21,240,9000),
            Row("copilot","monthly",.84,null,4800,349000),
            Row("grok","daily",null,null,0,6000)
        ]);
    }
}
