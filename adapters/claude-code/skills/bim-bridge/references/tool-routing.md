# Tool routing

## Prefer structured tools

Choose the narrowest tool that can complete the request. Structured tools make
intent, validation, idempotency, and approval behavior clearer than arbitrary
code. Query before mutation and return stable element/entity identifiers.

## Starting Revit and opening a model (including after a crash)

Never launch Revit with the model as an argument. Start Revit first, verify,
then open the model through BIM Bridge:

1. Check what is running: `Get-Process Revit,acad`. If a Revit process for the
   target year exists but its connector is gone or it is not responding, report
   it instead of killing it; it may hold unsaved work.
2. Start the exact release with no file:
   `Start-Process "C:\Program Files\Autodesk\Revit <year>\Revit.exe" -PassThru`.
3. Poll `aec_list_instances` (every few seconds, up to about 4 minutes) until an
   instance with that `processId` appears with `document: null`. On every poll,
   list the process's visible top-level windows by title and class through
   Win32. Do not take screen captures: other apps may be on top. A `#32770`
   window is a dialog, and it can appear before the Home screen. Stop waiting
   and report it to the user. Never click "Security - Unsigned Add-In" or any
   other trust prompt. The operator must resolve it before you continue.
4. Run `aec_list_providers` with `probe: true` and confirm the instance
   advertises `document.open`.
5. Call `bimbridge.document.v1` `open_document` with `instanceId` and the
   absolute `.rvt` path. Use `dryRun: true` first, then run it with
   `timeoutSeconds: 300`.
6. Read `dialogs` in the result. Inspect each attempted cancellation. Stop if a
   prompt needs input. If the open failed because of one, report the dialog ID and
   message, because a human decision is needed. Confirm
   `aec_get_document_info` reports the expected document. Opening never saves;
   `upgradedInMemory: true` means the file stays at its old release until a
   human saves it.
7. If the call timed out, Revit may still be opening. Poll `aec_list_instances`
   instead of retrying the open.

To close Revit, first check `doc.IsModified`. `CloseMainWindow` can be ignored,
so post `PostableCommand.ExitRevit` instead. A workshared local model then
raises "Local Changes Not Synchronized with Central" and "Close Project"
(ownership) prompts even with no changes. Those choices belong to the user:
never synchronize with central without their explicit instruction.

## Revit conduit connection jobs

Use the `bimbridge.conduit.v1` tools; no user selection or dynamic code is
needed:

1. `find_open_conduit_ends` (read) with `labelContains` to locate the exercise
   or area label, then again with a plan region (`minX`/`minY`/`maxX`/`maxY`,
   feet) around it. Each returned end carries coordinates, an outward
   direction and its connection state.
2. Pair ends from those facts: same diameter, outward directions facing each
   other's run, and nested order (the inner run of one bundle meets the inner
   run of the other) so routes do not cross. Check elevations (`z`).
3. `get_conduit_ends` per pair to confirm indices, then `connect_conduits` with
   `dryRun: true` for every pair before any write.
4. Execute one pair at a time and stop on the first failure. Coplanar ends get
   one elbow. Skew ends (different elevations or planes) get a bridging conduit
   between the two open ends plus two elbows, because a bridge from one end to
   the other is coplanar with each original run.
5. Read back links, elbow angles and clearances, then capture the view.

## Revit fallback code

