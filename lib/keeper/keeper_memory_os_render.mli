(** Exact Memory OS prompt rendering. *)

val render_facts : ?include_memory_ids:bool -> Keeper_memory_os_types.fact list -> string
(** [include_memory_ids] adds exact IDs to ordinary facts for Keeper recall. *)
val render_fact : Keeper_memory_os_types.fact -> string

val facts_payload_bytes :
  ordinary_facts:Keeper_memory_os_types.fact list -> source_lines:string list -> int
(** Bytes of the joined facts lines. Commit callers reserve source lines with
    [verified=false], the longest rendering recall can emit for them. *)

(** Whether the file-source store adds lines to the payload. *)
type facts_source_usage =
  | No_source_memory
  | Source_memory of { bytes : int }
      (** {!facts_payload_bytes} of the source lines alone. *)

(** One measurement of the rendered facts payload. [total_bytes] is
    {!facts_payload_bytes} of the ordinary facts and the source lines together,
    which {!evaluate_facts_budget} compares with [maximum_bytes] to decide
    whether to emit a non-blocking structural molt signal; the parts are the
    same function over each side alone, so [total_bytes] exceeds their sum by
    the one newline that joins them when both are present. *)
type facts_budget =
  { maximum_bytes : int
  ; ordinary_bytes : int
  ; source : facts_source_usage
  ; total_bytes : int
  }

val measure_facts_budget :
  maximum_bytes:int
  -> ordinary_facts:Keeper_memory_os_types.fact list
  -> source_lines:string list
  -> facts_budget
(** The Librarian prompt shows this measurement and the commit evaluates it, so
    the two cannot disagree about one set of facts and source lines. *)

val facts_budget_fits : facts_budget -> bool
(** Whether [total_bytes] fits [maximum_bytes]. *)

(** Multiplier applied to [maximum_bytes] to compute the emergency hard
    backstop enforced ONLY when the Librarian molt receiver is uninstalled or
    in [Stopped _] state ([4], i.e. 2 MiB for the default 512 KiB soft
    threshold). *)
val hard_backstop_multiplier : int

(** Overflow-safe emergency hard backstop in bytes ([maximum_bytes * 4]). *)
val hard_backstop_bytes : maximum_bytes:int -> int

(** Why the emergency hard backstop engaged on a growing commit past
    [hard_backstop_bytes]. *)
type molt_receiver_unavailable_reason =
  | Receiver_uninstalled
  | Receiver_stopped

(** Commit evaluation against the configured soft molt threshold
    ([Env_config.KeeperMemoryOs.facts_max_bytes], [memory_os.facts_max_bytes]
    in runtime.toml).
    - When a healthy Librarian receiver is installed and running (Idle, Asking,
      Resting, Booting), commits past [maximum_bytes] are NEVER hard-rejected;
      they return [Molt_recommended] so consolidation runs asynchronously.
    - When the molt receiver is uninstalled or [Stopped _], growth between
      [maximum_bytes] and [4x maximum_bytes] logs a warning and proceeds while
      latching molt, and growth past [4x maximum_bytes] fails closed with
      [Backstop_exceeded] so Memory OS cannot grow unboundedly without an
      active consolidator. Shrinking or unchanged passes always return
      [Within_threshold] so retraction/cleanup can always recover. *)
type facts_budget_outcome =
  | Within_threshold of facts_budget
  | Molt_recommended of facts_budget
  | Backstop_exceeded of
      { budget : facts_budget
      ; hard_limit_bytes : int
      ; reason : molt_receiver_unavailable_reason
      }

val backstop_rejection_message
  :  budget:facts_budget
  -> hard_limit_bytes:int
  -> reason:molt_receiver_unavailable_reason
  -> string

val evaluate_facts_budget :
  keeper_id:string
  -> previous_bytes:int
  -> ordinary_facts:Keeper_memory_os_types.fact list
  -> source_lines:string list
  -> facts_budget_outcome
(** Evaluate a proposed current fact set against the configured soft threshold
    and, when no live molt receiver is active for [keeper_id], the 4x emergency
    hard backstop. Never refuses shrinking or unchanged passes and never spins
    when the set did not strictly grow above [previous_bytes]. Logs nothing:
    a caller that refuses on [Backstop_exceeded] reports
    {!backstop_rejection_message} as its error. *)

val uninstalled_receiver_warning_count : unit -> int
(** How many uninstalled-receiver warnings {!notify_molt_if_recommended} has
    logged. It warns once per [(keeper_id, maximum_bytes)] until
    {!set_on_molt_requested} is called again, so a run of growing commits
    without a receiver logs one line, not one per commit. *)

val reset_uninstalled_receiver_warnings_for_testing : unit -> unit

val set_on_molt_requested :
  (keeper_id:string -> facts_budget -> unit) option -> unit
(** Register or clear the non-blocking callback notified after a commit
    crosses the soft molt threshold (wired to [Librarian_writers.request_molt]
    in [Keeper_memory_writers]). *)

val set_is_molt_receiver_stopped :
  (keeper_id:string -> bool) option -> unit
(** Register or clear the read-only predicate reporting whether [keeper_id]'s
    Librarian writer is currently [Stopped _] (wired to
    [Librarian_writers.is_stopped] in [Keeper_memory_writers]). *)

val notify_molt_if_recommended :
  keeper_id:string -> facts_budget_outcome -> unit
(** Invoke the registered molt callback if [outcome] is [Molt_recommended _]
    (or log [Log.Keeper.warn] if the receiver is uninstalled). Callers must
    invoke this ONLY after all Memory OS locks have unwound. *)

(** A Recall sentence kept under [config/prompts], as one reading of the
    prompt registry found it: wording that renders with the variables its line
    supplies, or the reason there is none. *)
type resolved_fragment

(** Reads the registry once and decides the reading against [variables], the
    names every line from it will supply. The reading holds no wording when
    the registry raises (only cancellation is raised further), has no text for
    the key, leaves out one of [required_variables], or names a variable
    outside [variables]. *)
val resolve_fragment
  :  ?required_variables:string list
  -> variables:string list
  -> string
  -> resolved_fragment

(** What the reading found: the wording, or the reason there is none. Two
    readings of one fragment with the same identity give the same line for the
    same values. The key is not part of the identity. *)
val fragment_identity : resolved_fragment -> string

(** The line for these values, which name the variables the reading was
    decided against: [Ok] with the rendered text, or [Error] with the failure
    line. The failure line of a reading without wording holds the key, the
    reason and each [name=value] of the values. Logs nothing, for a caller
    that renders a line only to measure it. *)
val resolved_fragment_line
  :  resolved_fragment
  -> (string * string) list
  -> (string, string) result

(** The line that goes to the keeper: {!resolved_fragment_line} with either
    result as text. A failure line is the result as it is, and a warning is
    logged. *)
val render_resolved_fragment : resolved_fragment -> (string * string) list -> string

(** [fragment key vars] is {!render_resolved_fragment} over a new reading
    decided against the names in [vars]. *)
val fragment : string -> (string * string) list -> string
