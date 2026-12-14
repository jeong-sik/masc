(** Runs a patch cable's [in.act:<action_id>] on the Lane add-on runtime and
    publishes the [out.action_completed:<action_id>] it owes, and publishes
    [out.<output_id>] when an add-on commits an observation.

    {!Patchbay_addon_driver} walks the receipt ledger. This module gives it
    the three real Lane calls, runs every ledger call one after another, and
    publishes the completed signal through [emit].

    Each function reports a failure in the log and returns: the receipt on
    disk keeps what is still owed. A completed signal that was not published
    stays owed: the next {!publish_owed}, or a {!settle} that reads its
    receipt, publishes it. {!recover} settles every open receipt it can read
    again at the next start.

    @stability Evolving *)

(** Publishes one envelope to the enabled patches. [happened_at] is when the
    action settled, as its receipt recorded it. [Ok] once the routing pass is
    done; the receipt is then marked sent. After an [Error] the signal waits
    for the next {!publish_owed}. *)
type emit =
  happened_at:float ->
  Patchbay_signal.trigger_envelope ->
  (unit, string) result

val requester : string
(** The requester name every patchbay [Act] carries in the worker's receipt. *)

(** What became of an [Act] dispatch, for both the passage record and whether a
    kept source holds its row on refusal. *)
type act_outcome =
  | Act_delivered of { row_id : string }
  | Act_already_held of { row_id : string }
  | Act_not_delivered of Patchbay_passage.not_delivered
  | Act_aborted of string
      (** The worker refused the action or the request could not be built, and
          the receipt is already closed as aborted. *)
  | Act_retryable_refusal of string
      (** A receipt read or write, outbound preflight, or runtime failure that
          may clear on a later pass. *)

val dispatch_act :
  config:Workspace.config ->
  emit:emit ->
  event:Patchbay_signal.trigger_envelope ->
  Patchbay_addon_driver.request ->
  act_outcome
(** Hands one [Trigger_addon_act] to the add-on's live worker. Nothing is sent
    unless exactly one live instance belongs to the add-on. When the worker
    answers with a finished action, the completed signal is published before
    this returns.

    [event] is the event the request was made for. An action that one of the
    installation's webhook ports declares is posted by the host
    ({!Patchbay_webhook_outbound}) and the package's worker is not called.
    When [event] is a Fusion ending, the post also carries the result the
    Fusion host recorded for it; a result that cannot be read refuses the
    request before it takes a receipt.

    The answer is what became of the request, for the passage record and
    kept-row retry:
    - [Act_delivered] with the request id: a receipt was written and [Act] was
      sent.
    - [Act_already_held] with the request id: a receipt already named the
      request, so nothing was sent again.
    - [Act_aborted]: the worker refused the action or the request could not be
      built, and the receipt is already closed as aborted.
    - [Act_retryable_refusal]: the Fusion result a webhook post carries could
      not be read, or the receipt/dispatch call failed. A call that failed may
      still have reached the worker; the receipt settles which.
    - [Act_not_delivered]: [Addon_not_live] or [Addon_ambiguous]. *)

val settle : config:Workspace.config -> emit:emit -> request_id:string -> unit
(** Reads the worker's answer for a request sent earlier and moves its receipt
    as far as that answer allows. A confirmed action publishes its completed
    signal, read from its receipt as it stands then, and the receipt closes
    once [emit] answers [Ok]. One signal is published by one fiber at a time.
    A request with no receipt is left alone. A settle that fails before the
    completed signal is owed is logged, and the next start settles the
    receipt again. *)

val publish_outputs :
  emit:(Patchbay_signal.trigger_envelope -> unit) ->
  run_id:string ->
  installation_id:string ->
  instance_id:string ->
  seq:int ->
  output_ids:string list ->
  unit
(** Publishes [addon:<run_id>/<installation_id>.out.<output_id>] for each of
    [output_ids] of one committed observation. Each carries one [addon_output]
    pointer whose revision names the commit: the digest of [instance_id] and
    [seq], so every output of one commit shares it and the next commit is a
    new revision. An output whose name no jack can hold is skipped. The signal
    is sent once, with no receipt: one lost to a stopped server is not sent
    again. *)

val recover : config:Workspace.config -> emit:emit -> unit
(** {!settle} for every receipt a stopped server left open. A request the
    worker never received, or whose outcome can no longer be read, is closed
    as aborted and is not sent again. A receipt that cannot be read is logged
    and left as it is until the next start. *)

val publish_owed : config:Workspace.config -> emit:emit -> unit
(** Publishes each completed signal this server knows is still owed: one
    that failed, was cancelled, or is waiting for a patch to be read. One
    being published now is left to the fiber publishing it. It reads no
    receipt when none is owed, and asks no worker: an owed signal's action
    has already settled. *)
