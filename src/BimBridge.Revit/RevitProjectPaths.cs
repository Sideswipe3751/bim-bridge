using System;
using System.IO;
using System.Text.RegularExpressions;
using BimBridge.Host;

namespace BimBridge.Revit;

// The same guard runs immediately before each native file operation.
internal static class RevitProjectPaths
{
    private static readonly Regex ReservedDevice = new Regex(
        @"\A(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9¹²³]) *(?:\.|\z)",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    public static string Validate(string path, string extension, bool mustExist)
    {
        if (string.IsNullOrWhiteSpace(path) || !Regex.IsMatch(path, @"\A[A-Za-z]:[\\/]"))
            throw new ArgumentException("project_absolute_local_path_required");
        // Reject traversal and file aliases before Windows can normalize them.
        var invalid = Path.GetInvalidFileNameChars();
        foreach (var part in path.Substring(3).Split('\\', '/'))
        {
            if (part.Length == 0 || part.EndsWith(".", StringComparison.Ordinal) ||
                part.EndsWith(" ", StringComparison.Ordinal) || part.IndexOfAny(invalid) >= 0 ||
                ReservedDevice.IsMatch(part))
                throw new ArgumentException("project_invalid_path_component");
        }
        var fullPath = Path.GetFullPath(path);
        if (!string.Equals(Path.GetExtension(fullPath), extension, StringComparison.OrdinalIgnoreCase) ||
            string.IsNullOrWhiteSpace(Path.GetFileNameWithoutExtension(fullPath)))
            throw new ArgumentException("project_expected_" + extension.TrimStart('.'));

        var drive = new DriveInfo(fullPath.Substring(0, 3)).DriveType;
        if (drive != DriveType.Fixed && drive != DriveType.Removable && drive != DriveType.Ram)
            throw new IOException("project_local_drive_required");
        // BIM Bridge already distinguishes OneDrive placeholders from junctions
        // and symbolic links when walking the complete chain of ancestors.
        try { FamilySessionPaths.AssertNoLinks(fullPath); }
        catch (IOException ex) { throw new IOException("project_path_link_check_failed", ex); }
        if (!Directory.Exists(Path.GetDirectoryName(fullPath)))
            throw new DirectoryNotFoundException("project_parent_directory_missing");
        if (mustExist && !File.Exists(fullPath))
            throw new FileNotFoundException("project_file_missing", fullPath);
        if (!mustExist && (File.Exists(fullPath) || Directory.Exists(fullPath)))
            throw new IOException("project_path_already_exists");
        return fullPath;
    }
}
