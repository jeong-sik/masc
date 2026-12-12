(** Deterministic Patchbay Fusion invocation, 3-phase crash-safe receipt FSM,
    recovery, and per-cable Sample & Hold digest ledger (RFC §2.4).

    Persists receipts under [<masc_dir>/patchbay/fusion-receipts/<64-hex>.json]
    (colon-free basename derived bijectively from
    [request_id = "patchbay-fusion:<64-hex>"]) so a Patchbay cable waking
    [fusion:<slug>.in.deliberate] obeys [persist_before_model_call], never
    retries multi-model deliberation across an [unknown outcome] crash,
    preserves already-written terminal evidence, and re-emits unacknowledged
    downstream signals.

    {b Library boundary (RFC §5.3):} [lib/patchbay_fusion/]
    ([masc.patchbay_fusion]) is the permanent home of these stateful modules so
    pure [masc.fusion_core] never depends on [fs_compat]/Eio. Post-[#57829]
    integration links [masc.patchbay_fusion] directly from [lib/fusion/] and
    [lib/patchbay/] without moving or duplicating this module.

    {b Canonical [run_id] contract (RFC §2.4.4):} For Patchbay-triggered
    deliberations, [request_id] (["patchbay-fusion:<64-hex>"]) is used verbatim
    as [fusion_request.run_id], [Fusion_run_registry.run.run_id],
    {!Fusion_evidence_store} [<run_id>], and [Fusion_run_ref.id] — a second
    registry [run_id] is never minted.

    @stability Evolving *)

(** Schema version stamped onto persisted receipt and Sample & Hold JSON. *)
val schema_version : int

(** Fixed prefix prepended to every Patchbay Fusion [request_id]
    (["patchbay-fusion:"]). *)
val request_id_prefix : string

(** Validates that [request_id] has the canonical form
    ["patchbay-fusion:<64-lowercase-hex>"] and returns the 64-character hex
    digest used as the colon-free receipt filename stem. *)
val hex_digest_of_request_id : string -> (string, string) result

(** Provably injective length-prefixed framing ([Printf.sprintf "%d:%s"]
    concatenated across all segments). *)
val len_prefixed : string list -> string

val revision_for_wiring : graph:Fusion_seat_graph.t option -> string -> string
(** Bind the source revision and the saved panel-to-judge cables used for
    this deliberation. An ordinary module retains its original revision. *)

(** Deterministic [request_id] — also used verbatim as [fusion_request.run_id],
    [Fusion_run_registry.run.run_id], {!Fusion_evidence_store} [<run_id>], and
    [Fusion_run_ref.id] (RFC §2.4.4):
    ["patchbay-fusion:" ^ sha256_hex (len_prefixed [patch_id; cable_id;
    preset_slug; subject_key; input_revision_digest])]. Rejects empty or
    whitespace-only segments. *)
val make_request_id :
  patch_id:string ->
  cable_id:string ->
  preset_slug:string ->
  subject_key:string ->
  input_revision_digest:string ->
  (string, string) result

(** Keeper-free invocation record enforcing RFC §2.4 invariants
    ([Patchbay_signal_target], [web_tools = false],
    [Fusion_types.preset_roster], [Fusion_types.Fusion_depth.Top],
    [Fusion_types.Operator_requested]). Private so callers must construct via
    {!build_invocation}. *)
type patchbay_fusion_invocation = private
  { run_id : string
  ; target : Fusion_evidence_store.fusion_delivery_target
  ; preset : string
  ; prompt : string
  ; web_tools : bool
  ; roster : Fusion_types.roster
  ; depth : Fusion_types.Fusion_depth.t
  ; trigger : Fusion_types.fusion_trigger
  }

(** Original Patchbay occurrence that publishes this native request's outcome. *)
val terminal_event_id : string -> string

(** Builds a {!patchbay_fusion_invocation} whose [run_id] equals [request_id]
    (validated via {!hex_digest_of_request_id}). *)
val build_invocation :
  request_id:string ->
  patch_id:string ->
  cable_id:string ->
  preset_slug:string ->
  prompt:string ->
  (patchbay_fusion_invocation, string) result

(** Select the configured profile for this Patchbay address while preserving
    the admitted request, target, trigger, and evidence. *)
val with_configured_preset :
  patchbay_fusion_invocation -> Fusion_policy.Validated_preset.t -> patchbay_fusion_invocation

(** Downstream output port of a [fusion:<slug>] module. *)
type emit_port =
  | Emit_settled
  | Emit_degraded

val equal_emit_port : emit_port -> emit_port -> bool
val emit_port_to_string : emit_port -> string
val emit_port_of_string : string -> (emit_port, string) result

(** 3-phase crash-safe receipt FSM state. *)
type receipt_phase =
  | Queued of { event:Patchbay_signal.trigger_envelope; inputs:Patchbay_frozen_input.t list }
  | Dispatched
  | Terminal_pending_emit of
      { port : emit_port
      ; evidence_revision_digest : string
      }
  | Emitted of
      { port : emit_port
      ; evidence_revision_digest : string
      }

val equal_receipt_phase : receipt_phase -> receipt_phase -> bool

(** Persisted receipt binding a deterministic [request_id] to its identity tuple
    and 3-phase FSM state. *)
type receipt =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; preset_slug : string
  ; subject_key : string
  ; input_revision_digest : string
  ; graph : Fusion_seat_graph.t option
  ; source_event : Patchbay_signal.trigger_envelope option
    (** Retained at enqueue through terminal ACK. Existing v1 Queued records
        recover it from their event. Older dispatched/terminal records have
        no observed provenance; their result does not claim a typed subject. *)
  ; subject_inputs : Patchbay_frozen_input.t list
    (** Once dispatched, retain only private inputs for the exact original
        subject until the terminal output is acknowledged. Queued requests
        keep all their inputs in [Queued] and emitted receipts keep none. *)
  ; phase : receipt_phase
  }

val equal_receipt : receipt -> receipt -> bool
val receipt_to_yojson : receipt -> Yojson.Safe.t
val receipt_of_yojson : Yojson.Safe.t -> (receipt, string) result

(** [<masc_dir>/patchbay/fusion-receipts]. *)
val receipts_dir : masc_dir:string -> string

(** [<masc_dir>/patchbay/fusion-receipts/<64-hex>.json], where [<64-hex>] is
    extracted via {!hex_digest_of_request_id} so on-disk receipt filenames never
    contain [':']. *)
val receipt_path :
  masc_dir:string -> request_id:string -> (string, string) result

(** Reads and strictly validates a single receipt file. Returns [Ok None] when
    absent. *)
val read_receipt :
  masc_dir:string -> request_id:string -> (receipt option, string) result

val enqueue_for_graph : graph:Fusion_seat_graph.t option -> masc_dir:string -> patch_id:string -> cable_id:string -> preset_slug:string ->
  subject_key:string -> input_revision_digest:string ->
  inputs:Patchbay_frozen_input.t list -> event:Patchbay_signal.trigger_envelope -> (receipt option, string) result

val enqueue : masc_dir:string -> patch_id:string -> cable_id:string -> preset_slug:string ->
  subject_key:string -> input_revision_digest:string ->
  inputs:Patchbay_frozen_input.t list -> event:Patchbay_signal.trigger_envelope -> (receipt option, string) result
(** Persist the input before offering the job to a worker. [None] means the
    stable request is held by another live writer or worker. Existing input
    is preserved across retries and subsequent changes to source records. *)

val with_run_claim : masc_dir:string -> request_id:string -> (unit -> ('a, string) result) ->
  ('a option, string) result
val request_ids : masc_dir:string -> (string list, string) result

(** Outcome of attempting to acquire a dispatch slot before invoking models. *)
type dispatch_admission =
  | Admit_new_dispatch of receipt
  | Skip_already_emitted of receipt
  | Needs_signal_reemit of
      { receipt : receipt
      ; port : emit_port
      ; evidence_revision_digest : string
      }
  | Interrupted_during_prior_run of receipt

(** Atomically persists [Dispatched] before any model call on first arrival, or
    classifies an existing receipt without re-admitting deliberation. Fails
    closed if an existing receipt's identity tuple disagrees with the inputs. *)
val acquire_dispatch :
  masc_dir:string ->
  patch_id:string ->
  cable_id:string ->
  preset_slug:string ->
  subject_key:string ->
  input_revision_digest:string ->
  (dispatch_admission, string) result

(** Persists [Settled_evidence] to {!Fusion_evidence_store} FIRST, then
    transitions the receipt from [Dispatched] to [Terminal_pending_emit].
    Idempotent on identical retry while still [Terminal_pending_emit]; rejects
    missing or already [Emitted] receipts. *)
val record_settled :
  masc_dir:string ->
  request_id:string ->
  evidence:Fusion_types.deliberation_evidence ->
  (receipt * Fusion_evidence_store.stored_evidence, string) result

(** Persists [Degraded_terminal] to {!Fusion_evidence_store} FIRST, then
    transitions the receipt from [Dispatched] to [Terminal_pending_emit].
    Idempotent on identical retry while still [Terminal_pending_emit]; rejects
    missing or already [Emitted] receipts. *)
val record_degraded :
  masc_dir:string ->
  request_id:string ->
  reason:Fusion_evidence_store.degrade_reason ->
  (receipt * Fusion_evidence_store.stored_evidence, string) result

(** Verifies the referenced evidence file matches its recorded
    [evidence_revision_digest] and transitions [Terminal_pending_emit] to
    [Emitted]. Rejects [Dispatched -> Emitted]; idempotent when already
    [Emitted] with intact evidence. *)
val mark_emitted :
  masc_dir:string -> request_id:string -> (receipt, string) result

(** Downstream signal awaiting emission after crash recovery. By contract
    (RFC §2.4.4), [fusion_run_id] always equals [request_id]
    (["patchbay-fusion:<64-hex>"]). *)
type pending_emission =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; preset_slug : string
  ; subject_key : string
  ; port : emit_port
  ; fusion_run_id : string
  ; evidence_revision_digest : string
  }

val equal_pending_emission : pending_emission -> pending_emission -> bool

(** Scans [<masc_dir>/patchbay/fusion-receipts] in sorted filename order:
    - missing directory returns [Ok []];
    - dotfiles (including [Fs_compat] [.atomic_*.tmp] orphans), non-[.json]
      files (including [*.tmp]), and [*.tmp.json] files are skipped;
    - each [<64-hex>.json] maps back to [request_id = "patchbay-fusion:" ^ hex]
      and verifies the JSON ["request_id"] matches;
    - [Emitted] receipts are skipped;
    - [Terminal_pending_emit] receipts are verified against
      {!Fusion_evidence_store} and returned for re-emission;
    - [Dispatched] receipts first inspect {!Fusion_evidence_store}: if terminal
      evidence was already written before the crash, its true port and digest
      are preserved and promoted to [Terminal_pending_emit]; otherwise
      [Interrupted_unknown_outcome] is written and promoted to
      [Terminal_pending_emit] without re-invoking models. *)
val recover_under_claim : masc_dir:string -> request_id:string -> (pending_emission option, string) result
(** Called while the receiver holds {!with_run_claim} for this request. *)

val recover_all : masc_dir:string -> (pending_emission list, string) result

(** {1 Per-cable Sample & Hold digest ledger} *)

(** Module kinds subject to per-cable Sample & Hold deduplication (RFC §2.4.6). *)
type sample_hold_target =
  | Sh_keeper
  | Sh_group
  | Sh_addon
  | Sh_fusion

val equal_sample_hold_target : sample_hold_target -> sample_hold_target -> bool
val sample_hold_target_to_string : sample_hold_target -> string
val sample_hold_target_of_string : string -> (sample_hold_target, string) result

(** Immutable per-cable digest ledger keyed by [(patch_id, cable_id, subject_key)]. *)
type sample_hold_ledger

val empty_sample_hold : sample_hold_ledger
val sample_hold_size : sample_hold_ledger -> int

val sample_hold_digest_opt :
  sample_hold_ledger ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  (sample_hold_target * string) option

(** Decision emitted when evaluating an incoming cable firing against the
    Sample & Hold ledger. *)
type sample_hold_decision =
  | Forward_and_latch of sample_hold_ledger
  | Suppress_duplicate_stalled

val evaluate_sample_hold :
  sample_hold_ledger ->
  target:sample_hold_target ->
  patch_id:string ->
  cable_id:string ->
  subject_key:string ->
  revision_digest:string ->
  (sample_hold_decision, string) result

val sample_hold_to_yojson : sample_hold_ledger -> Yojson.Safe.t
val sample_hold_of_yojson : Yojson.Safe.t -> (sample_hold_ledger, string) result
