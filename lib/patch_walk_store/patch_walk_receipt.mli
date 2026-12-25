(** The walk receipt: one per [(patch_id, walk_id, event_id)], moved by
    the steps of [Patch_walk_laws.receipt_next] (RFC §3.5, §3.11).

    [Claimed] → [Settled] → [Emitted]. Each step reads the current receipt
    and writes the next one as one compare-and-set: the step is taken only
    when [receipt_next] answers the stage the step writes, and it is
    serialised with every other step of this process. The claim publishes
    the receipt with rename-noreplace, so of any number of claims of one key,
    across processes too, one writes [Claimed]; the others read what is
    there and run nothing.

    A step writes the next receipt to a temporary file and renames it over
    the old one. A write that fails before the rename is an [Io] error and
    leaves the old receipt in place. A write whose rename happened and whose
    folder sync then failed counts as done: the step returns as if the sync
    had passed, because the new receipt is what every later read finds.
    Only its survival of a power loss is not promised.

    A time that is not a finite number is [Bad_input], and nothing is
    written. *)

module R = Patch_walk_receipt_record

(** What a claim found. Only [Admitted] runs the walk. *)
type admission =
  | Admitted of R.t
      (** This call wrote [Claimed], naming this process's
          {!Patch_walk_incarnation}. *)
  | Already_claimed of R.t
      (** Claimed before: a take is running, or a stopped server left it
          for {!Patch_walk_restart.on_restart}. *)
  | Settled_awaiting_emit of R.t
  | Already_emitted of R.t

(** Takes the key. An existing receipt is never taken again, whatever
    policy or input the new claim brings. A receipt stored under the key's
    file that names another key is [Identity_mismatch]. An input whose
    subject or text is blank is [Bad_input]. *)
val claim :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  policy:Patch_walk_key.policy ->
  input:R.input ->
  now:float ->
  (admission, Patch_walk_store_error.t) result

(** [Claimed] → [Settled] with every recipient pending. An [Answered] result
    must name an answer already in {!Patch_walk_answer_store} for this key,
    written for the claim's input revision and policy; it is read and its
    digest checked before the receipt is written. Refuses a blank
    [wiring_rev] and a recipient listed twice. *)
val settle :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  result:R.walk_result ->
  recipients:string list ->
  wiring_rev:string ->
  now:float ->
  (R.t, Patch_walk_store_error.t) result

type send_plan =
  { receipt : R.t
  ; send_now : string list
      (** Recipients to send to, in settled order. Each stays pending until
          {!record_send}. *)
  }

(** Asks [Patch_walk_laws.decide_send] for every settled recipient, with
    [allowed] = whether it is in [allowed_now]. A recipient that is not sent
    to takes the status the decision names, so one no longer allowed ends
    undeliverable. Only recipients the receipt settled with are considered.
    A nonempty plan checks the stored answer against the claim again.
    Closing revoked routes requires no answer read. *)
val plan_sends :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  allowed_now:string list ->
  (send_plan, Patch_walk_store_error.t) result

(** Records a send to a pending recipient: its status becomes
    [Patch_walk_laws.status_after_send result]. A recipient the receipt did
    not settle with is [Unknown_recipient]; one that is not pending is
    [Recipient_not_pending]. *)
val record_send :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  recipient:string ->
  Patch_walk_laws.send_result ->
  (R.t, Patch_walk_store_error.t) result

(** [Settled] → [Emitted]. The step carries the recipient statuses read
    from the stored receipt, so it is refused while one is pending. *)
val mark_emitted :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  now:float ->
  (R.t, Patch_walk_store_error.t) result

val read :
  masc_dir:string ->
  Patch_walk_key.t ->
  (R.t option, Patch_walk_store_error.t) result

(** The receipt stored under a key's {!Patch_walk_key.digest}, checked to name
    a key with that digest. *)
val read_by_digest :
  masc_dir:string ->
  Agent_core_sha256.t ->
  (R.t option, Patch_walk_store_error.t) result

(** The answer a [walk_result] pointer names: [receipt_id] is the walk
    receipt's id ({!Patch_walk_key.receipt_id}) and [digest] the digest of
    the answer file, both as the pointer spells them. The file is read as
    {!Patch_walk_answer_store.read}
    reads it. [None] when no receipt has the id, when the receipt is not
    settled with the answer of that digest, whatever other files its key
    holds, or when that answer's file is gone. An id that is no receipt id is
    [Bad_input]. *)
val read_pointed_answer :
  masc_dir:string ->
  receipt_id:string ->
  digest:string ->
  (Patch_walk_answer_store.answer option, Patch_walk_store_error.t) result
