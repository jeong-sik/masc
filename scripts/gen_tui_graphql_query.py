#!/usr/bin/env python3
"""Generate TUI GraphQL query OCaml modules from ATD read specifications.

Walks from [query_root] in each target in [DEFAULT_TARGETS], then in every
[lib/masc_tui/protocol/<folder>/<name>_graphql.atd] it finds (or a single
explicit [--atd/--mli/--ml/--operation-name] override) and writes the paired
[<name>_graphql_query.mli] and [<name>_graphql_query.ml] modules.

A new read gets its own folder under [lib/masc_tui/protocol/]
holding its ATD file, its two generated modules and a [dune] file with the two
atdgen rules (copy [presets_graphql/dune]). Nothing shared is edited, so two
reads added at the same time do not conflict. The operation name is
[Tui<Name>Query] and the description is the folder's name with spaces.

Related operations can share one ATD schema. A record [<name>_query_root]
adds an operation [Tui<Name>Query] in that same folder. Its variables, if
any, live in [<name>_query_variables]. The original [query_root] and its
[query_variables] belong only to the operation named by the ATD file.

A query that takes arguments declares a record [query_variables] in its ATD.
Each non-nullable field is a required GraphQL variable of the same JSON name
(int, string, float, bool, an enum, or a [string list] declared [[String!]!]),
and each [nullable] scalar or enum field is an optional GraphQL variable
(without [!]) that [get_path] accepts as an [option] and omits from the JSON
variables object when [None]. All variables are passed to the one field of
[query_root] as arguments of those names, and [get_path] takes each as a
labelled argument.

An enum variable is an ATD sum type of plain constructors declared with
<ocaml repr="classic">. Its GraphQL type is the ATD type name in PascalCase
(gate_connector_name_scope is GateConnectorNameScope), its labelled argument
has that ATD type from the read's [<name>_graphql_t] module, and the JSON
value is each constructor's <json name>.

Usage:
  python3 scripts/gen_tui_graphql_query.py          # regenerate all targets
  python3 scripts/gen_tui_graphql_query.py --check  # exit 1 on any drift
"""
from __future__ import annotations

import argparse
import dataclasses
import pathlib
import re
import sys
import urllib.parse

REPO_ROOT = pathlib.Path(__file__).resolve().parents[1]
ROOT_TYPE = "query_root"
# Optional record of query variables. Non-nullable fields become required
# GraphQL variables (!); [nullable] fields become optional GraphQL variables
# omitted from the variables JSON when [None]. Each is passed to the one field
# of [query_root] as an argument of the same JSON name.
VARIABLES_TYPE = "query_variables"
# ATD scalar -> (GraphQL scalar, Yojson constructor) for a query variable.
VARIABLE_SCALARS = {
    "int": ("Int", "Int"),
    "string": ("String", "String"),
    "float": ("Float", "Float"),
    "bool": ("Boolean", "Bool"),
}


@dataclasses.dataclass(frozen=True)
class Target:
    atd: pathlib.Path
    mli: pathlib.Path
    ml: pathlib.Path
    operation_name: str
    description: str
    prefix: str = ""


