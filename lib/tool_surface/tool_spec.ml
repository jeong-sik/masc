(** Tool_spec — Unified tool specification with compile-time safety.

    See [tool_spec.mli] for documentation. *)

type handler_binding = Tool_dispatch.handler_binding =
  | Registered of Tool_dispatch.handler
  | Tag_dispatch

type t = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  module_tag : Tool_dispatch.module_tag;
  handler_binding : handler_binding;
  is_read_only : bool;
  mcp_context_required : bool;
  is_idempotent : bool;
  visibility : Tool_catalog.visibility;
  reason : string option;
  allow_direct_call_when_hidden : bool;
  title : string option;
}

(* ================================================================ *)
(* Builder                                                          *)
(* ================================================================ *)

let create
    ~name
    ~description
    ~module_tag
    ~input_schema
    ~handler_binding
    ?(is_read_only = false)
    ?(mcp_context_required = false)
    ?(is_idempotent = false)
    ?(visibility = Tool_catalog.Default)
    ?reason
    ?(allow_direct_call_when_hidden = false)
    ?title
    () =
  { name; description; module_tag; input_schema; handler_binding;
    is_read_only; mcp_context_required; is_idempotent;
    visibility;
    reason;
    allow_direct_call_when_hidden; title }

let of_catalog ~name ~description ~module_tag ~input_schema ~handler_binding =
  match
    Tool_catalog.execution_policy_of_metadata ~tool_name:name (Tool_catalog.metadata name)
  with
  | Error error -> invalid_arg (Tool_catalog.execution_policy_error_to_string error)
  | Ok (policy : Tool_catalog.execution_policy) ->
    create ~name ~description ~module_tag ~input_schema ~handler_binding
      ~is_read_only:policy.is_read_only ~is_idempotent:policy.is_idempotent
      ~mcp_context_required:policy.mcp_context_required ()

(* ================================================================ *)
(* Conversion                                                       *)
(* ================================================================ *)

let to_tool_schema (spec : t) : Masc_domain.tool_schema =
  { Masc_domain.name = spec.name;
    description = spec.description;
    input_schema = spec.input_schema }

(* ================================================================ *)
(* Registration                                                     *)
(* ================================================================ *)

let register (spec : t) =
  if String.equal spec.name "" then
    invalid_arg "Tool_spec.register: name must not be empty";
  let policy (authority : Tool_catalog.metadata) =
    { authority with
      visibility = spec.visibility;
      reason = spec.reason;
      allow_direct_call_when_hidden = spec.allow_direct_call_when_hidden;
      readonly = Some spec.is_read_only;
      mcp_context_required = Some spec.mcp_context_required;
      idempotent = Some spec.is_idempotent }
  in
  match Tool_dispatch.publish_spec ~schema:(to_tool_schema spec) ~tag:spec.module_tag
          ~binding:spec.handler_binding ~policy with
  | Ok () -> ()
  | Error detail -> invalid_arg detail

let register_all (specs : t list) =
  List.iter register specs
