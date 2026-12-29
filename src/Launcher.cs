using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Net;
using System.Threading;
using System.Windows.Forms;

internal static class Launcher
{
    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            Application.EnableVisualStyles();
            try { ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12; } catch { }

            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(baseDir, "CodexAccountSwitcher.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("找不到 CodexAccountSwitcher.ps1，請保留完整工具目錄。");

            Environment.CurrentDirectory = baseDir;
            Environment.SetEnvironmentVariable("PSExecutionPolicyPreference", "Bypass");

            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.AuthorizationManager = new AuthorizationManager("Microsoft.PowerShell");

            using (Runspace runspace = RunspaceFactory.CreateRunspace(iss))
            {
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();

                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = runspace;
                    ps.AddCommand(script, false);
                    AddCommandLineArguments(ps, args);

                    var results = ps.Invoke();
                    if (Console.IsOutputRedirected && results != null)
                    {
                        foreach (PSObject item in results)
                        {
                            if (item != null) Console.WriteLine(item.ToString());
                        }
                    }
                }
            }

            return 0;
        }
        catch (Exception ex)
        {
            if (Console.IsErrorRedirected)
            {
                Console.Error.WriteLine(ex.ToString());
            }
            else
            {
                MessageBox.Show(ex.Message, "Codex 帳號切換");
            }
            return 1;
        }
    }

    private static void AddCommandLineArguments(PowerShell ps, string[] args)
    {
        if (args == null) return;
        for (int i = 0; i < args.Length; i++)
        {
            string arg = args[i];
            if (string.IsNullOrEmpty(arg)) continue;

            if (arg.StartsWith("-") && arg.Length > 1)
            {
                string trimmed = arg.Substring(1);
                int colonIndex = trimmed.IndexOf(':');
                if (colonIndex > 0)
                {
                    string name = trimmed.Substring(0, colonIndex);
                    string value = trimmed.Substring(colonIndex + 1);
                    ps.AddParameter(name, value);
                }
                else if (i + 1 < args.Length && !args[i + 1].StartsWith("-"))
                {
                    ps.AddParameter(trimmed, args[++i]);
                }
                else
                {
                    ps.AddParameter(trimmed);
                }
            }
            else
            {
                ps.AddArgument(arg);
            }
        }
    }
}