DEFAULT_TARGETS: tuple[Target, ...] = (
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/planning_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/planning_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/planning_graphql_query.ml",
        operation_name="TuiPlanningQuery",
        description="planning",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/verification_runs_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/verification_runs_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/verification_runs_graphql_query.ml",
        operation_name="TuiVerificationRunsQuery",
        description="verification runs",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/goal_verification_runs_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/goal_verification_runs_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/goal_verification_runs_graphql_query.ml",
        operation_name="TuiGoalVerificationRunsQuery",
        description="goal verification runs",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/mcp_clients_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/mcp_clients_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/mcp_clients_graphql_query.ml",
        operation_name="TuiMcpClientsQuery",
        description="MCP client roster",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approvals_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approvals_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approvals_graphql_query.ml",
        operation_name="TuiKeeperToolApprovalsQuery",
        description="Keeper tool approvals",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/keeper_late_approval_attempts_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/keeper_late_approval_attempts_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/keeper_late_approval_attempts_graphql_query.ml",
        operation_name="TuiKeeperLateApprovalAttemptsQuery",
        description="Keeper late approval attempts",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/harness_health_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/harness_health_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/harness_health_graphql_query.ml",
        operation_name="TuiHarnessHealthQuery",
        description="harness health",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/tasks_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/tasks_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/tasks_graphql_query.ml",
        operation_name="TuiTasksQuery",
        description="tasks",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/gate_tool_events_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/gate_tool_events_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/gate_tool_events_graphql_query.ml",
        operation_name="TuiGateToolEventsQuery",
        description="gate tool events",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/verification_rocq_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/verification_rocq_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/verification_rocq_graphql_query.ml",
        operation_name="TuiVerificationRocqQuery",
        description="Rocq verification",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/verification_summary_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/verification_summary_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/verification_summary_graphql_query.ml",
        operation_name="TuiVerificationSummaryQuery",
        description="verification summary",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/prompts_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/prompts_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/prompts_graphql_query.ml",
        operation_name="TuiPromptsQuery",
        description="prompts catalog",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/repository_pulls_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/repository_pulls_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/repository_pulls_graphql_query.ml",
        operation_name="TuiRepositoryPullsQuery",
        description="repository pull requests",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/published_artifact_checks_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/published_artifact_checks_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/published_artifact_checks_graphql_query.ml",
        operation_name="TuiPublishedArtifactChecksQuery",
        description="published artifact checks",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approval_modes_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approval_modes_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/keeper_tool_approval_modes_graphql_query.ml",
        operation_name="TuiKeeperToolApprovalModesQuery",
        description="Keeper tool approval modes",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/runtime_config_raw_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/runtime_config_raw_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/runtime_config_raw_graphql_query.ml",
        operation_name="TuiRuntimeConfigRawQuery",
        description="runtime configuration source",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/repositories_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/repositories_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/repositories_graphql_query.ml",
        operation_name="TuiRepositoriesQuery",
        description="repositories",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/setup_inventory_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/setup_inventory_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/setup_inventory_graphql_query.ml",
        operation_name="TuiSetupInventoryQuery",
        description="setupInventory",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/tui_preferences_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/tui_preferences_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/tui_preferences_graphql_query.ml",
        operation_name="TuiPreferencesQuery",
        description="tuiPreferences",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_ledger_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_ledger_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_ledger_graphql_query.ml",
        operation_name="TuiWorkspaceMemoryLedgerQuery",
        description="workspaceMemoryLedger",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_context_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_context_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/workspace_memory_context_graphql_query.ml",
        operation_name="TuiWorkspaceMemoryContextQuery",
        description="workspaceMemoryContext",
    ),
    Target(
        atd=REPO_ROOT / "lib/masc_tui/protocol/board_hearths_graphql.atd",
        mli=REPO_ROOT / "lib/masc_tui/protocol/board_hearths_graphql_query.mli",
        ml=REPO_ROOT / "lib/masc_tui/protocol/board_hearths_graphql_query.ml",
        operation_name="TuiBoardHearthsQuery",
        description="Board hearths",
    ),
)

DEFAULT_ATD = DEFAULT_TARGETS[0].atd
DEFAULT_MLI = DEFAULT_TARGETS[0].mli
DEFAULT_ML = DEFAULT_TARGETS[0].ml
OPERATION_NAME = DEFAULT_TARGETS[0].operation_name

SCALARS = frozenset({"string", "int", "float", "bool", "unit"})


@dataclasses.dataclass(frozen=True)
class Field:
    ocaml_name: str
    wire_name: str
    base_type: str
    # [nullable] or [option] in the ATD type.
    optional: bool = False
    # [list] in the ATD type.
    is_list: bool = False


@dataclasses.dataclass(frozen=True)
class Variant:
    ocaml_name: str
    wire_name: str
    payload_type: str | None


@dataclasses.dataclass(frozen=True)
class RecordDef:
    name: str
    fields: tuple[Field, ...]


@dataclasses.dataclass(frozen=True)
class SumDef:
    name: str
    variants: tuple[Variant, ...]

    @property
    def is_union(self) -> bool:
        has_payload = [v.payload_type is not None for v in self.variants]
        if any(has_payload) and not all(has_payload):
            raise ValueError(
                f"ATD sum type '{self.name}' mixes payload and enum variants; "
                "GraphQL distinguishes enum from union."
            )
        return any(has_payload)