Revit 2024 compiles fallback code with CodeDOM (C# 5): avoid `?.`, `??=`,
`is` patterns, string interpolation, tuples and out-variable declarations.


Run through the Revit connector's `ExternalEvent` context. Use the provided
variables `uiApp`, `uiDoc`, `doc`, and `transaction`. Do not create another UI
thread or start/commit a top-level transaction: the connector owns one native
transaction group per write request and rolls it back on any exception. Return
only JSON-serializable primitives, arrays, dictionaries, or anonymous objects.

Example read body:

```csharp
return new FilteredElementCollector(doc)
    .OfClass(typeof(Wall)).Take(100)
    .Select(e => new { id = e.Id.Value, name = e.Name }).ToList();
```

Example write body:

```csharp
var curve = Line.CreateBound(new XYZ(0, 0, 0), new XYZ(10, 0, 0));
var level = new FilteredElementCollector(doc).OfClass(typeof(Level)).Cast<Level>().First();
var wall = Wall.Create(doc, curve, level.Id, false);
return new { id = wall.Id.Value, uniqueId = wall.UniqueId };
```

## AutoCAD fallback code

Run through the connector's supported command context. Lock the target document
and transaction are already provided as `document`, `database`, `editor`, and
`transaction`. Do not lock, commit, abort, or dispose them in generated code.
Open objects in the least permissive mode and return JSON-serializable data.

Example read body:

```csharp
var table = (BlockTable)transaction.GetObject(database.BlockTableId, OpenMode.ForRead);
var space = (BlockTableRecord)transaction.GetObject(table[BlockTableRecord.ModelSpace], OpenMode.ForRead);
return space.Cast<ObjectId>().Take(100).Select(id => new { handle = id.Handle.ToString() }).ToList();
```

Example write body:

```csharp
var table = (BlockTable)transaction.GetObject(database.BlockTableId, OpenMode.ForRead);
var space = (BlockTableRecord)transaction.GetObject(table[BlockTableRecord.ModelSpace], OpenMode.ForWrite);
var line = new Line(new Point3d(0, 0, 0), new Point3d(1000, 0, 0));
space.AppendEntity(line);
transaction.AddNewlyCreatedDBObject(line, true);
return new { handle = line.Handle.ToString(), type = "Line" };
```

## Cross-version behavior

Use connector capabilities rather than guessing from a year number. Do not use
a 2027-only API in a 2024 session. If a capability is absent, explain the
version limitation or choose a documented compatibility path.

## Focused Revit view capture

When the user authorizes visual verification, search for the structured Revit
view-capture tool, inspect its schema, and invoke it through
`aec_call_provider_read`. The built-in `revit.view.capture` capability exports
the active view or one exact `viewId`, `viewUniqueId`, or `viewName` to PNG. It
accepts bounded `pixelSize`, `dpi`, and `fitDirection` arguments and returns the
created path plus view identity. Files are written only under BIM Bridge's local
capture directory; callers cannot choose an arbitrary filesystem directory.

Do not change view orientation, visibility, crop, or section-box state in the
capture request. If a verification view must be prepared, create or update it
in the preceding write request and then capture it separately. If provider
discovery proves that the installed connector predates `view.capture`, use the
explicit `revit.code.read` compatibility fallback below until BIM Bridge is
upgraded.

Legacy compatibility method body:

```csharp
var view = new FilteredElementCollector(doc)
    .OfClass(typeof(View3D)).Cast<View3D>()
    .First(v => !v.IsTemplate && v.Name == "BB-Demo Verification");
var root = @"C:\\bounded\\verification-output";
System.IO.Directory.CreateDirectory(root);
var prefix = System.IO.Path.Combine(
    root,
    "revit-" + uiApp.Application.VersionNumber + "-verification");
var options = new ImageExportOptions
{
    ExportRange = ExportRange.SetOfViews,
    FilePath = prefix,
    HLRandWFViewsFileType = ImageFileType.PNG,
    ShadowViewsFileType = ImageFileType.PNG,
    ImageResolution = ImageResolution.DPI_150,
    ZoomType = ZoomFitType.FitToPage,
    PixelSize = 1600,
    FitDirection = FitDirectionType.Horizontal
};
options.SetViewsAndSheets(new List<ElementId> { view.Id });
doc.ExportImage(options);
return System.IO.Directory.GetFiles(
    root,
    System.IO.Path.GetFileName(prefix) + "*.png");
```
