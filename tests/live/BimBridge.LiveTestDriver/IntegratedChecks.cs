using System.Diagnostics;
using System.Text.Json;

namespace BimBridge.LiveTestDriver;

internal static partial class Program
{
    // These checks are opt-in. They require a generic model family template
    // and a project template with a level and conduit types.
    private static Task<JsonElement> ProviderAsync(McpClient client, DriverOptions options,
        string provider, string toolName, object arguments, bool read = false, bool preview = false) =>
        read
            ? client.CallToolAsync("aec_call_provider_read", new { provider, toolName, arguments }, false, options.Timeout)
            : client.CallToolAsync("aec_call_provider_write",
                new { provider, toolName, arguments, dryRun = preview, timeoutSeconds = 120 }, false, options.Timeout);

    private static JsonElement Payload(JsonElement value)
    {
        Require(value.GetProperty("status").GetString() == "succeeded", "Structured operation failed.");
        return value.GetProperty("result").GetProperty("result");
    }

    private static async Task CreateFromHomeAsync(McpClient mcp, Process revit, LiveReport report,
        DriverOptions options, string documentPath)
    {
        var home = await WaitForBootstrapAsync(options, revit, "home.json");
        Require(home.GetProperty("token").GetString() == options.Token &&
            home.GetProperty("runId").GetString() == options.RunId &&
            home.GetProperty("version").GetString() == options.Version &&
            home.GetProperty("processId").GetInt32() == revit.Id &&
            home.GetProperty("stage").GetString() == "home", "Home bootstrap identity mismatch.");
        var instance = await WaitForInstanceAsync(mcp, options, revit.Id);
        var instanceId = instance.GetProperty("instanceId").GetString();
        var info = await mcp.CallToolAsync("aec_get_document_info", new { instanceId }, false, options.Timeout);
        Require(info.GetProperty("processId").GetInt32() == revit.Id &&
            info.GetProperty("document").ValueKind == JsonValueKind.Null, "Home should have no active document.");
        var args = new { instanceId, path = documentPath, templatePath = options.TemplatePath };
        var preview = await ProviderAsync(mcp, options, "revit.connector.v1", "create_project", args, preview: true);
        Require(preview.GetProperty("status").GetString() == "previewed" &&
            !preview.GetProperty("willExecute").GetBoolean() && !File.Exists(documentPath), "Creation preview wrote a file.");
        var created = Payload(await ProviderAsync(mcp, options, "revit.connector.v1", "create_project", args));
        Require(created.GetProperty("created").GetBoolean() && created.GetProperty("active").GetBoolean() &&
            File.Exists(documentPath) && PathsEqual(created.GetProperty("document").GetProperty("path").GetString(),
                documentPath), "Creation from Home failed to save and activate the exact file.");
        AddCheck(report, "create_project_home", true, "Verified Home, dry run, creation and activation of a new local project.");
    }

