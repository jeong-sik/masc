(** A patch walk gets only the tools its declaration names, each a closure
    over that declaration. A call does not go through [Tool_dispatch] or a Keeper's tool
    surface, so it raises no Patchbay [tool] event. It writes nothing under a
    Keeper's name: no [Keeper_tool_call_log] row, no approval row and no Gate
    audit receipt. A search returns the engine's results and does not open
    their pages, and a look hands the page to the model alone, so neither
    writes page text to the blob store. Each call goes to the caller's
    [record_tool_call]. *)

(** Why a call ran. *)
type authority =
  | Gate_allowed of Keeper_gate.authorization_source
      (** The host Keeper's Gate allows the call by itself. *)
  | Walk_declaration of Keeper_gate.deferred_reason
      (** The host Keeper's Gate would ask for approval. The walk's
          declaration, which an operator saved, stands for that approval
          (user decision 2026-12-16), so the call runs and nobody is asked. *)
  | Named_sites
      (** A look. The Gate is not asked, as it is not when a Keeper opens a
          page itself. The sites the walk's declaration names are what it may
          open ({!Keeper_patch_walk_look.look}). *)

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
  ; input : Yojson.Safe.t
      (** The arguments the model sent. Of the address it asked to look at, the
          query and the fragment are left out. *)
  ; decision : decision
  ; result : Tool_result.result
      (** What the model got back. Of a look, how it ended and the address,
          without anything of the page. *)
  ; sources : string list
      (** The hosts whose text the model got, as
          {!Tool_misc_web_fetch.source_host} reads them: the page a look
          showed, or the engine and the rows of a search. *)
  }

val call_to_yojson : at:float -> call -> Yojson.Safe.t
(** One line of a walk's call record: [at], [tool], [input], [decision] and
    [result]. [decision] says whether the Gate allowed the call, the walk's
    declaration stood for the approval the Gate asked for, the walk's sites
    decided, or the Gate could not answer. *)

type context =
  { workspace_base : string
      (** The workspace's base path, where the Gate reads its mode and
          rules. Never a Keeper's folder. *)
  ; host : string
      (** The walk's host operator Keeper. Its Gate answers, and its search
          account pays. *)
  ; keeper_always_allow : bool  (** The host Keeper's [always_allow]. *)
  ; sites : Url_host.t list  (** What the walk's looks may open. *)
  ; browse : string -> (Keeper_patch_walk_look.landing, Keeper_patch_walk_look.failure) result
      (** The browser of the run ({!Keeper_patch_walk_look.session}). *)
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
    definition under [config/tools]. That of a look also names the sites. *)

module For_testing : sig
  val handler :
    web_search:
      (tool_name:string
       -> start_time:Tool_timing.started
       -> Yojson.Safe.t
       -> Tool_result.result Tool_misc_web_fetch.prepared) ->
    context ->
    Patch_walk_laws.walk_tool ->
    Yojson.Safe.t ->
    Tool_result.result
  (** What a tool of {!tools} runs on a call, with [web_search] in place of
      the search engine. The Gate is the real one. *)
end
