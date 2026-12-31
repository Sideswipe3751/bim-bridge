using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using Autodesk.Revit.DB;
using Autodesk.Revit.UI;
using Autodesk.Revit.UI.Events;
using BimBridge.Host;

namespace BimBridge.Revit;

// Instance-scoped lifecycle operation: open and activate an existing Revit
// project from the Home screen or another document. It opens no model
// transaction. Request cancellation only. An unhandled prompt may require
// operator action and must not be accepted on the user's behalf.
internal static class RevitDocumentOpenService
{
    private const int IdCancel = 2;
    private const int MaxDialogs = 20;
    private const int MaxMessageLength = 500;

    public static object Open(
        UIApplication application,
        ConnectorRequest request,
        Action refresh,
        Func<DocumentDescriptor?> activeDocument)
    {
        var options = request.DocumentOpen ?? throw new RevitDocumentOpenException("invalid_request", "Document open options are required");
        if (!ConnectorDocumentPaths.IsValid(options.Path))
            throw new RevitDocumentOpenException("invalid_path", "The path must be an absolute drive or UNC path to a .rvt file");
        var fullPath = Path.GetFullPath(options.Path);
        if (!File.Exists(fullPath))
            throw new RevitDocumentOpenException("file_not_found", "The Revit file does not exist: " + fullPath);

        var clock = Stopwatch.StartNew();
        var active = application.ActiveUIDocument?.Document;
        bool alreadyActive = active != null && SamePath(active.PathName, fullPath);
        bool alreadyOpen = alreadyActive || application.Application.Documents.Cast<Document>()
            .Any(document => !document.IsLinked && SamePath(document.PathName, fullPath));

        var file = ReadFileFacts(fullPath);
        if (file.IsSavedInLaterVersion)
            throw new RevitDocumentOpenException("saved_in_later_version",
                $"The file was saved in Revit {file.Format}, which is later than this Revit session", new { file = file.Public() });
        RevitDocumentOpenPolicy.Validate(file.IsWorkshared && file.IsCentral, alreadyOpen,
            options.DetachFromCentral, new { file = file.Public() });
        if (alreadyActive)
        {
            refresh();
            return Result(fullPath, alreadyOpen: true, alreadyActive: true, activeDocument(), file, false, new List<object>(), clock);
        }
        bool detach = options.DetachFromCentral;

        var dialogs = new List<object>();
        EventHandler<DialogBoxShowingEventArgs> onDialog = (_, args) => Dismiss(args, dialogs);
        application.DialogBoxShowing += onDialog;
        UIDocument? opened;
        try
        {
            var modelPath = ModelPathUtils.ConvertUserVisiblePathToModelPath(fullPath);
            var openOptions = new OpenOptions();
            if (detach)
                openOptions.DetachFromCentralOption = DetachFromCentralOption.DetachAndPreserveWorksets;
            opened = application.OpenAndActivateDocument(modelPath, openOptions, false);
        }
        catch (Exception exception) when (!(exception is RevitDocumentOpenException))
        {
            refresh();
            throw new RevitDocumentOpenException("open_failed", "Revit could not open the document: " + exception.Message,
                new { file = file.Public(), dialogs, exceptionType = exception.GetType().FullName }, exception);
        }
        finally
        {
            application.DialogBoxShowing -= onDialog;
        }

        refresh();
        // The Revit API returns a new managed wrapper for each Document access, so
        // identity is compared by path (or by title for a detached, unsaved copy),
        // never by object reference.
        string stem = Path.GetFileNameWithoutExtension(fullPath);
        bool IsRequested(Document? candidate) => candidate != null && (detach
            ? string.IsNullOrEmpty(candidate.PathName) &&
              (candidate.Title ?? "").StartsWith(stem, StringComparison.OrdinalIgnoreCase)
            : SamePath(candidate.PathName, fullPath));
        if (!IsRequested(opened?.Document) || !IsRequested(application.ActiveUIDocument?.Document))
            throw new RevitDocumentOpenException("open_verification_failed",
                "Revit did not activate the requested document", new { file = file.Public(), dialogs });

        return Result(fullPath, alreadyOpen, alreadyActive: false, activeDocument(), file, detach, dialogs, clock);
    }

    private static object Result(string path, bool alreadyOpen, bool alreadyActive, DocumentDescriptor? document,
        FileFacts? file, bool detached, List<object> dialogs, Stopwatch clock) => new
    {
        opened = true,
        path,
        alreadyOpen,
        alreadyActive,
        detached,
        document,
        file = file?.Public(),
        upgradedInMemory = file != null && !file.IsSavedInCurrentVersion,
        dialogs,
        elapsedMilliseconds = clock.ElapsedMilliseconds
    };

    private static void Dismiss(DialogBoxShowingEventArgs args, List<object> dialogs)
    {
        string kind = args is TaskDialogShowingEventArgs ? "task" : args is MessageBoxShowingEventArgs ? "message" : "other";
        string? message = (args as TaskDialogShowingEventArgs)?.Message ?? (args as MessageBoxShowingEventArgs)?.Message;
        string action = "not_dismissed";
        if (args.OverrideResult(IdCancel)) action = "cancel";
        if (dialogs.Count < MaxDialogs)
        {
            dialogs.Add(new
            {
                dialogId = args.DialogId,
                kind,
                message = message == null ? null : message.Length <= MaxMessageLength ? message : message.Substring(0, MaxMessageLength),
                action
            });
        }
    }

    private static bool SamePath(string? candidate, string fullPath)
    {
        if (string.IsNullOrEmpty(candidate)) return false;
        try { return string.Equals(Path.GetFullPath(candidate), fullPath, StringComparison.OrdinalIgnoreCase); }
        catch (Exception) { return false; }
    }

    private static FileFacts ReadFileFacts(string path)
    {
        try
        {
            using (var info = BasicFileInfo.Extract(path))
            {
                return new FileFacts
                {
                    IsWorkshared = info.IsWorkshared,
                    IsCentral = info.IsCentral,
                    IsLocal = info.IsLocal,
                    IsSavedInCurrentVersion = info.IsSavedInCurrentVersion,
                    IsSavedInLaterVersion = info.IsSavedInLaterVersion,
                    Format = info.Format
                };
            }
        }
        catch (Exception exception)
        {
            throw new RevitDocumentOpenException("unreadable_file", "Revit could not read the file header: " + exception.Message, null, exception);
        }
    }

    private sealed class FileFacts
    {
        public bool IsWorkshared { get; set; }
        public bool IsCentral { get; set; }
        public bool IsLocal { get; set; }
        public bool IsSavedInCurrentVersion { get; set; }
        public bool IsSavedInLaterVersion { get; set; }
        public string? Format { get; set; }

        public object Public() => new
        {
            savedInFormat = Format,
            savedInCurrentVersion = IsSavedInCurrentVersion,
            workshared = IsWorkshared,
            central = IsCentral,
            local = IsLocal
        };
    }
}