    private static async Task VerifyTaskAndFamilyAsync(McpClient mcp, LiveReport report, DriverOptions options,
        string instanceId, string documentPath)
    {
        const string coordination = "bimbridge.coordination.v1";
        Task<JsonElement> Control(string name, object args) =>
            ProviderAsync(mcp, options, coordination, name, args, read: name == "task_status");
        Task<JsonElement> Submit(string name) =>
            Control("task_submit", new { instanceId, name, owner = "live-driver", leaseSeconds = 300 });
        var a = await Submit("First");
        var b = await Submit("Second");
        var taskId = a.GetProperty("task").GetProperty("taskId").GetString();
        var taskToken = a.GetProperty("token").GetString();
        var first = new { instanceId, taskId, token = taskToken };
        var second = new { instanceId, taskId = b.GetProperty("task").GetProperty("taskId").GetString(),
            token = b.GetProperty("token").GetString() };
        Require(a.GetProperty("task").GetProperty("status").GetString() == "active" &&
            b.GetProperty("task").GetProperty("status").GetString() == "queued", "Task claim order mismatch.");
        var board = await Control("task_status", new { instanceId });
        Require(board.GetProperty("currentTaskId").GetString() == taskId &&
            !board.GetRawText().Contains(taskToken!) && !board.GetRawText().Contains(second.token!) &&
            board.GetProperty("tasks").EnumerateArray().Any(t => t.GetProperty("taskId").GetString() == taskId &&
                t.GetProperty("documentTitle").GetString() == report.DocumentTitle), "Queue board identity mismatch.");
        await Control("task_renew", new { instanceId, taskId, token = taskToken, leaseSeconds = 300 });
        AddCheck(report, "task_queue", true, "Verified FIFO wait, credentials withheld from status, title and renewal.");

        async Task<JsonElement> Family(string action, string job)
        {
            var args = new Dictionary<string, object?>
            {
                ["instanceId"] = instanceId, ["taskId"] = taskId, ["taskToken"] = taskToken,
                ["action"] = action, ["jobId"] = job, ["documentName"] = "Fixture" + job
            };
            if (action == "begin") args["templatePath"] = options.IntegratedFamilyTemplate;
            var response = await ProviderAsync(mcp, options, "bimbridge.family.v1", "family_session", args);
            Require(response.GetProperty("status").GetString() == "succeeded", "Family operation failed: " + action);
            return response.GetProperty("result");
        }

        var start = await Family("begin", "First");
        Require(PathsEqual(start.GetProperty("parkingDocument").GetProperty("path").GetString(), documentPath),
            "Family did not bind to the initial project.");
        var familyTitle = start.GetProperty("document").GetProperty("title").GetString();
        async Task<JsonElement> Step(string mode, string code)
        {
            var result = await Control("task_step", new { instanceId, taskId, token = taskToken, documentTitle = familyTitle,
                mode, code, description = "Verify disposable generic model geometry", timeoutSeconds = 90 });
            Require(result.GetProperty("status").GetString() == "succeeded", "Owned family step failed.");
            return result.GetProperty("result");
        }
        var form = await Step("write", """
            var profile = new CurveArray();
            var points = new [] {XYZ.Zero, new XYZ(2,0,0), new XYZ(2,1,0), new XYZ(0,1,0)};
            for (int i=0;i<4;i++) profile.Append(Line.CreateBound(points[i],points[(i+1)%4]));
            var loops = new CurveArrArray(); loops.Append(profile);
            var sketch = SketchPlane.Create(doc, Plane.CreateByNormalAndOrigin(XYZ.BasisZ, XYZ.Zero));
            var solid = doc.FamilyCreate.NewExtrusion(true, loops, sketch, 1.0);
            return solid.Id.Value;
            """);
        var read = await Step("read", "var solid = (Extrusion)doc.GetElement(new ElementId(" +
            form.GetInt64() + "L)); return solid.get_Geometry(new Options()).OfType<Solid>().Sum(s=>s.Volume);");
        Require(Math.Abs(read.GetDouble() - 2) < 1e-6, "Native family solid volume did not match.");
        var view = await Family("prepare_view", "First");
        var image = Payload(await ProviderAsync(mcp, options, "revit.connector.v1", "capture_view",
            new { instanceId, taskId, taskToken, documentTitle = familyTitle, fileStem = "family-acceptance",
                viewId = view.GetProperty("viewId").GetInt64(), pixelSize = 900, dpi = 150 }, read: true));
        File.Copy(image.GetProperty("path").GetString()!, Path.Combine(options.RunDirectory, "family.png"));
        var closed = await Family("save_close", "First");
        Require(closed.GetProperty("closed").GetBoolean() && closed.GetProperty("saved").GetBoolean() &&
            File.Exists(closed.GetProperty("artifactPath").GetString()) &&
            PathsEqual(closed.GetProperty("document").GetProperty("path").GetString(), documentPath),
            "Family was not saved, closed and parked.");
        AddCheck(report, "family_save", true, "Created and read back a solid, captured its 3D view, saved and closed the family.");
        await Control("task_release", first);
        var holder = await Control("task_poll", second);
        Require(holder.GetProperty("status").GetString() == "active", "Second task did not acquire the released lease.");
        await Control("task_release", second);
        AddCheck(report, "task_handover", true, "Second task acquired the released instance.");

        var other = Path.Combine(options.RunDirectory, "Other-" + options.RunId + ".rvt");
        var created = Payload(await ProviderAsync(mcp, options, "revit.connector.v1", "create_project",
            new { instanceId, path = other, unitSystem = "metric" }));
        Require(PathsEqual(created.GetProperty("document").GetProperty("path").GetString(), other),
            "Second disposable project was not activated.");
        var c = await Submit("Rebind");
        taskId = c.GetProperty("task").GetProperty("taskId").GetString();
        taskToken = c.GetProperty("token").GetString();
        var rebound = await Family("begin", "Second");
        Require(PathsEqual(rebound.GetProperty("parkingDocument").GetProperty("path").GetString(), other),
            "Family retained the previous parking document.");
        var abort = await Family("abort", "Second");
        Require(abort.GetProperty("closed").GetBoolean() &&
            PathsEqual(abort.GetProperty("document").GetProperty("path").GetString(), other),
            "Family abort did not return to the new project.");
        await Control("task_release", new { instanceId, taskId, token = taskToken });
        var cancelled = await Submit("Cancel");
        await Control("task_cancel", new { instanceId, taskId = cancelled.GetProperty("task").GetProperty("taskId").GetString(),
            token = cancelled.GetProperty("token").GetString() });
        var final = await Control("task_status", new { instanceId });
        Require(!final.TryGetProperty("currentTaskId", out var remaining) || remaining.ValueKind == JsonValueKind.Null,
            "Task still held the instance after cancellation.");
        AddCheck(report, "family_rebind", true, "Verified new parking document, abort, lease release and cancellation.");

        foreach (var (provider, toolName, path) in new[] {
            ("bimbridge.document.v1", "open_document", documentPath),
            ("revit.connector.v1", "open_project", other),
            ("revit.connector.v1", "open_project", documentPath) })
        {
            var result = Payload(await ProviderAsync(mcp, options, provider, toolName, new { instanceId, path }));
            var active = await mcp.CallToolAsync("aec_get_document_info", new { instanceId }, false, options.Timeout);
            Require(PathsEqual(result.GetProperty("document").GetProperty("path").GetString(), path) &&
                PathsEqual(active.GetProperty("document").GetProperty("path").GetString(), path),
                "Project switch failed: " + toolName);
        }
        AddCheck(report, "project_switch", true, "Both open providers switched and re-read the active project.");
    }

