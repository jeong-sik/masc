(** The native tools available to one official client. Only the adapter
    constructors and the execution value determine its default and whether
    it can run without built-ins. *)
type client

val codex : Runtime_execution.codex_app_server -> client
val claude_code : Runtime_execution.claude_code -> client
val acp : Runtime_execution.acp_client -> client
val label : client -> string

val supports_direct_mcp : Runtime_execution.t -> bool
(** Whether this adapter can give the client direct access to the profile's
    external MCP servers, outside the host approval hooks. *)

val check_candidate
  :  ?allow_fallback:bool
  -> base_path:string
  -> keeper_name:string
  -> required:Runtime_native_tools.posture option
  -> request:Runtime_account_access.request
  -> runtime_id:string
  -> Runtime_execution.t
  -> (unit, Agent_core.Error.t) result
(** Reject an incompatible client before binding the request owner. The
    candidate account must pass its own check before its tool floor can
    qualify as a reason to try another candidate. When [allow_fallback] is
    [true] (the default), a host workspace reports the required-tools failure;
    when [false] (sole or final callable candidate), it preserves the
    actionable [keeper.tools.native] account refusal. A known Keeper owner
    always has a typed account refusal. Neither case admits a replacement or
    authorizes a launch. *)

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
    declared MCP servers come from that same read. Where a patch has a person
    or a judge decide this Keeper's calls, or the patches cannot be read, the
    launch omits external servers the client could call directly. A
    program-defined posture
    opens no profile and never degrades. Failure to load a required profile
    is a configuration error. *)

val surface
  :  ?allow_fallback:bool
  -> keeper_name:string
  -> runtime_id:string
  -> declared:Runtime_native_tools.posture option
  -> Runtime_execution.t
  -> (Runtime_native_tools.posture option, Agent_core.Error.t) result
(** Project the same decision from the profile snapshot already used for
    the rest of the tool surface. Check each operator or host account before
    selecting a binding. A personal binding must still be assigned and
    needs its own live turn grant. Agent Core has no client-native surface.
    When [allow_fallback] is [false], a host workspace preserves the
    [keeper.tools.native] refusal instead of downgrading to a skip reason.
    Reading a projection never emits or re-arms turn notifications. *)

val can_try_another : Agent_core.Error.t -> bool
(** Only an incompatible client's floor and an account the walk has nothing to
    call with permit projection of an alternative. Any other account refusal,
    or an explicit request for native access, stops the search. *)

module For_testing : sig
  val admit_native_posture
    :  posture:Runtime_native_tools.posture
    -> approval_mode:Keeper_tool_approval_mode.mode
    -> none_supported:bool
    -> client_label:string
    -> (unit, string) result
end
