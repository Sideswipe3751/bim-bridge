"""Instance-scoped Revit document lifecycle tools projected through the provider gateway.

``open_document`` opens and activates an existing Revit project in one exact
running Revit instance. Unlike model operations it must work from the Revit Home
screen, so it binds the instance, process and explicit Home or active document state. It never opens a
model transaction. The host attempts to cancel dialogs and records the outcome.
"""

from __future__ import annotations

import os
import re

from .hosts import execute_connector_operation, load_instances, select_instance
from .project_tools import RESERVED_DEVICE, validate_target

PROVIDER_ID = "bimbridge.document.v1"
OPERATION = "document.open"
MAX_PATH_LENGTH = 1024
TOOLS = {
    "open_document": (
        OPERATION,
        "write",
        "Open and activate an existing Revit project (.rvt) by absolute path in an exact running Revit "
        "instance, including from the Home screen. Returns the opened document identity, file facts "
        "and dialog cancellation evidence.",
    ),
}
OPERATIONS = {operation: access for operation, access, _ in TOOLS.values()}


def input_schema(operation=OPERATION, *, include_target=False):
    if operation != OPERATION:
        raise ValueError("Unknown document operation")
    properties = {
        "path": {"type": "string", "minLength": 4, "maxLength": MAX_PATH_LENGTH,
                 "description": "Absolute drive or UNC path to an existing .rvt file."},
        "detachFromCentral": {"type": "boolean", "default": False,
                              "description": "Required only for a workshared central model that is not already open. Preserves worksets in the detached copy."},
    }
    required = ["path"]
    if include_target:
        properties["instanceId"] = {"type": "string", "minLength": 1}
        required.append("instanceId")
    properties.update(taskId={"type": "string", "minLength": 1},
                      taskToken={"type": "string", "minLength": 1})
    return {"type": "object", "properties": properties, "required": required,
            "dependentRequired": {"taskId": ["taskToken"], "taskToken": ["taskId"]},
            "additionalProperties": False}


def descriptor(probe=False):
    instances, _ = load_instances()
    ready = any(instance.get("application") == "revit" and OPERATION in instance.get("capabilities", ())
                for instance in instances)
    return {"id": PROVIDER_ID, "displayName": "BIM Bridge Revit Documents", "version": "1",
            "application": "revit", "source": "builtin-host", "toolCount": len(TOOLS),
            "status": "ready" if ready else "unavailable" if probe else "configured",
            "error": None if ready or not probe else "No Revit connector advertises document.open"}


def schema(name):
    if name not in TOOLS:
        raise ValueError("Unknown document tool")
    operation, access, description = TOOLS[name]
    return {"provider": PROVIDER_ID, "access": access, "tool": {
        "name": name, "description": description,
        "inputSchema": input_schema(operation, include_target=True),
        "annotations": {"readOnlyHint": False, "destructiveHint": False,
                        "idempotentHint": False, "openWorldHint": False},
    }}


def search(query, limit):
    words = query.lower().replace("_", " ").split()
    tools = [
        {"provider": PROVIDER_ID, "name": name, "description": description, "access": access, "blocked": False}
        for name, (_, access, description) in TOOLS.items()
        if not words or any(word in (name.replace("_", " ") + " " + description).lower() for word in words)
    ]
    return {"tools": tools[:limit], "errors": []}


def is_valid_path(path):
    """Shape check mirrored by the connector: absolute drive/UNC .rvt path, no traversal."""
    if not isinstance(path, str) or not path or path != path.strip() or len(path) > MAX_PATH_LENGTH:
        return False
    if any(ch in path for ch in '*?"<>|') or any(ord(ch) < 32 for ch in path):
        return False
    drive = len(path) > 3 and path[0].isalpha() and path[0].isascii() and path[1] == ":" and path[2] in "\\/"
    unc = len(path) > 4 and path.startswith("\\\\") and path[2] != "."
    if not (drive or unc) or ":" in path[2:]:
        return False
    parts = re.split(r"[\\/]", path[3 if drive else 2:])
    if unc and len(parts) < 3:
        return False
    if any(not part or part.endswith((".", " ")) or RESERVED_DEVICE.match(part) for part in parts):
        return False
    return path.lower().endswith(".rvt") and bool(parts[-1][:-4].strip())


def validate(arguments, *, include_target=False):
    shape = input_schema(include_target=include_target)
    if (not isinstance(arguments, dict) or not set(shape["required"]) <= arguments.keys()
            or arguments.keys() - shape["properties"].keys()):
        raise ValueError("Invalid document tool arguments")
    if ("taskId" in arguments) != ("taskToken" in arguments):
        raise ValueError("taskId and taskToken must be supplied together")
    for key in ("instanceId", "taskId", "taskToken"):
        if key in arguments and (not isinstance(arguments[key], str) or not arguments[key].strip()):
            raise ValueError(f"{key} must be a non-empty string")
    if "detachFromCentral" in arguments and type(arguments["detachFromCentral"]) is not bool:
        raise ValueError("detachFromCentral must be a boolean")
    if not is_valid_path(arguments["path"]):
        raise ValueError("path must be an absolute drive or UNC path to a .rvt file without traversal segments")
    return dict(arguments)


def execute(instance, operation, arguments, access, *, dry_run=False, timeout=30):
    if OPERATIONS.get(operation) != access:
        raise ValueError("Document operation requires write access")
    values = validate(arguments)
    task_id, task_token = values.pop("taskId", None), values.pop("taskToken", None)
    if dry_run:
        # A preview must never authenticate to a network share.
        exists = None if values["path"].startswith("\\\\") else os.path.isfile(values["path"])
        if exists is False:
            raise ValueError("The Revit file does not exist: " + values["path"])
        return {"status": "succeeded", "result": {"dryRun": True, "executed": False, "exists": exists,
                                                  "currentDocument": instance.get("document"), **values}}
    return execute_connector_operation(
        instance, operation, values, access, timeout, task_id=task_id, task_token=task_token,
    )


def invoke(runtime, name, arguments, access, dry_run, timeout):
    schema(name)
    operation, required_access, _ = TOOLS[name]
    if access != required_access:
        raise ValueError("Document tool requires " + required_access + " access")
    values = validate(arguments, include_target=True)
    instance = select_instance({"application": "revit", "instanceId": values.pop("instanceId")})
    validate_target(instance, dry_run, timeout)
    request, plan = runtime._plan_connector(instance, operation, access, values, dry_run=dry_run)
    if not dry_run:
        plan.mark_execution_started()
    try:
        result = execute(instance, operation, values, access, dry_run=dry_run, timeout=timeout)
    except Exception:
        runtime.audit.record(request["correlationId"], "execution.failed", {"operation": operation})
        raise
    status = "previewed" if dry_run else result.get("status", "failed")
    runtime.audit.record(request["correlationId"], "execution.completed", {"status": status})
    return {"status": status, "provider": PROVIDER_ID, "tool": name, "access": access,
            "dryRun": dry_run, "simulationLevel": "gateway" if dry_run else "none",
            "result": result, **({"willExecute": False} if dry_run else {})}
