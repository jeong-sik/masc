(** Runs a patch cable's [in.act:<action_id>] on the Lane add-on runtime and
    publishes the [out.action_completed:<action_id>] it owes.

    {!Patchbay_addon_driver} walks the receipt ledger. This module gives it
    the three real Lane calls, runs every ledger call one after another, and
    publishes the completed signal through [emit].

    Each function reports a failure in the log and returns: the receipt on
    disk keeps what is still owed, and {!recover} or the next {!settle} picks
    it up.

    @stability Evolving *)

(** Publishes one envelope to the enabled patches. *)
type emit = Patchbay_signal.trigger_envelope -> (unit, string) result

val requester : string
(** The requester name every patchbay [Act] carries in the worker's receipt. *)

val dispatch_act :
  config:Workspace.config -> emit:emit -> Patchbay_addon_driver.request -> unit
(** Hands one [Trigger_addon_act] to the add-on's live worker. Nothing is sent
    unless exactly one live instance belongs to the add-on. When the worker
    answers with a finished action, the completed signal is published before
    this returns. *)

val settle : config:Workspace.config -> emit:emit -> request_id:string -> unit
(** Reads the worker's answer for a request sent earlier and moves its receipt
    as far as that answer allows. A confirmed action publishes its completed
    signal once and closes the receipt. A request with no receipt is left
    alone. *)

val recover : config:Workspace.config -> emit:emit -> unit
(** {!settle} for every receipt a stopped server left open. A request the
    worker never received, or whose outcome can no longer be read, is closed
    as aborted and is not sent again. *)
