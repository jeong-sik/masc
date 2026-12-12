(** Carries one [in.act:<action_id>] dispatch through the receipt ledger of
    {!Patchbay_addon_chain}.

    The three calls to the Lane add-on runtime arrive as {!lane}, so this
    module reads and writes only the receipt files. The host supplies the real
    calls and runs the functions for one [request_id] one after another.

    @stability Evolving *)

(** Why [Act] returned no worker receipt. *)
type act_error =
  | Worker_unavailable
      (** The worker retired before admission. Lane still has no receipt. *)
  | Act_refused of string
      (** The worker does not hold the request: the Lane add-on runtime turned
          it down before storing it. *)
  | Act_failed of string
      (** Whether the worker holds the request is not known. *)

(** The Lane add-on runtime as this module uses it. *)
type lane =
  { ready_instances : unit -> string list
      (** Selected for the requested port by the Lane owner. An initializing
          worker cannot accept an Act, even while present in inventory. *)
  ; act : Yojson.Safe.t -> (Yojson.Safe.t, act_error) result
      (** Sends the closed [Act] argument object and returns the worker's
          receipt JSON. *)
  ; action_status :
      instance_id:string ->
      request_id:string ->
      (Yojson.Safe.t option, string) result
      (** The worker's receipt JSON for one request, [None] when that instance
          holds no such request. *)
  }

(** One [Trigger_addon_act] effect. [request_id] is the engine's. *)
type request =
  { request_id : string
  ; patch_id : string
  ; cable_id : string
  ; run_id : string
  ; installation_id : string
  ; action_id : string
  ; subject_key : string
  ; subject_ref : Patchbay_first_class.payload_ref option
      (** The pointer in [refs] that names [subject_key], as
          [Patchbay_engine.subject_pointer] chose it from the input event. *)
  ; input_revision_digest : string
  ; input_causes : Patchbay_causes.causal_root list
  ; source_event_id : string
  ; refs : Patchbay_first_class.payload_ref list
  }

(** Where a dispatch stands after a call. *)
type progress =
  | Waiting_on_worker of Patchbay_addon_chain.chain_receipt
      (** The worker holds the request and has not finished it. *)
  | Owes_completed_signal of
      { receipt : Patchbay_addon_chain.chain_receipt
      ; out_jack : Patchbay_first_class.out_jack
      ; output_ref : Patchbay_first_class.payload_ref
      }
      (** The action is confirmed. The host publishes [output_ref] from
          [out_jack], then calls {!Patchbay_addon_chain.mark_emitted}. *)
  | Closed of Patchbay_addon_chain.chain_receipt
      (** The receipt is [Emitted]: its signal went out, or the dispatch was
          aborted and nothing is published. *)

(** Why the engine still owns the request. *)
type refusal =
  | No_live_instance
      (** No worker is ready for this executor yet. A starting instance
          does not acquire a dispatch receipt. *)
  | Ambiguous_instances of string list
  | Request_target_conflict

val matches_receipt : request -> Patchbay_addon_chain.chain_receipt -> bool
(** The receipt under the request ID must also name this operation's target
    and input. The initial worker can be replaced only before admission. *)

type dispatch_result =
  | Dispatched of progress
  | Not_dispatched of refusal

(** Starts the dispatch, or continues the one its [request_id] already names.

    With no receipt, asks [ready_instances] and goes ahead only when exactly one ready
    instance belongs to the add-on: the receipt is written fixed to that
    instance, then [Act] is sent. A refused [Act], or a request body that could
    not be built, closes the receipt as aborted. [Act_failed] is an [Error] and
    leaves the receipt [Preparing_dispatch] for {!advance_request}.

    If Lane confirms [Worker_unavailable], [Waiting_for_worker] preserves
    the request for another selection. All other recorded attempts can
    only query their recorded instance. *)
val dispatch :
  ?inputs:Patchbay_frozen_input.t list ->
  masc_dir:string -> lane:lane -> request -> (dispatch_result, string) result

(** Moves the receipt of [request_id] as far as the worker's current answer
    allows. [Ok None] when absent or still awaiting admission.

    A worker that holds no such request closes the receipt as aborted: before
    the worker answered, because the request never reached it; after, because
    its outcome can no longer be read. Neither is sent again. *)
val advance_request :
  masc_dir:string ->
  lane:lane ->
  request_id:string ->
  (progress option, string) result