def strip_atd_comments(source: str) -> str:
    """Remove possibly nested (* ... *) ATD comments, keeping string literals."""
    out: list[str] = []
    i = 0
    n = len(source)
    depth = 0
    in_string = False
    while i < n:
        if in_string:
            ch = source[i]
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                out.append(source[i + 1])
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue
        if depth == 0 and source[i] == '"':
            in_string = True
            out.append('"')
            i += 1
            continue
        if source[i : i + 2] == "(*":
            depth += 1
            i += 2
            continue
        if depth > 0 and source[i : i + 2] == "*)":
            depth -= 1
            i += 2
            continue
        if depth == 0:
            out.append(source[i])
        i += 1
    if depth != 0:
        raise ValueError("Unterminated (* ... *) comment in ATD file")
    return "".join(out)


JSON_NAME_RE = re.compile(r'<json\s+name="([^"]+)"\s*>')
ANNOT_RE = re.compile(r"<[^>]*>")
TYPE_HEAD_RE = re.compile(r"\btype\s+([a-z_][a-zA-Z0-9_]*)\s*=\s*([{\[])")


def extract_json_name(segment: str, default: str) -> str:
    m = JSON_NAME_RE.search(segment)
    return m.group(1) if m else default


def unwrap_base_type(raw_type: str) -> str:
    cleaned = ANNOT_RE.sub(" ", raw_type).strip()
    tokens = cleaned.split()
    while len(tokens) > 1 and tokens[-1] in {"list", "nullable", "option"}:
        tokens.pop()
    if len(tokens) != 1:
        raise ValueError(f"Unsupported ATD field type expression: {raw_type!r}")
    return tokens[0]


def parse_record_body(
    name: str, body: str, scalar_wraps: dict[str, str]
) -> RecordDef:
    fields: list[Field] = []
    for raw_entry in body.split(";"):
        entry = raw_entry.strip()
        if not entry:
            continue
        if entry.startswith("inherit "):
            raise ValueError(
                f"ATD record '{name}': 'inherit' is not supported by gen_tui_graphql_query.py"
            )
        if ":" not in entry:
            raise ValueError(f"ATD record '{name}': malformed field {entry!r}")
        lhs, rhs = entry.split(":", 1)
        lhs = lhs.strip().lstrip("?~")
        ocaml_name = ANNOT_RE.sub(" ", lhs).strip().split()[0]
        wire_name = extract_json_name(lhs, ocaml_name)
        base_type = unwrap_base_type(rhs)
        rhs_tokens = ANNOT_RE.sub(" ", rhs).split()
        optional = any(t in {"nullable", "option"} for t in rhs_tokens)
        is_list = "list" in rhs_tokens
        fields.append(
            Field(
                ocaml_name=ocaml_name,
                wire_name=wire_name,
                base_type=scalar_wraps.get(base_type, base_type),
                optional=optional,
                is_list=is_list,
            )
        )
    if not fields:
        raise ValueError(f"ATD record '{name}' has no fields")
    return RecordDef(name=name, fields=tuple(fields))


def parse_sum_body(name: str, body: str) -> SumDef:
    variants: list[Variant] = []
    for raw_arm in body.split("|"):
        arm = raw_arm.strip()
        if not arm:
            continue
        of_match = re.search(r"\bof\b", arm)
        if of_match:
            lhs = arm[: of_match.start()].strip()
            rhs = arm[of_match.end() :].strip()
            payload_type: str | None = unwrap_base_type(rhs)
        else:
            lhs = arm
            payload_type = None
        ocaml_name = ANNOT_RE.sub(" ", lhs).strip().split()[0]
        wire_name = extract_json_name(lhs, ocaml_name)
        variants.append(Variant(ocaml_name=ocaml_name, wire_name=wire_name, payload_type=payload_type))
    if not variants:
        raise ValueError(f"ATD sum type '{name}' has no variants")
    return SumDef(name=name, variants=tuple(variants))


