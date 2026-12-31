(** The walks a patch declares in [[[walks]]] and the save check that runs
    the Rocq-extracted {!Patch_walk_laws.check_with} on them.

    A cable into a walk's [in.run] runs it ({!Patchbay_engine.step_trigger}
    gives the effect, the walk host runs it). *)

type walk = {
  id : Patchbay_first_class.slug;
      (** A [walk:<id>] address resolves only in the patch that declares
          it. Two walks of one id in one patch are refused at save by the
          law's [Duplicate_walk]. *)
  keeper : string;
      (** The Operator Keeper whose persona and runtime the walk borrows,
          held to the rule a [keeper:<name>] address takes. *)
  tools : Patch_walk_laws.walk_tool list;  (** In the order declared, each once. *)
  memory : Patch_walk_laws.memory_mode;
      (** [memory = "digest"] gives the walk a summary of its host's
          remembered facts. A walk without the key has none. *)
  review : Patchbay_first_class.slug option;
      (** The walk of the same patch that reviews this walk's answers
          if present. A walk without the key names none. The law refuses a
          reviewer the patch does not declare ([Review_missing]), and holds
          the reviewer to [Reviewer_has_review], [Reviewer_sends_outside]
          and [Reviewer_wired]. *)
  sites : Url_host.t list;
      (** The hosts [browser_look] may open, in the order declared, each
          once. The law refuses a walk that holds the tool and names none
          ([Sites_missing]). *)
  runtime : string option;
      (** The model order the walk runs on, by the name a Keeper is assigned
          one. A walk without the key runs on its host's. *)
  instructions : string;
}

val walk_tool_name : Patch_walk_laws.walk_tool -> string
(** The name a [tools] entry gives the tool: [Patch_walk_names.walk_tool_name],
    the name the walk store writes too. *)

val walk_tool_of_name : string -> Patch_walk_laws.walk_tool option
(** [Patch_walk_names.walk_tool_of_name]: the tool {!walk_tool_name} gives
    this name; [None] for every other name. *)

val memory_name : Patch_walk_laws.memory_mode -> string
(** The value the [memory] key takes for this mode: ["none"] or
    ["digest"]. *)

val all_tool_names : string list
(** Every name a [tools] entry may hold: {!walk_tool_name} of each tool the
    laws list. *)

val site_tool_names : string list
(** Those of {!all_tool_names} that open only the [sites] of their walk, and so
    need at least one ({!Patch_walk_laws.opens_sites}). *)

val all_memory_names : string list
(** Every value the [memory] key may take: {!memory_name} of each mode. *)

(** Why one [[[walks]]] table was refused. *)
type parse_error =
  | Unknown_key of string
      (** Not [id], [keeper], [tools], [memory], [review], [sites],
          [runtime] or [instructions]. *)
  | Duplicate_key of string
  | Missing_id
  | Missing_keeper
  | Not_a_string of { key : string; got : string }
      (** [key] is [tools[<i>]] for an entry of [tools]. [got] is the kind of
          TOML value found. *)
  | Not_a_string_array of { key : string; got : string }
  | Invalid_id of string  (** {!Patchbay_first_class.validate_slug}'s reason. *)
  | Invalid_keeper of string
      (** {!Patchbay_first_class.validate_keeper_name}'s reason. *)
  | Unknown_tool of string  (** A name {!walk_tool_of_name} does not know. *)
  | Duplicate_tool of string
  | Unknown_memory of string  (** Not ["none"] or ["digest"]. *)
  | Invalid_review of string
      (** {!Patchbay_first_class.validate_slug}'s reason. *)
  | Invalid_site of string  (** {!Url_host.of_name}'s reason. *)
  | Duplicate_site of string
  | Empty_runtime

val parse_error_to_string : parse_error -> string

val parse_walk : (string * Otoml.t) list -> (walk, parse_error) result
(** One [[[walks]]] table, from the key-value pairs of the table. [id] and
    [keeper] are required; [tools] defaults to none, [memory] to ["none"],
    [review] to no reviewer, [sites] to none, [runtime] to the host's own and
    [instructions] to the empty string. *)

val to_toml : quote:(string -> string) -> walk -> string
(** One [[[walks]]] table, led by a blank line: every key but [review],
    [sites] and [runtime], which are written only for a walk that has them. [quote] makes a
    TOML basic string of its argument. {!parse_walk} reads the table back to
    the same walk. *)

val declaration_hash : walk -> string
(** The sha256 of every key of the declaration, with [tools] in the order a
    run offers them ({!Patch_walk_laws.run_tools}). A walk's receipt keeps it
    ({!Patch_walk_key.policy}), so two declarations that run differently never
    share one. The reviewer is named by its id: what the reviewer itself
    declares is not in this hash. A receipt keeps the reviewer's own hash
    beside this one ({!Patch_walk_key.policy}). *)

(** Who reviews a walk's answers, or the answers a cable from
    [out.connector_answer] carries. *)
type reviewer =
  | Not_reviewed  (** No reviewer is named. *)
  | Reviewed_by of walk
      (** The walk [review] names, as the same patch declares it. *)

val reviewer : walk list -> walk -> (reviewer, Patchbay_first_class.slug) result
(** The reviewer of [walk] among [walks], the walks of its patch. [Error id]
    when [walk] names a reviewer [walks] does not declare: the laws refuse
    such a patch when it is saved or read ([Review_missing]), so a caller
    holding one runs nothing for it. *)

val reviewer_named :
  walk list ->
  Patchbay_first_class.slug option ->
  (reviewer, Patchbay_first_class.slug) result
(** {!reviewer} for a [review] line read apart from a walk: the one of a cable
    from [out.connector_answer] ({!Patchbay_first_class.connector_review}). The laws
    refuse a cable that names a walk its patch does not declare
    ([Unknown_walk]). *)

(** A Keeper as the law names one: the Keeper connector users write to, or the
    Keeper a walk borrows. Two are the same when [connector_keeper] is: one Keeper's
    guests are the same guests in every patch. [patch_id] is the patch whose
    cable or walk names the Keeper, for {!refused_patch}. *)
type connector_keeper = { connector_keeper : string; patch_id : string }

type law_walk = string * Patchbay_first_class.slug
(** A walk as the law names it: the id of the patch that declares it, and its
    id there. *)

val equal_law_walk : law_walk -> law_walk -> bool

type refusal = (law_walk, connector_keeper) Patch_walk_laws.refusal

val law_cable :
  patch_id:string ->
  walks:walk list ->
  Patchbay_signal.cable ->
  (law_walk, connector_keeper) Patch_walk_laws.cable
(** A cable of the patch [patch_id], whose walks are [walks], as the law
    reads it.
    - From [walk:<w>.out.answered], [out.blocked] or [out.failed]:
      [From_walk ((patch_id, w), _)]. From [keeper:<k>.out.connector_message]:
      [From_connector_message k]. From [keeper:<k>.out.connector_answer]:
      [From_connector_answer (k, r)], where [r] is the walk its [review] line
      names in this patch. Every other source: [From_other].
    - To [walk:<w>.in.run]: [To_walk_run (patch_id, w)].
    - To [keeper:<k>.in.connector_turn]: [To_connector_turn k].
    - To [keeper:<k>.in.connector_reply]: [To_connector_reply k].
    - To [keeper:<k>.in.inbox] from a walk of [walks] whose [keeper] is
      [k]: [To_host_inbox]. The inbox of any other Keeper, and every other
      target: [To_other]. *)

val law_decl :
  is_operator_keeper:(string -> bool) ->
  patch_id:string ->
  walk ->
  (law_walk, connector_keeper) Patch_walk_laws.walk_decl
(** The walk [walk] of the patch [patch_id] as the law reads it, with the
    Keeper it borrows, its [memory] and the reviewer it names. {!check} and
    a walk's run read the same declaration through this. *)

val check :
  is_operator_keeper:(string -> bool) ->
  (Patchbay_loop.patch * walk list) list ->
  refusal list
(** Check pair, endpoint and reviewer rules on the whole wiring. Each channel
    writer separately has at most one request and one answer path across all
    enabled patches. The two directions can select different writers.

    A walk that an add-on's [out.exact:<output>] can reach, also through Gates
    and Switches, answers that add-on with no cable that says so. That answer
    is checked as one that leaves its Keeper: a walk that reads its Keeper's
    memory or signed-in pages does not hear such a request. *)

(** What a refusal is about: a walk of a patch, or the cables a patch plugs
    into the connector jacks of a Keeper. *)
type refused = Refused_walk of law_walk | Refused_connector_cable of connector_keeper

val refused : refusal -> refused

val refused_patch : refusal -> string
(** The id of the patch the refusal is about: the one whose walk it names, or
    whose cable names the Keeper. For [Connector_message_twice] and
    [Connector_answer_twice] that is the later of the two cables in the order
    {!check} was given the patches. *)

val refusal_to_string : refusal -> string
