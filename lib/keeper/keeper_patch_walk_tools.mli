(** The tools of one patch walk (RFC a-patch-cable-runs-a-named-keeper-walk
    §3.3): closures over the walk's declaration, handed to the run as its
    only tools. A call does not go through [Tool_dispatch] or a Keeper's tool
    surface, so it raises no Patchbay [tool] event. It writes nothing under a
    Keeper's name: no [Keeper_tool_call_log] row, no approval row and no Gate
    audit receipt. A search returns the engine's results and does not open
    their pages, so it writes no page text to the blob store either. Each call
    goes to the caller's [record_tool_call]. *)

(** Why a call ran. *)
type authority =
  | Gate_allowed of Keeper_gate.authorization_source
      (** The host Keeper's Gate allows the call by itself. *)
  | Walk_declaration of Keeper_gate.deferred_reason
      (** The host Keeper's Gate would ask for approval. The walk's
          declaration, which an operator saved, stands for that approval
          (user decision 2026-12-16), so the call runs and nobody is asked. *)

(** What the walk does with one call. *)
type decision =
  | Run of authority
  | Refuse of Keeper_gate.unavailable_reason
      (** The Gate could not answer. This call fails before any effect, and
          the walk goes on. *)

val decide : Keeper_gate.standing -> decision
(** The closed decision over the Gate's answer:
    [Would_allow] runs as [Gate_allowed], every [Would_ask] runs as
    [Walk_declaration], every [Would_be_unavailable] is refused. *)

(** One call the walk made. *)
type call =
  { tool : Patch_walk_laws.walk_tool
  ; input : Yojson.Safe.t  (** The arguments the model sent. *)
  ; decision : decision
  ; result : Tool_result.result  (** What the model got back. *)
  }

val call_to_yojson : at:float -> call -> Yojson.Safe.t
(** One line of a walk's call record: [at], [tool], [input], [decision] and
    [result]. [decision] says whether the Gate allowed the call, the walk's
    declaration stood for the approval the Gate asked for, or the Gate could
    not answer. *)

type context =
  { workspace_base : string
      (** The workspace's base path, where the Gate reads its mode and
          rules. Never a Keeper's folder. *)
  ; host : string
      (** The walk's host operator Keeper. Its Gate answers, and its search
          account pays. *)
  ; keeper_always_allow : bool  (** The host Keeper's [always_allow]. *)
  ; record_tool_call : call -> unit
      (** Called once per call, after the call, with what the model got. *)
  }

val tools :
  context ->
  Patch_walk_laws.walk_tool list ->
  (Agent_core.Tool.t list, Tool_bridge.schema_error) result
(** One tool for each tool of {!Patch_walk_laws.run_tools} over the declared
    list, in that order and no other. A tool is named by
    {!Patchbay_walks.walk_tool_name}, and described by the walk's own
    definition under [config/tools]. *)

module For_testing : sig
  val tools :
    web_search:
      (tool_name:string -> start_time:Tool_timing.started -> Yojson.Safe.t -> Tool_result.result) ->
    context ->
    Patch_walk_laws.walk_tool list ->
    (Agent_core.Tool.t list, Tool_bridge.schema_error) result

  val handler :
    web_search:
      (tool_name:string -> start_time:Tool_timing.started -> Yojson.Safe.t -> Tool_result.result) ->
    context ->
    Patch_walk_laws.walk_tool ->
    Yojson.Safe.t ->
    Tool_result.result
  (** What a tool of {!tools} runs on a call, with [web_search] in place of
      the search engine. The Gate is the real one. *)
end