def parse_atd(source: str) -> dict[str, RecordDef | SumDef]:
    text = strip_atd_comments(source)
    # JSON wraps can expose an OCaml scalar while validating the wire value.
    scalar_wraps = {
        name: scalar
        for name, scalar in re.findall(
            r'\btype\s+(\w+)\s*=\s*json\s+wrap\s*<ocaml\s+t="(\w+)"',
            text,
        )
        if scalar in SCALARS
    }
    defs: dict[str, RecordDef | SumDef] = {}
    pos = 0
    n = len(text)
    while pos < n:
        m = TYPE_HEAD_RE.search(text, pos)
        if not m:
            break
        name = m.group(1)
        opener = m.group(2)
        closer = "}" if opener == "{" else "]"
        start = m.end()
        depth = 1
        i = start
        in_string = False
        while i < n and depth > 0:
            ch = text[i]
            if in_string:
                if ch == "\\" and i + 1 < n:
                    i += 2
                    continue
                if ch == '"':
                    in_string = False
            else:
                if ch == '"':
                    in_string = True
                elif ch == opener:
                    depth += 1
                elif ch == closer:
                    depth -= 1
            i += 1
        if depth != 0:
            raise ValueError(f"Unterminated definition for type '{name}'")
        body = text[start : i - 1]
        if name in defs:
            raise ValueError(f"Duplicate ATD type '{name}'")
        defs[name] = (
            parse_record_body(name, body, scalar_wraps)
            if opener == "{"
            else parse_sum_body(name, body)
        )
        pos = i
    return defs


def render_selection(
    defs: dict[str, RecordDef | SumDef],
    type_name: str,
    indent: int,
    stack: tuple[str, ...],
    root_args: str = "",
) -> list[str]:
    if type_name in stack:
        raise ValueError(f"Cyclic ATD type reference: {' -> '.join(stack + (type_name,))}")
    tdef = defs.get(type_name)
    if tdef is None:
        raise ValueError(f"Unknown ATD type '{type_name}'")
    pad = "  " * indent
    lines: list[str] = []
    next_stack = stack + (type_name,)
    if isinstance(tdef, RecordDef):
        for field in tdef.fields:
            if field.base_type in SCALARS:
                lines.append(f"{pad}{field.wire_name}")
            else:
                child = defs.get(field.base_type)
                if child is None:
                    raise ValueError(
                        f"Unknown ATD type '{field.base_type}' on field '{type_name}.{field.ocaml_name}'"
                    )
                if isinstance(child, SumDef) and not child.is_union:
                    lines.append(f"{pad}{field.wire_name}")
                else:
                    args = root_args if not stack else ""
                    lines.append(f"{pad}{field.wire_name}{args} {{")
                    lines.extend(render_selection(defs, field.base_type, indent + 1, next_stack))
                    lines.append(f"{pad}}}")
    else:
        if not tdef.is_union:
            raise ValueError(f"Cannot render selection set for enum '{type_name}'")
        lines.append(f"{pad}__typename")
        for variant in tdef.variants:
            assert variant.payload_type is not None
            lines.append(f"{pad}... on {variant.wire_name} {{")
            lines.extend(render_selection(defs, variant.payload_type, indent + 1, next_stack))
            lines.append(f"{pad}}}")
    return lines


def compact_graphql(query: str) -> str:
    collapsed = re.sub(r"\s+", " ", query).strip()
    return re.sub(r"\s*([{}():,])\s*", r"\1", collapsed)


def ocaml_string_literal(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
    )
    return f'"{escaped}"'


def pascal_case(snake: str) -> str:
    return "".join(word.capitalize() for word in snake.split("_"))


def enum_variable(
    defs: dict[str, RecordDef | SumDef], variable: Field
) -> SumDef | None:
    """The enum a variable ranges over, or None for a scalar variable."""
    definition = defs.get(variable.base_type)
    if isinstance(definition, SumDef) and not definition.is_union:
        return definition
    return None


def variable_graphql_type(
    defs: dict[str, RecordDef | SumDef], variable: Field
) -> str:
    if enum_variable(defs, variable) is not None:
        return pascal_case(variable.base_type)
    scalar = VARIABLE_SCALARS[variable.base_type][0]
    return f"[{scalar}!]" if variable.is_list else scalar


