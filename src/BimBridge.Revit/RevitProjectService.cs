using System;
using Autodesk.Revit.DB;
using Autodesk.Revit.UI;
using BimBridge.Host;

namespace BimBridge.Revit;

// Runs only on the Revit UI thread. Creating a file and switching the active
// document cannot be enclosed in a modeling transaction or rolled back as one.
internal static class RevitProjectService
{
    public static ConnectorCompletion Execute(UIApplication app, ConnectorRequest request,
        bool familySessionOpen, Func<DocumentDescriptor?> refresh)
    {
        var stage = "validate";
        var created = false;
        var path = request.Project?.Path;
        try
        {
            var options = request.Project;
            if (request.Mode != "write" || request.ExpectedTarget == null || options == null ||
                !options.IsValid(request.Operation))
                throw new InvalidOperationException("project_write_options_and_target_required");
            if (familySessionOpen)
                throw new InvalidOperationException("project_family_session_active");
            if (app.ActiveUIDocument?.Document.IsModifiable == true)
                throw new InvalidOperationException("project_open_transaction");

            var create = request.Operation == "project.create";
            path = RevitProjectPaths.Validate(options.Path, ".rvt", mustExist: !create);
            if (create)
            {
                var template = options.TemplatePath == null ? null :
                    RevitProjectPaths.Validate(options.TemplatePath, ".rte", mustExist: true);
                stage = "create";
                var project = template != null
                    ? app.Application.NewProjectDocument(template)
                    : app.Application.NewProjectDocument(options.UnitSystem == "imperial" ? UnitSystem.Imperial : UnitSystem.Metric);
                try
                {
                    stage = "save_as";
                    RevitProjectPaths.Validate(path, ".rvt", mustExist: false);
                    using (var save = new SaveAsOptions { OverwriteExistingFile = false })
                    {
                        request.MarkSaveStarted();
                        project.SaveAs(path, save);
                        request.MarkSaveCompleted();
                    }
                    created = true;
                }
                finally
                {
                    // Close only our own background document, never a user's open project.
                    if (project.IsValidObject && !project.Close(false))
                        throw new InvalidOperationException("project_background_close_failed");
                }
            }
            else
            {
                // Do not enter upgrade, worksharing, or detach workflows implicitly.
                using (var file = BasicFileInfo.Extract(path))
                {
                    if (!file.IsSavedInCurrentVersion)
                        throw new InvalidOperationException("project_revit_version_mismatch");
                    if (file.IsWorkshared)
                        throw new InvalidOperationException("project_worksharing_unsupported");
                }
            }

            stage = "activate";
            RevitProjectPaths.Validate(path, ".rvt", mustExist: true);
            if (!Matches(app.ActiveUIDocument?.Document, path))
                app.OpenAndActivateDocument(path);

            stage = "verify";
            var active = app.ActiveUIDocument?.Document;
            var document = refresh();
            if (active == null || !Matches(active, path) ||
                !string.Equals(document?.Path, path, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("project_activation_mismatch");
            return new ConnectorCompletion
            {
                Status = ConnectorRequestStatus.Succeeded,
                Result = new { document, path, created, active = true, atomic = false,
                    isModified = active.IsModified, isReadOnly = active.IsReadOnly }
            };
        }
        catch (Exception ex)
        {
            // Activation may fail after SaveAs. Preserve that file and publish the
            // actual current document before releasing the instance task gate.
            var document = refresh();
            return new ConnectorCompletion
            {
                Status = stage == "validate" ? ConnectorRequestStatus.Rejected : ConnectorRequestStatus.Failed,
                Message = ex.Message,
                ErrorType = "project_" + stage + "_failed",
                RolledBack = false,
                Result = new { document, path, created, stage, atomic = false }
            };
        }
    }

    private static bool Matches(Document? document, string path) =>
        document != null && document.IsValidObject && !document.IsFamilyDocument &&
        string.Equals(document.PathName, path, StringComparison.OrdinalIgnoreCase);
}
