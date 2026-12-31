using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.Revit.DB;
using Autodesk.Revit.DB.Electrical;
using Autodesk.Revit.UI;
using BimBridge.Host;

namespace BimBridge.Revit;

internal static class RevitConduitService
{
    public static object Execute(Document document, ConnectorRequest request)
    {
        var options = request.Conduit ?? throw new InvalidOperationException("Conduit options are required");
        var first = GetConduit(document, options.FirstId);
        var second = GetConduit(document, options.SecondId);
        var firstAxis = GetAxis(first);
        var secondAxis = GetAxis(second);
        if (request.Operation == "conduit.ends")
            return new { first = Describe(first, firstAxis), second = Describe(second, secondAxis) };

        int firstEnd = options.FirstEnd ?? throw new InvalidOperationException("firstEnd is required");
        int secondEnd = options.SecondEnd ?? throw new InvalidOperationException("secondEnd is required");
        var created = ConduitRouter.Connect(
            document, first, firstAxis.GetEndPoint(firstEnd), second, secondAxis.GetEndPoint(secondEnd));
        return new
        {
            firstId = options.FirstId,
            secondId = options.SecondId,
            firstEnd,
            secondEnd,
            route = created.Length == 0 ? "direct" : created.Length == 1 ? "elbow" : "bridge",
            createdIds = created.Select(RevitApiCompatibility.GetElementIdValue).ToArray()
        };
    }

    private const int DefaultOpenEndLimit = 200;
    private const int MaxLabels = 50;
    private const int MaxLabelTextLength = 200;

    // Read-only discovery: straight conduits visible in one view that have at
    // least one unconnected end (inside the optional plan region), plus text
    // notes whose text contains a caller-supplied label fragment.
    public static object FindOpenEnds(UIDocument uiDocument, ConnectorRequest request)
    {
        var options = request.Conduit ?? throw new InvalidOperationException("Conduit options are required");
        var document = uiDocument.Document;
        var view = options.ViewId.HasValue
            ? document.GetElement(new ElementId(options.ViewId.Value)) as View
                ?? throw new InvalidOperationException($"Element {options.ViewId.Value} is not a view")
            : uiDocument.ActiveView ?? throw new InvalidOperationException("There is no active view");
        if (view.IsTemplate)
            throw new InvalidOperationException("A view template cannot be searched");

        bool hasRegion = options.MinX.HasValue;
        bool Inside(XYZ point) => !hasRegion ||
            (point.X >= options.MinX!.Value && point.X <= options.MaxX!.Value &&
             point.Y >= options.MinY!.Value && point.Y <= options.MaxY!.Value);

        var labels = string.IsNullOrWhiteSpace(options.LabelContains)
            ? new object[0]
            : new FilteredElementCollector(document, view.Id).OfClass(typeof(TextNote)).Cast<TextNote>()
                .Where(note => note.Text != null &&
                    note.Text.IndexOf(options.LabelContains!.Trim(), StringComparison.OrdinalIgnoreCase) >= 0)
                .OrderBy(note => RevitApiCompatibility.GetElementIdValue(note.Id))
                .Take(MaxLabels)
                .Select(note => (object)new
                {
                    id = RevitApiCompatibility.GetElementIdValue(note.Id),
                    text = Truncate(note.Text.Trim(), MaxLabelTextLength),
                    xyzFeet = new[] { note.Coord.X, note.Coord.Y, note.Coord.Z }
                })
                .ToArray();

        int limit = options.Limit ?? DefaultOpenEndLimit;
        int matched = 0;
        var conduits = new List<object>();
        foreach (var conduit in new FilteredElementCollector(document, view.Id).OfClass(typeof(Conduit)).Cast<Conduit>()
                     .OrderBy(c => RevitApiCompatibility.GetElementIdValue(c.Id)))
        {
            if (!((conduit.Location as LocationCurve)?.Curve is Line axis))
                continue;
            var ends = Enumerable.Range(0, 2).Select(index =>
            {
                var point = axis.GetEndPoint(index);
                var outward = (point - axis.GetEndPoint(1 - index)).Normalize();
                var port = conduit.ConnectorManager.Connectors.Cast<Connector>().FirstOrDefault(
                    c => c.ConnectorType == ConnectorType.End && c.Origin.DistanceTo(point) < 1e-6);
                return new
                {
                    index,
                    point,
                    connected = port != null && port.IsConnected,
                    xyzFeet = new[] { point.X, point.Y, point.Z },
                    outward = new[] { outward.X, outward.Y, outward.Z }
                };
            }).ToArray();
            if (!ends.Any(end => !end.connected && Inside(end.point)))
                continue;
            matched++;
            if (conduits.Count >= limit)
                continue;
            conduits.Add(new
            {
                id = RevitApiCompatibility.GetElementIdValue(conduit.Id),
                diameterFeet = conduit.Diameter,
                pinned = conduit.Pinned,
                ends = ends.Select(end => new { end.index, end.xyzFeet, end.outward, end.connected }).ToArray()
            });
        }

        return new
        {
            view = new { id = RevitApiCompatibility.GetElementIdValue(view.Id), name = view.Name, viewType = view.ViewType.ToString() },
            region = hasRegion
                ? new { minX = options.MinX!.Value, minY = options.MinY!.Value, maxX = options.MaxX!.Value, maxY = options.MaxY!.Value }
                : null,
            labels,
            conduits,
            matchedCount = matched,
            returnedCount = conduits.Count,
            truncated = matched > conduits.Count
        };
    }

    private static string Truncate(string value, int length) =>
        value.Length <= length ? value : value.Substring(0, length);

    private static Conduit GetConduit(Document document, long id) =>
        document.GetElement(new ElementId(id)) as Conduit
        ?? throw new InvalidOperationException($"Element {id} is not a conduit");

    private static Line GetAxis(Conduit conduit) =>
        (conduit.Location as LocationCurve)?.Curve as Line
        ?? throw new InvalidOperationException("Both conduits must be straight");

    private static object Describe(Conduit conduit, Line axis) => new
    {
        id = RevitApiCompatibility.GetElementIdValue(conduit.Id),
        diameterFeet = conduit.Diameter,
        pinned = conduit.Pinned,
        ends = Enumerable.Range(0, 2).Select(index =>
        {
            var point = axis.GetEndPoint(index);
            var port = conduit.ConnectorManager.Connectors.Cast<Connector>().Single(
                c => c.ConnectorType == ConnectorType.End && c.Origin.DistanceTo(point) < 1e-6);
            return new { index, xyzFeet = new[] { point.X, point.Y, point.Z }, connected = port.IsConnected };
        }).ToArray()
    };
}