    private static async Task VerifyConduitsAsync(McpClient mcp, Dictionary<string, object?> target,
        LiveReport report, DriverOptions options)
    {
        var fixture = await ExecuteAsync(mcp, "aec_execute_write", target, "Create two disposable straight conduits", """
            var level = new FilteredElementCollector(doc).OfClass(typeof(Level)).Cast<Level>().OrderBy(l => l.Elevation).First();
            var viewType = new FilteredElementCollector(doc).OfClass(typeof(ViewFamilyType)).Cast<ViewFamilyType>()
                .First(t => t.ViewFamily == ViewFamily.ThreeDimensional);
            var view = View3D.CreateIsometric(doc, viewType.Id);
            view.Discipline = ViewDiscipline.Coordination;
            var z = level.Elevation + 3;
            var a = Autodesk.Revit.DB.Electrical.Conduit.Create(doc, ElementId.InvalidElementId,
                new XYZ(0,0,z), new XYZ(5,0,z), level.Id);
            var b = Autodesk.Revit.DB.Electrical.Conduit.Create(doc, a.GetTypeId(),
                new XYZ(7,0,z), new XYZ(12,0,z), level.Id);
            return new { first = a.Id.Value, second = b.Id.Value, view = view.Id.Value };
            """, false, options.Timeout);
        var ids = fixture.GetProperty("result");
        var firstId = ids.GetProperty("first").GetInt64();
        var secondId = ids.GetProperty("second").GetInt64();
        var viewId = ids.GetProperty("view").GetInt64();
        var instanceId = target["instanceId"];
        var documentTitle = target["documentTitle"];
        const string provider = "bimbridge.conduit.v1";
        async Task<JsonElement> Discover() => Payload(await ProviderAsync(mcp, options, provider,
            "find_open_conduit_ends", new { instanceId, documentTitle, viewId, minX = 4, minY = -1,
                maxX = 8, maxY = 1, limit = 100 }, read: true));
        async Task<JsonElement> Inspect() => Payload(await ProviderAsync(mcp, options, provider,
            "get_conduit_ends", new { instanceId, documentTitle, firstId, secondId }, read: true));
        var discovery = await Discover();
        var found = discovery.GetProperty("conduits").EnumerateArray().Select(x => x.GetProperty("id").GetInt64()).ToHashSet();
        Require(found.Contains(firstId) && found.Contains(secondId), "Discovery missed the two native conduit ends.");
        var before = await Inspect();
        static JsonElement Ends(JsonElement pair, string side) => pair.GetProperty(side).GetProperty("ends");
        static int Pick(JsonElement ends, double x) => ends.EnumerateArray().Single(end =>
            Math.Abs(end.GetProperty("xyzFeet")[0].GetDouble() - x) < 1e-6 && !end.GetProperty("connected").GetBoolean())
            .GetProperty("index").GetInt32();
        var firstEnd = Pick(Ends(before, "first"), 5);
        var secondEnd = Pick(Ends(before, "second"), 7);
        var pair = new { instanceId, documentTitle, firstId, secondId, firstEnd, secondEnd };
        var preview = await ProviderAsync(mcp, options, provider, "connect_conduits", pair, preview: true);
        Require(preview.GetProperty("status").GetString() == "previewed" &&
            before.GetRawText() == (await Inspect()).GetRawText(), "Preview changed a native conduit.");
        var connected = Payload(await ProviderAsync(mcp, options, provider, "connect_conduits", pair));
        Require(connected.GetProperty("route").GetString() == "direct", "Expected a direct connection.");
        var after = await Inspect();
        foreach (var (side, index) in new[] { ("first", firstEnd), ("second", secondEnd) })
        {
            var ends = Ends(after, side);
            Require(ends[index].GetProperty("connected").GetBoolean() &&
                !ends[1 - index].GetProperty("connected").GetBoolean() &&
                Ends(before, side)[1 - index].GetProperty("xyzFeet").GetRawText() ==
                ends[1 - index].GetProperty("xyzFeet").GetRawText(), "Connection or fixed end did not match.");
        }
        Require(!(await Discover()).GetProperty("conduits").EnumerateArray()
            .Any(x => x.GetProperty("id").GetInt64() == firstId || x.GetProperty("id").GetInt64() == secondId),
            "Connected ends were still reported as open within the query rectangle.");
        var cleanup = await ExecuteAsync(mcp, "aec_execute_write", target, "Remove only the live conduit fixtures",
            "var ids = new long[]{" + firstId + "L," + secondId + "L," + viewId +
            "L}.Select(id => new ElementId(id)).ToList(); doc.Delete(ids); return ids.All(id=>doc.GetElement(id)==null);",
            false, options.Timeout);
        Require(cleanup.GetProperty("result").GetBoolean(), "Conduit cleanup failed.");
        AddCheck(report, "conduit_connection", true, "Discovered, connected and verified endpoints and fixed ends.", after);
    }
}