def parse_variables(
    defs: dict[str, RecordDef | SumDef], atd_path: pathlib.Path, prefix: str
) -> tuple[Field, ...]:
    """Fields of [query_variables], or () when the query has no variables."""
    variables_type = prefix + VARIABLES_TYPE
    root_type = prefix + ROOT_TYPE
    record = defs.get(variables_type)
    if record is None:
        return ()
    if not isinstance(record, RecordDef):
        raise ValueError(f"{atd_path}: '{variables_type}' must be a record")
    root = defs[root_type]
    assert isinstance(root, RecordDef)
    if len(root.fields) != 1:
        raise ValueError(
            f"{atd_path}: '{variables_type}' are the arguments of one root field, "
            f"but '{root_type}' has {len(root.fields)}"
        )
    for field in record.fields:
        if field.is_list and field.optional:
            raise ValueError(
                f"{atd_path}: '{variables_type}.{field.ocaml_name}' is a nullable list; "
                "nullable list variables are not supported"
            )
        if field.is_list and field.base_type != "string":
            raise ValueError(
                f"{atd_path}: '{variables_type}.{field.ocaml_name}' is a list of "
                f"'{field.base_type}'; only 'string list' is supported"
            )
        if (
            field.base_type not in VARIABLE_SCALARS
            and enum_variable(defs, field) is None
        ):
            raise ValueError(
                f"{atd_path}: '{variables_type}.{field.ocaml_name}' has type "
                f"'{field.base_type}'; expected one of {sorted(VARIABLE_SCALARS)} "
                "or an ATD enum of plain constructors"
            )
    return record.fields


def get_path_declarations(
    variables: tuple[Field, ...],
    defs: dict[str, RecordDef | SumDef],
    types_module: str,
) -> tuple[str, str]:
    """(mli signature, ml parameters) of [get_path]."""
    if not variables:
        return "string", ""
    labels: list[str] = []
    for v in variables:
        if enum_variable(defs, v) is not None:
            base = f"{types_module}.{v.base_type}"
        elif v.is_list:
            base = f"{v.base_type} list"
        else:
            base = v.base_type
        typ = f"{base} option" if v.optional else base
        labels.append(f"{v.ocaml_name}:{typ}")
    params = " ".join(f"~{v.ocaml_name}" for v in variables)
    return " -> ".join(labels) + " -> string", f" {params}"


def variable_entry(
    variable: Field, defs: dict[str, RecordDef | SumDef], types_module: str
) -> str:
    wire = ocaml_string_literal(variable.wire_name)
    enum = enum_variable(defs, variable)
    if enum is None and variable.is_list:
        return (
            f"          ({wire},\n"
            f"           `List\n"
            f"             (List.map\n"
            f"                (fun item -> `{VARIABLE_SCALARS[variable.base_type][1]} item)\n"
            f"                {variable.ocaml_name}));"
        )
    if enum is None:
        return f"          ({wire}, `{VARIABLE_SCALARS[variable.base_type][1]} {variable.ocaml_name});"
    arms = "\n".join(
        f"             | {types_module}.{arm.ocaml_name} -> `String {ocaml_string_literal(arm.wire_name)}"
        for arm in enum.variants
    )
    return (
        f"          ({wire},\n"
        f"           (match {variable.ocaml_name} with\n"
        f"{arms}));"
    )


def optional_aware_variable_entry(
    variable: Field, defs: dict[str, RecordDef | SumDef], types_module: str
) -> str:
    wire = ocaml_string_literal(variable.wire_name)
    enum = enum_variable(defs, variable)
    if variable.optional:
        if enum is None:
            ctor = VARIABLE_SCALARS[variable.base_type][1]
            return (
                f"          Option.map\n"
                f"            (fun value -> ({wire}, `{ctor} value))\n"
                f"            {variable.ocaml_name};"
            )
        arms = "\n".join(
            f"                   | {types_module}.{arm.ocaml_name} -> `String {ocaml_string_literal(arm.wire_name)}"
            for arm in enum.variants
        )
        return (
            f"          Option.map\n"
            f"            (fun value ->\n"
            f"               ({wire},\n"
            f"                (match value with\n"
            f"{arms})))\n"
            f"            {variable.ocaml_name};"
        )
    if enum is None and variable.is_list:
        return (
            f"          Some\n"
            f"            ({wire},\n"
            f"             `List\n"
            f"               (List.map\n"
            f"                  (fun item -> `{VARIABLE_SCALARS[variable.base_type][1]} item)\n"
            f"                  {variable.ocaml_name}));"
        )
    if enum is None:
        return f"          Some ({wire}, `{VARIABLE_SCALARS[variable.base_type][1]} {variable.ocaml_name});"
    arms = "\n".join(
        f"               | {types_module}.{arm.ocaml_name} -> `String {ocaml_string_literal(arm.wire_name)}"
        for arm in enum.variants
    )
    return (
        f"          Some\n"
        f"            ({wire},\n"
        f"             (match {variable.ocaml_name} with\n"
        f"{arms}));"
    )


