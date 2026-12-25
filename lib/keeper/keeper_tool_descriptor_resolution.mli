(** Shared descriptor lookup for tool names observed at runtime.

    This module is the projection boundary from model/MCP/internal tool strings
    back to [Keeper_tool_descriptor]. Keep receipt and tool-call evidence lookup
    here so descriptor route evidence does not grow parallel name-resolution
    rules. *)

val descriptor_for_tool_name : string -> Keeper_tool_descriptor.t option

val public_names_for_internal : string -> string list

val public_name_for_internal : string -> string option

val public_names_for_allowed_internal_names : string list -> string list

val capability_has : Tool_capability.kind -> string -> bool
(** Consult the descriptor and its internal tool in one catalog publication. *)

val requires_mcp_session : selected:Tool_dispatch.Snapshot.t -> string -> bool
(** A Keeper cannot use a session-bound route. Both a requirement on the
    selected route and a new requirement before execution are binding. *)

val prepare_model_input_for_descriptor :
  tool_name:string ->
  Keeper_tool_descriptor.t ->
  input:Yojson.Safe.t ->
  (Yojson.Safe.t, Tool_result.result) result

val validated_descriptor_and_input_for_tool_call :
  tool_name:string ->
  input:Yojson.Safe.t ->
  ((Keeper_tool_descriptor.t * Yojson.Safe.t), Tool_result.result) result option
(** [Some] only for a name the model is offered
    ([Keeper_tool_descriptor.keeper_model_names]), matched after
    [Tool_transport_prefix.strip]: [input] is checked once and translated to
    the handler shape. It asks about a call and runs none, so the check is not
    counted or logged, and it may run on a worker. [None] for a name only registered for a descriptor (an
    internal name behind a public one, an operator-only name, a transport
    alias, or a name of a descriptor whose model schema has errors) and for a
    name with no descriptor. *)

val readonly_for_tool_call : tool_name:string -> input:Yojson.Safe.t -> bool option

type runtime_decision_outcome =
  | Route_hit of { internal : string }
  | Already_internal of { canonical : string }
  | Miss
(** Typed runtime tool-name resolution over the descriptor-owned routes. *)

val runtime_decision : string -> runtime_decision_outcome
(** Resolve a runtime or model tool name without telemetry side effects. *)

val canonical_tool_name : string -> string
(** Pure canonical internal-name projection. Unknown names are unchanged. *)

