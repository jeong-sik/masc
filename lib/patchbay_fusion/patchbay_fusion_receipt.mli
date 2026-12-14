(** Deterministic Patchbay Fusion request id, 3-phase crash-safe receipt FSM,
    and recovery (RFC §2.4).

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
    as the invocation's [run_id], {!Fusion_evidence_store} [<run_id>], and
    [Fusion_run_ref.id] — a second [run_id] is never minted.

    @stability Evolving *)

(** Schema version stamped onto persisted receipt JSON. *)
val schema_version : int

(** Fixed prefix prepended to every Patchbay Fusion [request_id]
    (["patchbay-fusion:"]). *)
val request_id_prefix : string

(** Validates that [request_id] has the canonical form
    ["patchbay-fusion:<64-lowercase-hex>"] and returns the 64-character hex
    digest used as the colon-free receipt filename stem. *)
val hex_digest_of_request_id : string -> (string, string) result

(** The id of the event a finished deliberation publishes. The same request
    always gives the same id, so the event sent again names
    the row a receiver already took for it. *)
val finished_event_id : request_id:string -> (string, string) result

(** Provably injective length-prefixed framing ([Printf.sprintf "%d:%s"]
    concatenated across all segments). *)
val len_prefixed : string list -> string

(** Deterministic [request_id] — also used verbatim as the invocation's [run_id],
    {!Fusion_evidence_store} [<run_id>], and [Fusion_run_ref.id] (RFC §2.4.4):
    ["patchbay-fusion:" ^ sha256_hex (len_prefixed [patch_id; cable_id;
    preset_slug; subject_key; event_id])]. [event_id] is the id of the event
    the cable carried: the same event names the same request, and a later
    event about the same subject names another. Rejects empty or
    whitespace-only segments. *)
val make_request_id :
  patch_id:string ->
  cable_id:string ->
  preset_slug:string ->
  subject_key:string ->
  event_id:string ->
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
  | Dispatched
  | Terminal_pending_emit of
      { port : emit_port
      ; evidence_revision_digest : string
      ; ended_at : float
          (** Unix seconds when the end was first recorded. A later publish
              of the same end names this time, so the Keeper queues are read
              back to the first attempt and a row already put is not put
              again. *)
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
  ; event_id : string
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

(** Outcome of attempting to acquire a dispatch slot before invoking models. *)
type dispatch_admission =
  | Admit_new_dispatch of receipt
  | Skip_already_emitted of receipt
  | Needs_signal_reemit of
      { receipt : receipt
      ; port : emit_port
      ; evidence_revision_digest : string
      ; ended_at : float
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
  event_id:string ->
  (dispatch_admission, string) result

(** Persists [Settled_evidence] to {!Fusion_evidence_store} FIRST, then
    transitions the receipt from [Dispatched] to [Terminal_pending_emit].
    Idempotent on identical retry while still [Terminal_pending_emit]; rejects
    missing or already [Emitted] receipts. [now] becomes [ended_at] when this
    call records the end; an identical retry keeps the first time. *)
val record_settled :
  masc_dir:string ->
  now:float ->
  request_id:string ->
  evidence:Fusion_types.deliberation_evidence ->
  (receipt * Fusion_evidence_store.stored_evidence, string) result

(** Persists [Degraded_terminal] to {!Fusion_evidence_store} FIRST, then
    transitions the receipt from [Dispatched] to [Terminal_pending_emit].
    Idempotent on identical retry while still [Terminal_pending_emit]; rejects
    missing or already [Emitted] receipts. [now] becomes [ended_at] as for
    {!record_settled}. *)
val record_degraded :
  masc_dir:string ->
  now:float ->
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
  ; ended_at : float  (** The receipt's [ended_at]. *)
  }

val equal_pending_emission : pending_emission -> pending_emission -> bool

type recovered =
  { owed : pending_emission list
      (** The signals the receipts still owe, in filename order. *)
  ; unread : (string * string) list
      (** A request id whose receipt was not recovered, and why. The receipt
          is left as it is. *)
  }

(** Scans [<masc_dir>/patchbay/fusion-receipts] in sorted filename order:
    - missing directory returns nothing owed and nothing unread;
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
      [Terminal_pending_emit] without re-invoking models;
    - a receipt that cannot be opened, does not parse, does not name its own
      file, or names evidence that does not verify is listed in [unread], and
      the scan goes on to the next: one such receipt answers for its own
      event only.

    A receipt this scan promotes is dated [now]: no signal for it went out
    before.

    [Error] when the directory itself cannot be listed. *)
val recover_all : masc_dir:string -> now:float -> (recovered, string) result
