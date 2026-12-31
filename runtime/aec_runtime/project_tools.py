"""Structured Revit project lifecycle operations, including Revit Home."""

from __future__ import annotations

import re
from pathlib import PureWindowsPath
from typing import Any

from .hosts import execute_connector_operation


TOOLS = {
    "create_project": (
        "project.create",
        "Create a new Revit project, save to an unused local .rvt file and activate it, "
        "including from Revit Home with no active document. Supply a .rte template or "
        "a unit system (default metric). The parent directory must exist.",
    ),
    "open_project": (
        "project.open",
        "Open and activate an existing local, non-workshared .rvt project of the same "
        "Revit version, including from Revit Home with no active document.",
    ),
}
OPERATIONS = tuple(operation for operation, _ in TOOLS.values())
CAPABILITIES = tuple(f"revit.{operation}" for operation in OPERATIONS)
LIFECYCLE_CAPABILITIES = (*CAPABILITIES, "revit.document.open")
RESERVED_DEVICE = re.compile(r"^(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[0-9¹²³]) *(?:\.|$)", re.I)


def is_home_target(capability_id: str, target: dict[str, Any]) -> bool:
    """Explicit absence is a precondition, never a wildcard for an ordinary write."""
    return (
        capability_id in LIFECYCLE_CAPABILITIES
        and target.get("application") == "revit"
        and "document" in target
        and target["document"] is None
    )


def validate_target(target: dict[str, Any], dry_run: bool, timeout: int) -> None:
    if type(dry_run) is not bool or type(timeout) is not int or not 1 <= timeout <= 300:
        raise ValueError("Invalid project dryRun or timeoutSeconds")
    if target.get("application") != "revit" or type(target.get("processId")) is not int or target["processId"] < 1:
        raise ValueError("An exact Revit process is required")
    if not isinstance(target.get("instanceId"), str) or not target["instanceId"].strip():
        raise ValueError("An exact Revit instanceId is required")
    if "document" not in target:
        raise ValueError("An exact active document or explicit null for Revit Home is required")
    document = target["document"]
    if document is not None and (
        not isinstance(document, dict)
        or not all(isinstance(document.get(k), str) and document[k].strip() for k in ("id", "title"))
    ):
        raise ValueError("Invalid active document identity")


def input_schema(operation: str, *, include_target: bool = False) -> dict[str, Any]:
    string = {"type": "string", "minLength": 1, "maxLength": 512}
    path = {**string, "maxLength": 2048}
    fields = {
        "path": {**path, "description": "Absolute local Windows path to the .rvt file."},
        "taskId": string,
        "taskToken": string,
    }
    required = ["path"]
    schema = {
        "type": "object", "properties": fields, "required": required,
        "additionalProperties": False,
        "dependentRequired": {"taskId": ["taskToken"], "taskToken": ["taskId"]},
    }
    if operation == "project.create":
        fields["templatePath"] = {**path, "description": "Absolute local path to a Revit .rte template."}
        fields["unitSystem"] = {"type": "string", "enum": ["metric", "imperial"]}
        schema["not"] = {"required": ["templatePath", "unitSystem"]}
    if include_target:
        fields["instanceId"] = {**string, "description": "Exact running Revit instance."}
        required.append("instanceId")
    return schema


def schema(name: str) -> dict[str, Any]:
    operation, description = TOOLS[name]
    return {
        "name": name, "description": description,
        "inputSchema": input_schema(operation, include_target=True),
        "annotations": {
            "readOnlyHint": False, "destructiveHint": True,
            "idempotentHint": False, "openWorldHint": False,
        },
    }


def _validate_path(value: str, extension: str) -> None:
    # Only validate syntax here. The host checks the actual filesystem at execution.
    path = PureWindowsPath(value)
    if (
        not path.is_absolute() or len(path.drive) != 2
        or path.suffix.lower() != extension or not path.stem.strip()
        or any(c in '<>:"|?*' or ord(c) < 32 for c in value[2:])
        or any(not part or RESERVED_DEVICE.match(part) or part.endswith((" ", "."))
               for part in value[3:].replace("\\", "/").split("/"))
    ):
        raise ValueError(f"Expected an absolute local {extension} file path without traversal")


def validate(operation: str, arguments: dict[str, Any], *, include_target: bool = False) -> dict[str, Any]:
    if operation not in OPERATIONS or not isinstance(arguments, dict):
        raise ValueError("Invalid project operation or arguments")
    shape = input_schema(operation, include_target=include_target)
    fields = shape["properties"]
    if not set(shape["required"]) <= arguments.keys() or arguments.keys() - fields.keys():
        raise ValueError("Project tool requires " + ", ".join(shape["required"]) + " and only declared arguments")
    for key, value in arguments.items():
        if not isinstance(value, str) or not value.strip() or len(value) > fields[key].get("maxLength", 512):
            raise ValueError(f"{key} must be a bounded, non-empty string")
        if "enum" in fields[key] and value not in fields[key]["enum"]:
            raise ValueError(f"Invalid {key}")
    if ("taskId" in arguments) != ("taskToken" in arguments):
        raise ValueError("taskId and taskToken must be supplied together")
    _validate_path(arguments["path"], ".rvt")
    if "templatePath" in arguments:
        if "unitSystem" in arguments:
            raise ValueError("Choose templatePath or unitSystem, not both")
        _validate_path(arguments["templatePath"], ".rte")
    values = dict(arguments)
    if operation == "project.create" and "templatePath" not in values:
        values.setdefault("unitSystem", "metric")
    return values


def execute(instance: dict[str, Any], operation: str, arguments: dict[str, Any],
            *, dry_run: bool, timeout: int) -> dict[str, Any]:
    values = validate(operation, arguments)
    task_id, task_token = values.pop("taskId", None), values.pop("taskToken", None)
    if dry_run:
        return {"status": "succeeded", "result": {
            "dryRun": True, "executed": False, "operation": operation,
            "instanceId": instance["instanceId"], "document": instance["document"], **values,
        }}
    return execute_connector_operation(
        instance, operation, values, "write", timeout, task_id=task_id, task_token=task_token,
    )