def get_path_body(
    prefix: str,
    variables: tuple[Field, ...],
    defs: dict[str, RecordDef | SumDef],
    types_module: str,
) -> str:
    if not variables:
        return f"  {ocaml_string_literal(prefix)}\n"
    if any(v.optional for v in variables):
        entries = "\n".join(
            optional_aware_variable_entry(v, defs, types_module) for v in variables
        )
        return (
            "  let variables =\n"
            "    Yojson.Safe.to_string\n"
            "      (`Assoc\n"
            "         (List.filter_map Fun.id\n"
            "            [\n"
            f"{entries}\n"
            "            ]))\n"
            "  in\n"
            f"  {ocaml_string_literal(prefix + '&variables=')} ^ Wire_common.percent_encode variables\n"
        )
    entries = "\n".join(variable_entry(v, defs, types_module) for v in variables)
    return (
        "  let variables =\n"
        "    Yojson.Safe.to_string\n"
        "      (`Assoc\n"
        "         [\n"
        f"{entries}\n"
        "         ])\n"
        "  in\n"
        f"  {ocaml_string_literal(prefix + '&variables=')} ^ Wire_common.percent_encode variables\n"
    )


def generate_modules(
    target: Target, defs: dict[str, RecordDef | SumDef]
) -> tuple[str, str]:
    atd_path = target.atd
    operation_name = target.operation_name
    description = target.description
    prefix = target.prefix
    root_type = prefix + ROOT_TYPE
    if not isinstance(defs.get(root_type), RecordDef):
        raise ValueError(f"Expected record type '{root_type}' in {atd_path}")
    variables = parse_variables(defs, atd_path, prefix)
    root_args = (
        "(" + ", ".join(f"{v.wire_name}: ${v.wire_name}" for v in variables) + ")"
        if variables
        else ""
    )
    var_decls = (
        "("
        + ", ".join(
            f"${v.wire_name}: {variable_graphql_type(defs, v)}{'' if v.optional else '!'}"
            for v in variables
        )
        + ")"
        if variables
        else ""
    )
    body_lines = render_selection(
        defs, root_type, indent=1, stack=(), root_args=root_args
    )
    query = f"query {operation_name}{var_decls} {{\n" + "\n".join(body_lines) + "\n}\n"
    if root_args and root_args not in query:
        raise ValueError(
            f"{atd_path}: the '{root_type}' field must be an object or union to take arguments"
        )
    compact = compact_graphql(query)
    get_prefix = "/graphql?query=" + urllib.parse.quote(compact, safe="")
    # atdgen names the module after the file: connector_names_graphql_t.ml is
    # Connector_names_graphql_t.
    types_module = atd_path.stem[:1].upper() + atd_path.stem[1:] + "_t"
    get_path_type, get_path_params = get_path_declarations(
        variables, defs, types_module
    )

    try:
        rel_atd = atd_path.resolve().relative_to(REPO_ROOT.resolve()).as_posix()
    except ValueError:
        rel_atd = atd_path.as_posix()

    header = (
        "(* Generated by scripts/gen_tui_graphql_query.py from\n"
        f"   {rel_atd} — do not edit by hand.\n"
        "   Regenerate with: python3 scripts/gen_tui_graphql_query.py *)\n\n"
    )
    mli = (
        header
        + "val operation_name : string\n"
        + f"(** GraphQL operation name for TUI {description} reads. *)\n\n"
        + "val query : string\n"
        + f"(** Formatted GraphQL query derived from [{atd_path.name}]. *)\n\n"
        + "val compact_query : string\n"
        + "(** Single-line whitespace-compacted query used on [GET /graphql]. *)\n\n"
        + f"val get_path : {get_path_type}\n"
        + "(** Percent-encoded [GET /graphql?query=...] path for ETag/304 revalidation"
        + (
            ";\n    the labelled arguments are the query variables. *)\n"
            if variables
            else ". *)\n"
        )
    )
    ml = (
        header
        + f"let operation_name = {ocaml_string_literal(operation_name)}\n\n"
        + f"let query =\n  {ocaml_string_literal(query)}\n\n"
        + f"let compact_query =\n  {ocaml_string_literal(compact)}\n\n"
        + f"let get_path{get_path_params} =\n{get_path_body(get_prefix, variables, defs, types_module)}"
    )
    return mli, ml


