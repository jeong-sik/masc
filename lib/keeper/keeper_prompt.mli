(** Keeper_prompt — System prompts and Keeper instructions
    for keeper agents. AGENT_CORE-aligned: these functions define agent identity and
    text output. *)

val system_prompt_body : unit -> string
(** Resolve the shared [keeper] block once and render that snapshot with no
    variables. Raises [Invalid_argument] if it is empty or cannot render,
    under the same refusal contract as the Keeper fragment slots. Observing
    an empty body also warns once per process. *)

val escape_json_tags : string -> string
(** Escape a literal opening angle bracket in serialized JSON, so a value
    cannot close the surrounding tag and still round-trips through JSON. *)

val group_goal_references : string list -> string option
(** Group IDs for which this prompt gives no active row. [None] when
    empty. An operator's earlier template without [goal_ids] keeps its
    wording and the IDs follow as JSON, also in a standalone System. *)

val group_goal_row : key:string -> (string * string) list -> string
(** Render an active Goal through the same operator template as any other
    Goal. Quote it as a group reference, retaining any data fields the
    template omitted. *)

val build_keeper_system_prompt :
  instructions:string ->
  ?keeper_name:string ->
  ?workspace_root:string ->
  ?constitution:string ->
  ?group:Keeper_declared_instructions.group_context ->
  unit ->
  string
(** Repository identity and checkout freshness are obtained from the typed
    context projection rather than inferred from prompt prose.

    Block order: the shared [keeper] body in the system tags, the world's
    [keeper.worldview], the world's articles, the keeper's identity and
    workspace, then [instructions] in the role tags, then the instructions of
    [group] in the group tags. The first three are the same for every keeper
    in a world, so the shared prefix stays maximal.

    A standalone System carries the group's declared Goal IDs, guidance
    and check names when present. A turn supplies the group snapshot
    from {!Keeper_declared_instructions.for_turn}, because that turn's
    Active Goals observation carries the IDs. An empty group renders nothing.

    [constitution] is the world's own articles, already rendered
    ({!World_constitution_render.articles}); an empty one renders nothing at
    all. *)

val constitution_amendments_block : World_constitution_render.amendments -> string
(** The [Constitution_amendments] end-context block: the
    articles added since a System's [<norms>] were rendered, with their text,
    and the ids of the ones removed. Raises [Invalid_argument] when a slot is
    missing or cannot render, under the same contract as the System's slots. *)

val constitution_current_block : World_constitution_types.t list -> string
(** The complete current norms, including an empty set, independently of a
    System's basis. Isolated moves are not approved; their prior texts do not
    remain active through an older System. Same rendering failure contract. *)

val available_skills_block : rows:string list -> unread_sources:string list -> string
(** The [Available_skills] block: the Skills a Keeper sees, one line each, and
    when to read one. It says that it replaces every earlier list, because a
    resumed official client keeps those. [unread_sources] names the sources the
    turn did not read whole. Same rendering failure contract. *)

val no_available_skills_block : unread_sources:string list -> string
(** The [Available_skills] block of a Keeper that sees no Skill. *)

val unread_skill_settings_block : unit -> string
(** The [Available_skills] block of a turn whose [[skills]] settings could not
    be read. It does not say that no Skill is there. *)

val available_skills_by_search_block : unread_sources:string list -> string
(** The [Available_skills] block when Skills are found by search, not listed. *)
