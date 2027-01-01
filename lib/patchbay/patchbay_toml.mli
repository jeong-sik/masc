(** Strict TOML 1.0 parser, canonical renderer, and 2-tier authority checks
    for server-owned patch files under [<config_root>/patches/<id>.toml]
    ([RFC-a-patch-cable-connects-named-jacks-across-modules] §7). *)

type lane_archetype =
  | Archetype_goal
  | Archetype_pipeline
  | Archetype_watch
  | Archetype_solo

val parse_lane_archetype : string -> (lane_archetype, string) result
val lane_archetype_to_string : lane_archetype -> string

(** The person a patch belongs to: the text of an account's user id, as the
    server writes it in [[patch].owner]. The parser refuses an empty owner; a
    hand-written owner that names no active person reaches no one. *)
module Owner : sig
  type t = private string

  val of_string : string -> t
  val to_string : t -> string
  val equal : t -> t -> bool
end

(** Whose patch it is. [operator_authority = true] reads as
    [Operator_authority], an [owner] as [Owned], neither as [Shared]; both
    together are refused. *)
type authority =
  | Operator_authority  (** The operator vouched for it. *)
  | Owned of Owner.t  (** One person's own patch. *)
  | Shared  (** No owner. *)

type patch_doc = {
  id : string;
  name : string;
  description : string;
  enabled : bool;
  authority : authority;
  archetype : lane_archetype option;
  cover : string option;
  mounted : Patchbay_first_class.module_addr list;
      (** [[patch].mounted]: modules that keep a card on the rack with no
          cable and no bay pin. *)
  bays : Patchbay_bay_layout.bay_pin list;
      (** [[[bays]]]: stages pinned left to right, each with its modules top to
          bottom. A module a bay names needs no entry in [mounted]. *)
  utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list;
  walks : Patchbay_walks.walk list;
      (** [[[walks]]], in the order declared. A [walk:<id>] address in
          [mounted], [bays] or a cable names one of these. A patch that
          declares any walk is an Operator's ({!needs_operator_authority}). *)
  judges : Patchbay_judges.judge list;
      (** [[[judges]]], in the order declared, each id once. No address names a
          judge. A patch that declares any judge is an Operator's too. *)
  outside_text : string Outside_text_laws.rule list;
  (** A rule can only add an approval request. Its Keeper and effects are checked
      before the host stores it. *)
  cables : Patchbay_signal.cable list;
}

val has_operator_authority : patch_doc -> bool
(** The patch is an operator's. Only such a patch wires operator parts, opens
    a panel seat or runs a walk; a person's own patch is not one. *)

val validate_patch_id : string -> (string, string) result
(** Validate a lowercase ASCII slug matching [[a-z0-9]+(-[a-z0-9]+)*] up to 64
    characters. *)

val validate_patch_slug : string -> (Patchbay_first_class.slug, string) result
(** {!validate_patch_id} that keeps the id as a slug. *)

val parse_filter : string -> (Patchbay_signal.cable_filter, string) result
(** [tool:<name>] takes a name the [tool:<name>] address takes, and
    [goal:<id>] a goal id {!Goal_id_rule.validate} takes. [group_goals:<id>]
    takes a group slug and follows its declared Goals at routing time. A channel cable
    takes [writer:guest,linked_person] or any nonempty set of distinct
    {!Outside_text_vocabulary.channel_writers}. On a connector message
    cable that takes guests, [;slack_mention:C1,G2:U1,U2] additionally
    allows directly addressed requests from those members in those channels. *)

val filter_to_string : Patchbay_signal.cable_filter -> string

val parse_gate : string -> (Patchbay_signal.gate_condition, string) result
(** [goal_phase:<goal_id>=<phase>] takes only a phase
    {!Patchbay_signal.goal_phase_of_string} knows and a goal id
    {!Goal_id_rule.validate} takes. The parser reads the string once,
    so its work grows with the length of the string at any nesting. *)

val gate_to_string : Patchbay_signal.gate_condition -> string

type parse_error =
  | Invalid_toml of string
  | Invalid_schema of string
  | Unknown_jack of string
      (** A cable's [from] or [to] is no jack of the grammar
          ({!Patchbay_first_class.parse_out_jack},
          {!Patchbay_first_class.parse_in_jack}). It reads as a schema error,
          and a stored file with one is {!Refused_invalid_schema}. *)
  | Invalid_graph of Patchbay_signal.validation_error list

val parse_error_to_string : parse_error -> string

val needs_operator_authority : patch_doc -> bool
(** Return [true] when [doc] declares what only an Operator declares: any
    [[[walks]]], [[[judges]]] or [[[outside_text]]] table, or a cable into a port for which
    {!Patchbay_first_class.requires_operator_authority_in_port} holds
    ([in.act:<action_id>], [in.deliberate], [in.run] or [in.tool_run]), or a
    cable from [out.owner_mention] or [out.tool_input], or a guest request
    cable with a Slack mention list. *)

val parse_toml : id:string -> string -> (patch_doc, parse_error) result
(** Strictly parse a patch TOML document via [Otoml_strings.parse], enforcing:
    - only [[patch]], [[[utilities]]], [[[walks]]], [[[judges]]], [[[outside_text]]], [[[cables]]] and
      [[[bays]]] top-level keys;
    - no unknown keys inside any table and no embedded [id] in [[patch]];
    - each [[[walks]]] table as {!Patchbay_walks.parse_walk} reads it, and a
      placed [walk:<id>] card only for a walk the patch declares;
    - each panel address names seats of this patch. Each model seat has its
      own instructions and an optional order;
    - the [[[judges]]] tables as {!Patchbay_judges.parse} reads them;
    - jack strings as {!Patchbay_first_class.parse_out_jack} and
      {!Patchbay_first_class.parse_in_jack} read them;
    - [review] on every cable from [out.connector_answer] and on no other: the id
      of the walk that reviews the answer, or [""] for no one;
    - [judge] on every cable from [out.tool_input] and on no other: the id of the
      judge that reads the calls ([""] is read, and the wiring laws refuse it);
    - {!needs_operator_authority} requires [operator_authority = true];
    - static graph validity via {!Patchbay_producer.validate_graph}.

    The document may be a draft that names no owner yet, so it is read even
    when it is [Shared] and wires a Keeper's connector path. {!authorize_write}
    judges that once the owner is settled. *)

type sections = { has_rules : bool; has_judges : bool }
(** Whether a text has an [outside_text] and a [judges] section. *)

val parse_submission : id:string -> string -> (patch_doc * sections, parse_error) result
(** Like {!parse_toml}, with the sections that the text has. An explicit
    top-level [outside_text = []] or [judges = []] is a section. Only that
    clears what is stored when a patch is replaced, so a page that does not
    know a section cannot drop it without a word. *)

val refused_patch_may_have_rules : string -> bool
(** For a rejected stored document, [false] only if the header and rule
    section are readable and there are no rules, enabled or disabled. *)

val refused_patch_may_have_judges : string -> bool
(** For a rejected stored document, [false] only if it is TOML and has no
    [judges] section with anything in it. Judges that cannot be read count. *)

val parse_stored : id:string -> string -> (patch_doc, parse_error) result
(** {!parse_toml} for a patch file. A [Shared] patch that wires a connector path
    is [Invalid_schema]: it vouches for no Keeper, and no save writes one.
    A versioned comment on the first line binds server-issued generations
    to Slack mention cables. A reader without generation support sees the
    same TOML and the same lists. Drafts cannot supply these identities.
    A save keeps them only while the enabled state, cable identity and
    route remain the same. *)

val connector_path_keepers : patch_doc -> string list
(** The Keepers whose connector jacks the patch wires, on or off, at either end of
    a cable. Sorted, each once. *)

val to_toml_string : patch_doc -> string
(** Render the editable TOML 1.0 document that round-trips through
    {!parse_toml}. Internal Slack mention generations stay on disk. *)

val revision_of_canonical_toml : string -> Agent_core_sha256.t
(** Version of an already rendered {!to_toml_string} document. *)

val revision : patch_doc -> Agent_core_sha256.t
(** The editor and a delivery through this reading of the patch name
    the same version. It does not include rosters or external inputs. *)

(** Who saves or deletes a patch. *)
type caller =
  | Operator of Owner.t  (** A browser session that holds CanAdmin. *)
  | Person of Owner.t
      (** A person without CanAdmin; an Admin who uses a PAT is one. *)
  | Service  (** A service account. *)

val admission :
  owner_standing:(string -> Patchbay_loop_laws.Recipients.standing) ->
  receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  patch_doc ->
  string ->
  Patchbay_loop_laws.Recipients.verdict
(** [admission ~owner_standing ~receiver patch keeper_name]: what the patch
    may do to the Keeper. [Allow true] is a patch that vouches for the
    Keeper's turns: an operator's for any Keeper, a person's for their own.
    [receiver keeper_name] says whose Keeper it is, and [owner_standing owner]
    whether the person the patch belongs to is active. Neither is asked about
    an operator's patch. *)

type auth_error =
  | Operator_authority_required of string
  | Protected_patch_immutable_by_keeper of string
  | Owned_by_another of string
      (** The patch with this id belongs to another person. *)
  | Owner_set_by_server of string
      (** The request names an owner the server would not write. *)
  | Connector_path_unvouched of string
      (** The patch wires the connector path of this Keeper and does not vouch
          for it. *)
  | Keeper_owner_unread of string
      (** The patch wires the connector path of this Keeper, and whose Keeper it
          is could not be read. *)

val auth_error_to_string : auth_error -> string

val operator_parts_need_operator : auth_error
(** The refusal of a [Person _] or [Service] caller whose candidate
    {!needs_operator_authority}. *)

val authorize_write :
  receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  caller:caller ->
  existing:patch_doc option ->
  candidate:patch_doc ->
  (patch_doc, auth_error) result
(** The [candidate] as it is written, with the authority the server settles
    ([RFC-a-persons-patch-reaches-their-own-keepers] §2.2):
    - a [Person p]'s new patch is [Owned p]; a [Service]'s is [Shared]; the
      [Operator]'s is [Operator_authority] or [Shared] as sent;
    - an [Owned] patch keeps its owner and only that person or an operator
      who is that person edits it ({!Owned_by_another});
    - a request may name only the owner the server writes
      ({!Owner_set_by_server});
    - only the [Operator] edits a patch with operator authority, panel
      seats or {!needs_operator_authority}, or sets
      [operator_authority = true];
    - any caller must set [operator_authority = true] when
      {!needs_operator_authority} [candidate];
    - a patch that wires a Keeper's connector path vouches for that Keeper
      ({!admission}). [receiver] is asked about those Keepers only.
    Settling a settled patch again gives the same patch. *)

val authorize_delete :
  caller:caller ->
  existing:patch_doc ->
  (unit, auth_error) result
(** The [Operator] deletes any patch, another person's too. A [Person]
    deletes their own patch and a [Shared] one; a [Service] a [Shared] one.
    Neither deletes a [Shared] or operator patch with operator authority,
    panel seats or {!needs_operator_authority}; an owned patch has none of
    these, since the parser and {!authorize_write} refuse them on one. *)

val patches_dir : config_root:string -> string
val patch_file_path : config_root:string -> id:string -> string

type refused_reason =
  | Refused_dir_error
  | Refused_invalid_filename
  | Refused_io_error
      (** The file is there and could not be read. Nothing says what is in
          it. *)
  | Refused_not_regular_file
      (** A folder, a link or another kind of file stands where a patch file
          is read from. Reading it again says the same, so it is refused as
          a file that does not parse is. *)
  | Refused_invalid_toml
  | Refused_invalid_schema
  | Refused_invalid_graph
  | Refused_walk_law
      (** {!Patchbay_wiring.check_written} refuses a walk or a cable of the
          patch. *)
  | Refused_duplicate_id
      (** Two add-on declaration files name the same installation id
          ([Lane_addon_config.Duplicate_id]); the snapshot refuses both. *)

val refused_reason_to_string : refused_reason -> string

val refused_reason_of_parse_error : parse_error -> refused_reason
(** The reason {!scan_dir} gives a file that {!parse_toml} rejects. *)

type refused_patch = {
  id_or_file : string;
  reason : refused_reason;
  detail : string;
}

type scan_result = {
  active_patches : patch_doc list;
  refused_patches : refused_patch list;
}

type outside_text_keeper =
  | Not_registered
  | Posture_unavailable
  | Registered of Outside_text_laws.posture

val outside_text_problems :
  keeper:(string -> outside_text_keeper) -> string Outside_text_laws.rule list -> string list
(** Apply the proved save check to every row, asking once per Keeper for
    its current registration and native tool access. The messages are
    distinct and safe for the operator's settings view. *)

val outside_text_rules_for :
  config_root:string -> keeper_name:string -> string Outside_text_laws.rules_state
(** A Keeper with no rows has an empty policy. Failure to read the source
    is not an empty policy, including at official-client launch. *)

val outside_text_rules : config_root:string -> string Outside_text_laws.rules_state
(** Read enabled human approval rules, including rows in patches whose
    graph was rejected. A broken cable cannot disable an unrelated rule.
    An unreadable rule source is distinct from an empty list. *)

val scan_with_rules :
  config_root:string -> scan_result * string Outside_text_laws.rules_state
(** Use the same file reads for the rack and its policy status. *)

type cable_read_error = Storage_unavailable | Wiring_rejected
(** An I/O failure may clear on another delivery. Invalid or conflicting
    wiring needs a configuration change. Neither authorizes a request. *)

val register_mentions_locked :
  config_root:string -> patch_doc -> (unit, cable_read_error) result
(** With the patches lock held, prepend the storage header to the matching
    enabled operator patch only if it has unregistered mention lists. Write
    no editable fields. Always read the current route again after success,
    since a concurrent editor may already have changed the file. *)

type cable_scan
(** One request's directory read, including evidence from refused files.
    Never reuse across admission, turn start or delivery. *)

val scan_cables : config_root:string -> cable_scan
val cable_status : cable_scan -> scan_result
val cable_rules_for :
  cable_scan -> keeper_name:string -> string Outside_text_laws.rules_state

val scan_for_cable :
  cable_scan ->
  concerns:(from_jack:Patchbay_first_class.out_jack option ->
            to_jack:Patchbay_first_class.in_jack option ->
            filter:Patchbay_signal.cable_filter option -> bool) ->
  (patch_doc list, cable_read_error) result
(** A rejected cable may prevent an ordinary
    route from bypassing a gate. [concerns] sees only typed evidence
    from refused documents, with [None] for fields that could not be
    read. Every table there with a [from] or a [to] is such evidence, under
    whatever name it stands and whether or not the header can be read. [Error _]
    means a file or directory was unreadable, a refused document is no TOML, or a
    rejected cable may apply. Rejected cables never grant passage. A file whose
    name is no patch id is a refused document too. *)

val scan_dir : config_root:string -> scan_result
(** Scan [<config_root>/patches] deterministically for [.toml] files, enforcing
    regular-file reads, strict slug filenames, {!parse_stored}, and cross-patch
    turnless cycle detection via {!Patchbay_first_class.validate_turnless_cycles}
    over {!Patchbay_signal.patch_edges} of all parsed [enabled] patches.
    Because each patch ID is derived from a unique [<id>.toml] filename stem in
    [Sys.readdir], every entry carries a distinct [patch_id]. A missing
    directory yields empty lists. Any [enabled] patch a cycle names is
    quarantined into [refused_patches] with [Refused_invalid_graph] and the
    cycle's patch IDs and witness path; unaffected and disabled patches stay in
    [active_patches].

    The [enabled] patches that are left are then held to the wiring laws a
    file can break by what is written in it
    ({!Patchbay_wiring.check_written}): a file put in the folder by hand never
    went through {!save_atomic}. A patch with a walk or a cable those laws refuse
    is quarantined with [Refused_walk_law] and the refusals, and so are its
    cables that break no law. *)

(** A cable whose source jack has no runtime producer or engine source. *)
type unproduced_cable = {
  cable_id : string;
  from_jack : Patchbay_first_class.out_jack;
}

val unproduced_cable_to_string : unproduced_cable -> string

val validate_produced_cables :
  patch_doc -> (unit, unproduced_cable list) result
(** Return [Error _] listing each cable in [doc.cables] whose [from_jack] has no
    runtime producer and is not a declared utility output
    ({!Patchbay_producer.has_runtime_source}). *)

(** The disk step {!save_atomic} could not finish. *)
type storage_step =
  | Read_patches_dir
      (** Listing the patches directory for the cross-patch cycle check. *)
  | Make_patches_dir  (** Creating the patches directory. *)
  | Write_patch_file  (** Writing [<id>.toml] in place. *)

(** Why {!save_atomic} did not write. *)
type save_error =
  | Save_rejected of string
      (** The patch: its id, name, authority, graph, a canonical round-trip,
          a cross-patch cycle or a self-running loop. *)
  | Save_unproduced_cables of unproduced_cable list
      (** One or more cables start from an out jack that no producer rings. *)
  | Save_walk_refused of Patchbay_wiring.refusal list
      (** The wiring laws refuse one or more walks or cables of the patch
          ({!Patchbay_wiring.check}). Each refusal names a walk of this
          patch, or the Keeper of one of its connector or tool cables. *)
  | Save_storage_failed of { step : storage_step; detail : string }
      (** The disk. [detail] is the system error and names host paths, some
          of them escaped by [Printexc]; only the operator may read it. *)

val check_save :
  config_root:string ->
  caller:caller ->
  existing:patch_doc option ->
  group_members:(Patchbay_first_class.slug -> string list) ->
  is_operator_keeper:(string -> bool) ->
  receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  patch_doc ->
  (unit, save_error) result
(** Every check of {!save_atomic}, writing nothing. *)

val save_atomic :
  config_root:string ->
  caller:caller ->
  existing:patch_doc option ->
  group_members:(Patchbay_first_class.slug -> string list) ->
  is_operator_keeper:(string -> bool) ->
  receiver:(string -> string Patchbay_loop_laws.Recipients.receiver) ->
  patch_doc ->
  (unit, save_error) result
(** Validate patch id, authority ({!authorize_write}, which takes
    [receiver]), Slack selection lengths, static graph, source-jack runtime
    producers via {!validate_produced_cables}, canonical TOML round-trip
    via {!parse_toml}, and — when [doc.enabled = true] — that no cross-patch
    turnless cycle runs through [doc], checked with
    {!Patchbay_first_class.validate_turnless_cycles} against every enabled peer
    patch on disk, peers {!scan_dir} quarantines included (excluding any
    existing peer with the same [id] so every entry carries a distinct
    [patch_id]), before creating directories or writing atomically via
    [Fs_compat.save_file_atomic]. A cycle among peers alone does not refuse
    the save. A patch with a cable that starts from an out jack no producer
    rings is refused with [Save_unproduced_cables], after the graph check.
    When [doc.enabled = false], union-graph cycle validation is skipped so
    callers can disable a patch to break an offline cycle.
    An oversized Slack ID may be retained only when switching off the
    current patch with the same settings. Re-enabling requires a repair.

    An enabled patch is also refused when one of its cables is on a loop that
    turns with no Keeper choosing a step ({!Patchbay_loop.loop_through}),
    read with the same enabled peers. [group_members group] is the names of
    the Keepers in [group] now: a cable into a group's jack counts as a
    delivery to each. The error names the loop's cables in order.

    Last, an enabled patch is refused with [Save_walk_refused] when
    {!Patchbay_wiring.check} refuses a walk or a cable of it, first in the patch
    alone and then beside the enabled peers. A peer that breaks a law by what is
    written in it ({!Patchbay_wiring.check_written}) is left out, as {!scan_dir}
    leaves it out. A peer that {!scan_dir} refuses for anything else counts: once
    it is mended, two patches could answer the same writer or judge the same
    effect. [is_operator_keeper k] holds when [k] is a registered Operator Keeper;
    a walk that borrows any other Keeper is refused. *)
