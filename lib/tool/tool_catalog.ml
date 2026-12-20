(** Tool_catalog — Visibility metadata for MCP tools.

    Central registry for tool access control:
    - Visibility: Default (public) vs Hidden (internal-only)
    - Implementation status: every registered tool is Real
    - Surface: Canonical per-surface tool name membership SSOT

    Sub-module:
    - Tool_catalog_surfaces: surface type and canonical tool lists

    @since 2.188.0 — Decomposed from monolithic tool_catalog.ml *)

include Tool_catalog_entries

type execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent
[@@deriving enumerate]

let execution_policy_axes = all_of_execution_policy_axis

let declared (metadata : metadata) = function
  | Read_only -> metadata.readonly
  | Mcp_context_required -> metadata.mcp_context_required
  | Idempotent -> metadata.idempotent

type execution_policy = {
  is_read_only : bool;
  is_idempotent : bool;
  mcp_context_required : bool;
}

type execution_policy_error =
  | Missing_execution_policy of
      { tool_name : string
      ; missing_axes : execution_policy_axis list
      }

let execution_policy_axis_to_string = function
  | Read_only -> "readonly"
  | Idempotent -> "idempotent"
  | Mcp_context_required -> "mcp_context_required"
;;

let execution_policy_error_to_string = function
  | Missing_execution_policy { tool_name; missing_axes } ->
    Printf.sprintf
      "tool %s is missing required execution policy metadata: %s"
      tool_name
      (missing_axes
       |> List.map execution_policy_axis_to_string
       |> String.concat ", ")
;;

let execution_policy_of_metadata ~tool_name (metadata : metadata) =
  match declared metadata Read_only, declared metadata Idempotent,
        declared metadata Mcp_context_required with
  | Some is_read_only, Some is_idempotent, Some mcp_context_required ->
    Ok { is_read_only; is_idempotent; mcp_context_required }
  | None, _, _ | Some _, None, _ | Some _, Some _, None ->
    let missing_axes =
      List.filter (fun axis -> Option.is_none (declared metadata axis)) execution_policy_axes
    in
    Error (Missing_execution_policy { tool_name; missing_axes })
;;

module Snapshot = Tool_dispatch.Snapshot
let known_names () = Snapshot.catalog_names (Snapshot.current ())
let registered_metadata name = Snapshot.metadata (Snapshot.current ()) name
module For_testing = Tool_dispatch.For_testing

(* ================================================================ *)
(* Public MCP surface — delegates to Tool_catalog_surfaces (SSOT)   *)
(* ================================================================ *)

module String_set = Set_util.StringSet

let public_mcp_set : String_set.t =
  String_set.of_list Tool_catalog_surfaces.public_mcp_surface_tools

let is_public_mcp name = String_set.mem name public_mcp_set

(* ================================================================ *)
(* Metadata lookup                                                  *)
(* ================================================================ *)

let metadata_at snapshot name =
  match Snapshot.metadata snapshot name with
  | Some meta -> meta
  | None ->
    (* An unclassified tool is never granted a worker-capable permission. The
       catalog has no evidence for a narrower policy, so the typed fallback
       is operator-only and registration/authentication still require an
       explicit catalog entry. *)
    let fail_closed = default_metadata ~required_permission:Masc_domain.CanAdmin in
    if is_public_mcp name
    then fail_closed
    else
      (* External MCP discovery remains an explicit public-surface contract.
         It must not be reused as Keeper authorization or model visibility. *)
      { fail_closed with
        visibility = Hidden
      ; allow_direct_call_when_hidden = true
      ; reason = Some "Not on the external MCP discovery surface."
      }

let metadata name = metadata_at (Snapshot.current ()) name
let visible_at snapshot name = (metadata_at snapshot name).visibility = Default

let is_visible ?(include_hidden = false) name =
  include_hidden || visible_at (Snapshot.current ()) name

let visibility_to_string = function
  | Default -> "default"
  | Hidden -> "hidden"

(* ================================================================ *)
(* JSON metadata helpers                                            *)
(* ================================================================ *)

let implementation_fields =
  [ ("lifecycle", `String "active"); ("implementationStatus", `String "real") ]

let access_fields meta =
  (* Keeper model visibility is descriptor-owned and independent of catalog
     visibility and external MCP surface membership. *)
  let fields =
    [ ("visibility", `String (visibility_to_string meta.visibility))
    ; ( "requiredPermission"
      , `String (Masc_domain.permission_to_string meta.required_permission) )
    ]
  in
  let fields =
    match meta.reason with
    | Some reason -> ("reason", `String reason) :: fields
    | None -> fields
  in
  match meta.mcp_context_required with
  | Some value -> ("mcpContextRequired", `Bool value) :: fields
  | None -> fields

let metadata_to_fields name = access_fields (metadata name) @ implementation_fields

let direct_call_allowed_of_metadata (meta : metadata) =
  match meta.visibility with
  | Default -> true
  | Hidden -> meta.allow_direct_call_when_hidden

(* The fallback in [metadata] is a fail-closed policy, not a fact about the
   tool. An inventory row for a name the catalog does not register reports no
   permission, visibility, reason or direct-call answer. *)
let inventory_metadata_to_fields snapshot name =
  match Snapshot.metadata snapshot name with
  | Some meta ->
    ("direct_call_allowed", `Bool (direct_call_allowed_of_metadata meta))
    :: (access_fields meta @ implementation_fields)
  | None -> implementation_fields

let allow_direct_call name = direct_call_allowed_of_metadata (metadata name)
