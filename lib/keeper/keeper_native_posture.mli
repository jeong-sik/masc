(** The native tools available to one official client. Only the adapter
    constructors and the execution value determine its default and whether
    it can run without built-ins. *)
type client

val codex : Runtime_execution.codex_app_server -> client
val claude_code : Runtime_execution.claude_code -> client
val acp : Runtime_execution.acp_client -> client
val label : client -> string

val supports_none : Runtime_execution.t -> bool
(** Whether the execution kind closes its own built-ins, without assuming a measurement. *)

val allows_none : Runtime_native_tools.posture option -> bool
(** An unspecified declaration or an explicit [none] can use a closed client. *)

val workspace_requires_native_none : keeper_name:string -> bool
(** Whether the running process rules out a client's built-in read capability. *)

val profile_allows_native_none_fallback : base_path:string -> keeper_name:string -> bool
(** Missing or unreadable Keeper profiles never grant permission to skip the client. *)

val check_candidate
  :  base_path:string
  -> keeper_name:string
  -> required:Runtime_native_tools.posture option
  -> runtime_id:string
  -> Runtime_execution.t
  -> (unit, Agent_core.Error.t) result
(** Reject an incompatible client before dispatch. A host workspace reports
    the required-tools failure. A known Keeper owner has a typed account
    refusal. Neither case admits a replacement or authorizes a launch. *)

type t = private
  { posture : Runtime_native_tools.posture
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile option
  ; mcp_servers : Runtime_external_mcp_server.t list
  }

val resolve
  :  base_path:string
  -> keeper_name:string
  -> posture_source:Runtime_native_tools.posture_source
  -> client
  -> (t, Agent_core.Error.t) result
(** Resolve the Keeper declaration, approval mode, client capability and
    account boundary before a session claim. The working directory and
    declared MCP servers come from that same read. A program-defined posture
    opens no profile and never degrades. Failure to load a required profile
    is a configuration error. *)

val surface
  :  keeper_name:string
  -> declared:Runtime_native_tools.posture option
  -> Runtime_execution.t
  -> (Runtime_native_tools.posture option, Agent_core.Error.t) result
(** Project the same decision from the profile snapshot already used for
    the rest of the tool surface. Agent Core has no client-native surface. *)

module For_testing : sig
  val admit_native_posture
    :  posture:Runtime_native_tools.posture
    -> approval_mode:Keeper_tool_approval_mode.mode
    -> none_supported:bool
    -> client_label:string
    -> (unit, string) result
end
