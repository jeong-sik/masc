(** The workspace curator's durable result: which facts share a claim, which
    conflict, and which the curator excluded. One fact is one row of one
    Keeper's memory store.

    The ledger is the curator's interpretation. It never changes Keeper memory
    and never checks meaning. Members are stored once, as each fact's
    disposition; a claim's or conflict's members are the facts that name it. *)

(** A fact's identity, following the rule its store uses to keep one row.
    [claim_sha256] is the lowercase hex SHA-256 of the claim bytes; for an
    ordinary fact it is the store's [memory_id] without its prefix. A
    source-bound store keeps one row per [path], so two files holding the same
    claim are two facts. *)
type fact_ref =
  | Ordinary of
      { keeper_id : string
      ; claim_sha256 : string
      }

  | Source_bound of
      { keeper_id : string
      ; path : string
      ; claim_sha256 : string
      }

val fact_ref_fields : fact_ref -> (string * Yojson.Safe.t) list
(** Identity fields for the fact reference in an enriched source row. *)

val fact_ref_to_json : fact_ref -> Yojson.Safe.t
val fact_ref_of_json : Yojson.Safe.t -> (fact_ref, string) result
(** Reads back what {!fact_ref_to_json} wrote, such as the fact an entry of the
    curator's log names. Unknown, missing and repeated fields are rejected. *)

val fact_keeper_id : fact_ref -> string
(** The Keeper whose memory holds the fact. *)

val compare_fact_ref : fact_ref -> fact_ref -> int
(** Total order: Keeper, then store (ordinary before source-bound), then path,
    then claim hash. Two refs compare equal only when they are the same fact,
    so an ordinary ref and a source-bound ref of one Keeper and claim stay
    distinct. {!dispositions} lists facts in this order. *)

module Fact_map : Map.S with type key = fact_ref
(** Maps keyed by {!compare_fact_ref}. *)

type disposition =
  | Claim_member of string  (** a [claim_id] in the ledger *)
  | Conflict_member of string  (** a [conflict_id] in the ledger *)
  | Excluded of string  (** the curator's reason *)

(** Every [Claim_member] and [Conflict_member] names an entry the ledger
    holds, and every claim and conflict has at least one member. *)
type t

val empty : t

val claims : t -> (string * string) list
(** [(claim_id, claim)] in [claim_id] order. *)

val conflicts : t -> (string * string) list
(** [(conflict_id, description)] in [conflict_id] order. *)

val dispositions : t -> (fact_ref * disposition) list
(** In Keeper, store, path and hash order. *)

val claim_text : t -> string -> string option
(** The claim a [claim_id] names. *)

val conflict_description : t -> string -> string option
(** The description a [conflict_id] names. *)

val disposition : t -> fact_ref -> disposition option
(** What the ledger decided about one fact, without listing every
    disposition. *)

val for_reader : reads_keeper:(string -> bool) -> t -> t
(** What of the ledger a reader is shown. A fact goes when its Keeper is one
    the reader may not read, and a claim or a conflict goes when one of its
    members does, with its other members. [reads_keeper] gets a [keeper_id]
    only once in this projection. A later projection decides again. *)

val to_json : t -> Yojson.Safe.t

val sha256 : t -> string
(** The SHA-256 of [Yojson.Safe.to_string (to_json t)], the bytes {!save}
    writes. It names the ledger's revision. *)

val of_json : Yojson.Safe.t -> (t, string) result
(** Refuses another [schema], unknown, missing or repeated fields, a value of
    the wrong JSON type, a blank string, a hash that is not 64 lowercase hex
    digits, an id or fact listed twice, a disposition naming an absent entry,
    and an entry no fact names. *)

val directory : base_path:string -> string
(** The workspace memory directory under [base_path]'s runtime directory. *)

val load : base_path:string -> (t, string) result
(** [empty] when the ledger file does not exist. A missing [base_path], an
    unreadable file or a file [of_json] refuses is an error, never [empty].
    A reader sees an atomically replaced snapshot without taking the
    writer's lock. *)

val read_curator_for_reader
  :  reads_keeper:(string -> bool) -> base_path:string -> (t, string) result
(** One strict read of the file-backed Curator ledger, filtered as in
    {!for_reader}. Missing and unreadable files are errors. This can supply
    source classifications alongside a World fact without replacing it. *)

type curator_receipt
val refresh_curator_for_reader
  :  previous:curator_receipt option
  -> reads_keeper:(string -> bool)
  -> base_path:string
  -> ((curator_receipt * t) option, string) result
(** Strictly reread the file and check permissions with the current reader.
    [Ok None] means the same question can reuse its projection. It requires
    identical file content and agreement on every owner, including denials.
    Otherwise return a fresh receipt and visible ledger, or an error. A
    receipt belongs to one in-flight question and carries no authority. *)

val save : base_path:string -> t -> (unit, string) result
(** Locked atomic replacement ({!File_lock_eio.with_lock} +
    {!Fs_compat.save_file_atomic_strict_staged}). A failure before the rename
    keeps the previous ledger; a failure after it can leave the new one in
    place, so an error does not say which ledger the next [load] reads.
    Cancellation propagates. *)

val update : base_path:string -> (t -> (t, string) result) -> (t, string) result
(** Locked read-modify-write transition over [ledger.json] using
    {!File_lock_eio.with_lock} and atomic replacement. When [ledger.json]
    already exists and the returned ledger has the identical {!sha256}, the
    write and change notification are skipped. *)

type read_source = World_database | Curator_ledger

type observation =
  | Missing
  | Unavailable of string
  | Available of
      { ledger_sha256 : string
      ; claim_count : int
      ; conflict_count : int
      ; source : read_source
      ; briefing : string option
            (** The reader's World Memory digest. [None] when no shared
                fact or index entry is visible, or for a Curator ledger. *)
      }

val read_source : base_path:string -> (read_source, string) result
(** Select the Curator only when the World store is absent. A blocked path
    is a failed observation and must not switch the source of evidence. *)

val observe : reads_keeper:(string -> bool) -> base_path:string -> observation
(** The selected source as this reader sees it. Counts, digest and briefing
    describe the same visible records. Read failures return [Unavailable]. *)

val observe_curator : base_path:string -> observation
(** Observe only the file-backed Curator ledger. Its generation can be
    compared with {!sha256} of a value returned by {!load}. Old proposal
    files and publication descriptors never count as an available ledger. *)

(** A fact the stores hold that the ledger has no disposition for. *)
type pending_fact =
  { fact : fact_ref
  ; claim : string
  }

type corroboration_stage =
  | Observed       (** Backed by a single Keeper. *)
  | Consolidated   (** Backed by multiple distinct Keepers. *)
  | Crystallized   (** Multi-Keeper convergence grounded in source-bound evidence. *)

val corroboration_stage_to_string : corroboration_stage -> string

(** A claim whose support moved from an earlier fact to the fact an answer
    merged or revised it into, once the curator joined that fact to the
    claim (RFC shared-ledger-keeps-support-through-molt-and-revise §3.2). *)
type carried_support = { claim_id : string; keeper_id : string }

type claim_provenance =
  { claim_id : string
  ; claim : string
  ; stage : corroboration_stage
  ; supporting_keepers : string list
  ; support_count : int
  ; has_source_bound : bool
  }

type provenance_change =
  { provenance : claim_provenance
        (** Recomputed live provenance from remaining supporting members. *)
  ; prior_stage : corroboration_stage
  ; prior_support_count : int
  ; vanished_keepers : string list
        (** Lost their last supporting fact. *)
  ; reduced_keepers : string list
        (** Lost a fact but still support this claim. Transferred evidence
            alone belongs to neither list. *)
  }

val claim_provenance : t -> claim_id:string -> claim_provenance option
(** Current corroboration stage and distinct supporting Keepers for [claim_id]. *)

val all_claim_provenance : t -> claim_provenance list
(** {!claim_provenance} for every claim in [t], in [claim_id] order. *)

type previous_claim = private { previous_id : string; origins : string list }
(** A claim shown for one current fact and the ordinary ids of the
    earlier facts of that Keeper that actually supplied this claim. *)

type reconciliation =
  { ledger : t
        (** the input ledger without the [vanished] facts; shared claims stay
            in place as long as at least one corroborating member remains and
            are retracted only when zero members remain *)
  ; current_facts : pending_fact list
        (** All readable current facts, in discovery and store order. *)
  ; new_facts : pending_fact list
        (** Current facts [ledger] has no disposition for, including facts
            whose prior conflict dissolved below two members. Oldest store
            [first_seen] first; facts first seen at the same instant follow
            Keeper, store, path and hash order. *)
  ; vanished : fact_ref list  (** in [dispositions] order *)
  ; previous_claims : previous_claim list Fact_map.t
        (** For a new fact an answer merged or revised an earlier fact into,
            the claims that earlier fact supported, ascending. The curator
            shows them so it can tell a restatement from a changed fact. *)
  }

val previous_claim_ids : reconciliation -> string list Fact_map.t
(** The request projection. Several sources of a claim give a single id.
    The original memory ids remain local to the continuity check. *)

type detailed_reconciliation = private
  { observed_ledger : t
  ; reconciliation : reconciliation
  ; retracted_claims : string list
  ; shrank_claims : provenance_change list
      (** Moved support is not counted as a shrink. *)
  ; dissolved_conflicts : string list
  ; carried : carried_support list  (** In [dispositions] order. *)
  }

val reconcile : t -> Workspace_memory_inventory.keeper list -> reconciliation
(** Compare the ledger with what the stores hold now. A disposition vanishes
    when its store was read and no longer holds the fact, when the store has
    no file, or when its Keeper is not in the list. An [Unavailable] store
    adds no new facts and none of its facts vanish. An ordinary fact the
    Keeper molted does not vanish: molt makes room and does not judge the fact
    wrong, so it keeps its support but is never a new fact (RFC
    shared-ledger-keeps-support-through-molt-and-revise §3.1). An ordinary
    fact merged or revised into a current fact the ledger has not classified
    does not vanish either until the curator classifies that fact (§3.2).
    When the Keeper's departures could not be read, none of its ordinary facts
    vanish. Under the Curator contract
    every fact assigned to a claim independently entails that claim's text, so
    a shared claim survives partial member loss as long as at least one
    supporting member remains without re-queuing survivors; a claim is retracted
    only when zero supporting members remain. Corroboration stage is always
    recomputed from surviving members (never ratcheted), so losing the last
    source-bound or multi-Keeper supporter steps [stage] down accordingly. A
    conflict that loses a member and drops below two remaining members dissolves
    so a lone remaining fact re-enters [new_facts]. Makes no model call. *)

val reconcile_detailed :
  t -> Workspace_memory_inventory.keeper list -> detailed_reconciliation
(** {!reconcile} together with retracted claim ids, surviving claims whose
    provenance shrank (recording [prior_stage] alongside live recomputed
    [provenance.stage]), and dissolved conflict ids. *)

val commit_reconciliation :
  base_path:string -> detailed_reconciliation -> (reconciliation, string) result
(** Save the result of {!reconcile_detailed} under the writer lock only if
    the observed ledger is still current. On a mismatch the caller must
    discard its pending log entries and take a new observation. *)

type ordinary_absence_counts = {
  facts : int;
  absent : int;
  available_stores : int;
  missing_stores : int;
}
type ordinary_absence =
  | Complete of ordinary_absence_counts
  | Partial of { counts : ordinary_absence_counts; unavailable_stores : int }

val ordinary_absence : t -> Workspace_memory_inventory.keeper list -> ordinary_absence
(** Distinct current ordinary fact identities without a disposition in the
    input ledger. Claim, conflict and excluded dispositions all count as present.
    Unlike [reconcile.new_facts], this does not use the reconciled ledger.
    Missing stores are known empty; unavailable ordinary stores make [facts]
    and [absent] lower bounds. Source-bound stores do not affect this count.
    This observes membership only, never why a fact is absent. *)

(** One model decision for a changed fact. [Join_claim] and [Join_conflict]
    name entries already in the ledger. A [Join_new_*] names another selected
    fact that creates the group in this answer. Two creators always name
    different groups, even when the model supplied identical text. *)
type decision =
  | Join_claim of string
  | Create_claim of string
  | Join_new_claim of fact_ref
  | Join_conflict of string
  | Create_conflict of string
  | Join_new_conflict of fact_ref
  | Exclude of string

type assignment = { fact : fact_ref; decision : decision }

type apply_error =
  | Duplicate_selected_fact
  | Duplicate_assignment
  | Unselected_fact
  | Missing_assignment
  | Already_disposed
  | Unknown_claim of string
  | Unknown_conflict of string
  | Blank_value
  | Invalid_group_reference
  | Unpaired_conflict
  | Invalid_result of string

val apply_error_to_string : apply_error -> string

type plan
val prepare : selected:pending_fact list -> assignment list -> (plan, apply_error) result
(** Validate the whole answer before the classifier accepts it. Each selected
    source has exactly one decision. Members may precede their creator, but
    must refer to it directly. A new conflict requires at least two sources.
    Ledger files written earlier, including singleton conflicts, remain readable. *)

val assignments : plan -> assignment list
(** Creations precede the members that refer to them in the ledger log. *)

val apply_plan : t -> plan -> (t, apply_error) result
(** Recheck previous membership and existing joins against the locked ledger.
    A new group gets a stable id from its founding sources, independent of
    description and answer order. Later joins or departures keep that id. *)

type applied_assignment = private
  | Claim_created of fact_ref * claim_provenance
  | Claim_joined of fact_ref * claim_provenance
  | Conflict_created of { fact : fact_ref; conflict_id : string; description : string }
  | Conflict_joined of { fact : fact_ref; conflict_id : string }
  | Fact_excluded of { fact : fact_ref; reason : string }

type applied_batch = private
  { changes : applied_assignment list
  ; join_support_gains : int
    (** Distinct Keeper/claim memberships added by joins. The creator
        provides the first supporter of a new claim. Additional sources
        from that Keeper or an existing supporter do not increase this
        count. A Keeper can add support to more than one claim. *)
  }

val apply_plan_locked :
  base_path:string -> plan -> (t * applied_batch, string) result
(** Check the plan on the locked ledger, resolve each assignment against
    the resulting snapshot, then save. The caller gets the same order as
    {!assignments} and final group stages only after the save succeeds.
    The caller still owns the separate log commit. *)

val apply : t -> selected:pending_fact list -> assignment list -> (t, apply_error) result
(** Apply exactly one decision for each selected changed fact. No unselected
    fact can be changed. Repeated or missing decisions, invalid references,
    and a fact already assigned in the ledger are errors. The caller persists
    the returned ledger atomically; [apply] itself has no effects. *)

val dirname : string
(** The ledger directory below [<base>/.masc]. *)
