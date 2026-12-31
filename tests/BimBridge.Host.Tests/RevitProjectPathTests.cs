using System.Diagnostics;
using BimBridge.Revit;

internal static class RevitProjectPathTests
{
    public static Task Run()
    {
        var root = Path.Combine(Path.GetTempPath(), "bim-bridge-project-paths-" + Guid.NewGuid().ToString("N"));
        var project = Path.Combine(root, "住宅 Project.RVT");
        var template = Path.Combine(root, "Test.RTE");
        var junction = Path.Combine(root, "link");
        var subdir = Path.Combine(root, "folder");
        Directory.CreateDirectory(subdir);
        try
        {
            if (RevitProjectPaths.Validate(project.Replace('\\', '/'), ".rvt", false) != project || File.Exists(project))
                throw new Exception("Create validation changed the path or touched disk");
            Refuse(project, true);
            Refuse(template, true, ".rte");
            File.WriteAllText(project, "original");
            File.WriteAllText(template, "template");
            RevitProjectPaths.Validate(project, ".rvt", true);
            RevitProjectPaths.Validate(template, ".rte", true);
            Refuse(project, false);
            Refuse(template, true);
            Refuse(project, true, ".rte");
            foreach (var name in new[] { "other.rfa", "other.rvt ", "bad?.rvt", "a:r.rvt", "NUL.rvt",
                "COM1.test.rvt", ".rvt", @"missing\new.rvt", @"folder\..\new.rvt", @".\new.rvt" })
                Refuse(Path.Combine(root, name), false);
            foreach (var path in new[] { "relative.rvt", @"\file.rvt", @"C:file.rvt", @"\\server\share\file.rvt",
                @"\\?\C:\file.rvt", @"\\.\C:\file.rvt" })
                Refuse(path, false);

            using (var process = Process.Start(new ProcessStartInfo("cmd.exe",
                "/d /c mklink /J \"" + junction + "\" \"" + subdir + "\"")
                { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true }))
            {
                process!.WaitForExit();
                if (process.ExitCode != 0) throw new Exception("Junction fixture failed: " + process.StandardError.ReadToEnd());
            }
            Refuse(Path.Combine(junction, "new.rvt"), false);
            if (File.ReadAllText(project) != "original" || File.ReadAllText(template) != "template")
                throw new Exception("Validation changed an existing file");
        }
        finally
        {
            if (Directory.Exists(junction)) Directory.Delete(junction);
            Directory.Delete(subdir);
            File.Delete(project);
            File.Delete(template);
            Directory.Delete(root);
        }
        return Task.CompletedTask;
    }

    private static void Refuse(string path, bool mustExist, string extension = ".rvt")
    {
        try { RevitProjectPaths.Validate(path, extension, mustExist); }
        catch (ArgumentException) { return; }
        catch (IOException) { return; }
        throw new Exception("Accepted invalid project path: " + path);
    }
}
