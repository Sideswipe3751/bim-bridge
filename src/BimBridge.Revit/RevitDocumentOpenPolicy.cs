using System;

namespace BimBridge.Revit;

internal sealed class RevitDocumentOpenException : Exception
{
    public RevitDocumentOpenException(string code, string message, object? evidence = null, Exception? inner = null)
        : base(message, inner)
    {
        Code = code;
        Evidence = evidence;
    }

    public string Code { get; }
    public object? Evidence { get; }
}

// Never turn a request for a detached document into activation of the original.
internal static class RevitDocumentOpenPolicy
{
    public static void Validate(bool central, bool alreadyOpen, bool detachRequested, object evidence)
    {
        if (central && alreadyOpen)
            throw new RevitDocumentOpenException("workshared_central_already_open",
                "The central model is already open in this session. Use a local copy or another session for a detached open.", evidence);
        if (central && !detachRequested)
            throw new RevitDocumentOpenException("workshared_central_requires_detach",
                "Open a local copy, or pass detachFromCentral to preserve worksets in a detached copy.", evidence);
        if (!central && detachRequested)
            throw new RevitDocumentOpenException("detach_requires_central",
                "Only a workshared central model can be opened with detachFromCentral.", evidence);
    }
}
