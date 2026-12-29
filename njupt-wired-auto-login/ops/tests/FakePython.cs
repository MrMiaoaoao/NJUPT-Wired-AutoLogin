// Offline test fixture only. Compiled at test time into a temporary python.exe.
// It never touches the network and never reads the real njupt_autologin.conf or
// any credential. Behavior is driven exclusively by NJUPT_TEST_* env variables
// set by Run-SupervisorTests.ps1. Raw stdout/stderr bytes come from base64 so
// invalid UTF-8 and exact upstream-like output can be simulated.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Threading;

internal static class Program
{
    private static string Env(string name)
    {
        string value = Environment.GetEnvironmentVariable(name);
        return value == null ? "" : value;
    }

    private static int EnvInt(string name, int fallback)
    {
        string raw = Env(name);
        int parsed;
        if (raw.Length > 0 && int.TryParse(raw, out parsed)) return parsed;
        return fallback;
    }

    private static byte[] EnvBytes(string name)
    {
        string raw = Env(name);
        if (raw.Length == 0) return new byte[0];
        return Convert.FromBase64String(raw);
    }

    private static void AppendCallLog(string mode, string[] args)
    {
        string log = Env("NJUPT_TEST_CALL_LOG");
        if (log.Length == 0) return;
        string line = DateTime.UtcNow.ToString("o") + "\tmode=" + mode
            + "\targs=" + string.Join("|", args)
            + "\tcwd=" + Environment.CurrentDirectory
            + "\tPYTHONUTF8=" + Env("PYTHONUTF8")
            + "\tPYTHONIOENCODING=" + Env("PYTHONIOENCODING")
            + Environment.NewLine;
        File.AppendAllText(log, line, new UTF8Encoding(false));
    }

    private static void SnapshotState(string mode)
    {
        string dir = Env("NJUPT_TEST_STATE_SNAPSHOT_DIR");
        string statePath = Env("NJUPT_TEST_STATE_PATH");
        if (dir.Length == 0 || statePath.Length == 0 || !File.Exists(statePath)) return;
        string target = Path.Combine(dir, mode + ".state.json");
        File.Copy(statePath, target, true);
    }

    private static int Main(string[] args)
    {
        // Long-running descendant used only to verify taskkill /T /F kills the tree.
        if (args.Length >= 2 && args[0] == "--fake-child")
        {
            int childMs;
            if (int.TryParse(args[1], out childMs) && childMs > 0) Thread.Sleep(childMs);
            return 0;
        }

        string mode = null;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--once") mode = "once";
            else if (args[i] == "--test") mode = "verify";
        }
        if (mode == null) return 97;

        AppendCallLog(mode, args);
        SnapshotState(mode);

        string prefix = mode == "once" ? "NJUPT_TEST_ONCE_" : "NJUPT_TEST_VERIFY_";
        try
        {
            byte[] stdout = EnvBytes(prefix + "STDOUT_B64");
            byte[] stderr = EnvBytes(prefix + "STDERR_B64");
            using (Stream output = Console.OpenStandardOutput())
            {
                output.Write(stdout, 0, stdout.Length);
                output.Flush();
            }
            using (Stream error = Console.OpenStandardError())
            {
                error.Write(stderr, 0, stderr.Length);
                error.Flush();
            }
        }
        catch
        {
            return 98;
        }

        int childSleep = EnvInt(prefix + "CHILD_SLEEP_MS", 0);
        if (childSleep > 0)
        {
            try
            {
                string self = Process.GetCurrentProcess().MainModule.FileName;
                ProcessStartInfo psi = new ProcessStartInfo(self, "--fake-child " + childSleep.ToString());
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                // Do not inherit the supervisor's stdout/stderr pipes in the long-lived
                // descendant: the timeout test must not keep the parent's pipes open.
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                Process child = Process.Start(psi);
                string pidFile = Env(prefix + "CHILD_PID_FILE");
                if (child != null && pidFile.Length > 0) File.WriteAllText(pidFile, child.Id.ToString());
            }
            catch
            {
                return 96;
            }
        }

        int sleepMs = EnvInt(prefix + "SLEEP_MS", 0);
        if (sleepMs > 0) Thread.Sleep(sleepMs);
        return EnvInt(prefix + "EXIT", 0);
    }
}
