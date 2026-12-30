(** Keeper-independent atomic panel evidence store (RFC §2.3 & §2.4).

    Stores immutable terminal panel records under
    [<masc_dir>/panel/evidence/<run_id>.json] so Patchbay signals carry only
    [Panel_run_ref { id = run_id; revision_digest }] pointers without coupling
    deliberation evidence to a Keeper chat lane or fake Keeper name.

    {b Library boundary (RFC §5.3):} [lib/patchbay_panel_evidence/]
    ([masc.patchbay_panel_evidence]) is the permanent home of this store so pure
    [masc.panel_core] never depends on [fs_compat]/Eio. Post-[#57829]
    integration links [masc.patchbay_panel_evidence] directly from [lib/panel/] and
    [lib/patchbay/] without moving or duplicating this module.

    {b Canonical [run_id] contract (RFC §2.4.4):} For Patchbay-triggered
    deliberations, the deterministic [request_id] (["patchbay-panel:<64-hex>"])
    is passed verbatim as the invocation's [run_id], this store's [<run_id>],
    and [Panel_run_ref.id].

    @stability Evolving *)

(** Schema version stamped onto every persisted evidence JSON file. *)
val schema_version : int

(** Where a panel run delivers its terminal notification: the patch and the
    cable that asked for it. *)
type panel_delivery_target =
  | Patchbay_signal_target of
      { patch_id : string
      ; cable_id : string
      }

val equal_panel_delivery_target :
  panel_delivery_target -> panel_delivery_target -> bool

val validate_delivery_target : panel_delivery_target -> (unit, string) result
val panel_delivery_target_to_yojson : panel_delivery_target -> Yojson.Safe.t

val panel_delivery_target_of_yojson :
  Yojson.Safe.t -> (panel_delivery_target, string) result

(** Closed sum of typed terminal degrade reasons persisted when a panel run
    does not yield settled deliberation evidence. *)
type degrade_reason =
  | Panel_quorum_skipped of Panel_types.skip_reason
  | Judge_failed_terminal of Panel_types.judge_failure
  | Invalid_seat_graph of string
  | Ref_resolution_failed of
      { ref_kind : string
      ; ref_id : string
      ; detail : string
      }
  | Interrupted_unknown_outcome

val validate_degrade_reason : degrade_reason -> (unit, string) result
val degrade_reason_to_string : degrade_reason -> string
val degrade_reason_to_yojson : degrade_reason -> Yojson.Safe.t
val degrade_reason_of_yojson : Yojson.Safe.t -> (degrade_reason, string) result

(** Terminal payload recorded inside [<run_id>.json]. *)
type terminal_body =
  | Settled_evidence of Panel_types.deliberation_evidence
  | Degraded_terminal of degrade_reason

(** Canonical terminal record stored atomically per [run_id]. *)
type terminal_record =
  { run_id : string
  ; preset : string
  ; target : panel_delivery_target
  ; body : terminal_body
  }

val terminal_record_to_yojson : terminal_record -> Yojson.Safe.t
val terminal_record_of_yojson : Yojson.Safe.t -> (terminal_record, string) result
(** A settled decision is deliverable independently of token accounting.
    Records without attempt observations carry unknown coverage. The digest
    continues to bind the original bytes, which are never rewritten. *)

(** Persisted record paired with its exact serialized bytes and SHA-256 hex
    digest ([revision_digest]). *)
type stored_evidence =
  { record : terminal_record
  ; canonical_json : string
  ; revision_digest : string
  }

(** Validates a filesystem-safe [run_id]: length [1..160], ASCII characters in
    [[a-zA-Z0-9:._-]], no leading ['.'], and no [".."] substring. *)
val validate_run_id : string -> (unit, string) result

(** The store's directory below [<masc_dir>]. *)
val dirname : string

(** [<masc_dir>/panel/evidence]. Caller supplies the resolved [.masc] root. *)
val evidence_dir : masc_dir:string -> string

(** [<masc_dir>/panel/evidence/<run_id>.json] after validating [masc_dir] and
    [run_id]. *)
val evidence_path : masc_dir:string -> run_id:string -> (string, string) result

(** Atomically writes [record] to [<masc_dir>/panel/evidence/<run_id>.json].
    Idempotent when the existing file is byte-identical; returns [Error] on any
    conflicting payload to uphold the immutable pointer contract. *)
val write_terminal :
  masc_dir:string -> terminal_record -> (stored_evidence, string) result

(** Reads and strictly validates [<masc_dir>/panel/evidence/<run_id>.json].
    Returns [Ok None] when the file does not exist, and [Error] on digest
    mismatch, corrupt JSON, unknown/duplicate keys, or [run_id] mismatch. *)
val read_terminal_opt :
  masc_dir:string ->
  run_id:string ->
  ?expected_digest:string ->
  unit ->
  (stored_evidence option, string) result

(** Same as {!read_terminal_opt}, except a missing file returns [Error]. *)
val read_terminal :
  masc_dir:string ->
  run_id:string ->
  ?expected_digest:string ->
  unit ->
  (stored_evidence, string) result

(** Open an immutable Patchbay result for an admitted receiver using the
    digest from its delivery. The public answer and decision, or typed failure
    cause, are the only fields selected from the evidence. *)
val read_delivery_result :
  masc_dir:string -> run_id:string -> expected_digest:string -> (Yojson.Safe.t, string) result

(** The same outcome as {!read_delivery_result}, as the text a Keeper is told
    with the event: the answer and the decision, or ["Degraded: <kind>"] with
    its cause. It is written from the fields {!read_delivery_result} selects
    and from no other part of the evidence. *)
val read_delivery_text :
  masc_dir:string -> run_id:string -> expected_digest:string -> (string, string) result