PROTOCOL_DIR = REPO_ROOT / "lib/masc_tui/protocol"
ATD_SUFFIX = "_graphql.atd"


def operation_target(atd: pathlib.Path, prefix: str = "") -> Target:
    name = prefix.removesuffix("_") if prefix else atd.name.removesuffix(ATD_SUFFIX)
    if not name:
        raise ValueError(f"{atd}: empty operation name")
    return Target(
        atd=atd,
        mli=atd.with_name(f"{name}_graphql_query.mli"),
        ml=atd.with_name(f"{name}_graphql_query.ml"),
        operation_name="Tui" + "".join(w.capitalize() for w in name.split("_")) + "Query",
        description=name.replace("_", " "),
        prefix=prefix,
    )


def render_targets(
    primary: tuple[Target, ...], *, include_named: bool
) -> list[tuple[Target, str, str]]:
    """Resolve each schema once. Validate all operation names before writing."""
    result: list[tuple[Target, str, str]] = []
    owners: dict[str, pathlib.Path] = {}
    for first in primary:
        defs = parse_atd(first.atd.read_text(encoding="utf-8"))
        targets = [first]
        if include_named:
            for key in defs:
                if key.endswith("_" + ROOT_TYPE):
                    targets.append(operation_target(first.atd, key.removesuffix(ROOT_TYPE)))
        for target in targets:
            previous = owners.get(target.operation_name)
            if previous is not None:
                raise ValueError(
                    f"Duplicate operation {target.operation_name} in {previous} and {target.atd}"
                )
            owners[target.operation_name] = target.atd
            mli, ml = generate_modules(target, defs)
            result.append((target, mli, ml))
    return result


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--atd", type=pathlib.Path, default=None)
    parser.add_argument("--mli", type=pathlib.Path, default=None)
    parser.add_argument("--ml", type=pathlib.Path, default=None)
    parser.add_argument("--operation-name", type=str, default=None)
    parser.add_argument("--description", type=str, default=None)
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify committed .mli/.ml match ATD specifications without writing.",
    )
    args = parser.parse_args(argv)

    explicit_flags = [args.atd, args.mli, args.ml, args.operation_name, args.description]
    explicit = any(flag is not None for flag in explicit_flags)
    if explicit:
        targets: tuple[Target, ...] = (
            Target(
                atd=args.atd or DEFAULT_ATD,
                mli=args.mli or DEFAULT_MLI,
                ml=args.ml or DEFAULT_ML,
                operation_name=args.operation_name or OPERATION_NAME,
                description=args.description or "planning",
            ),
        )
    else:
        paths = sorted(PROTOCOL_DIR.glob(f"*/*{ATD_SUFFIX}"))
        targets = (*DEFAULT_TARGETS, *(operation_target(path) for path in paths))

    rendered = render_targets(targets, include_named=not explicit)
    mismatches: list[str] = []
    for target, mli, ml in rendered:
        for path, expected in ((target.mli, mli), (target.ml, ml)):
            if args.check:
                if not path.exists() or path.read_text(encoding="utf-8") != expected:
                    mismatches.append(str(path))
            else:
                path.write_text(expected, encoding="utf-8")
    if mismatches:
        print(
            "TUI GraphQL query artifacts are out of date: " + ", ".join(mismatches),
            file=sys.stderr,
        )
        print("Run: python3 scripts/gen_tui_graphql_query.py", file=sys.stderr)
        return 1
    for target, _, _ in rendered:
        if args.check:
            print(f"OK: {target.mli.name} and {target.ml.name} match {target.atd.name}")
        else:
            print(f"Wrote {target.mli.name} and {target.ml.name} from {target.atd.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
