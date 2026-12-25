(** Carries one [in.act:<action_id>] dispatch through the receipt ledger of
    {!Patchbay_addon_chain}.

    The three calls to the Lane add-on runtime arrive as {!lane}, so this
    module reads and writes only the receipt files. The host supplies the real
    calls and runs the functions for one [request_id] one after another.

    @stability Evolving *)

(** Why [Act] returned no worker receipt. *)
type act_error =
  | Worker_unavailable
      (** The instance stopped before it took the request: the Lane add-on
          runtime stored nothing for it. *)
  | Act_refused of string
      (** The worker does not hold the request: the Lane add-on runtime turned
          it down before storing it. *)
  | Act_failed of string
      (** Whether the worker holds the request is not known. *)

(** The Lane add-on runtime as this module uses it. *)
type lane =
  { live_instances : run_id:string -> installation_id:string -> string list
      (** The ids of the instances that one declaration runs in one world, in
          order. *)
  ; act : Yojson.Safe.t -> (Yojson.Safe.t, act_error) result
      (** Sends the closed [Act] argument object and returns the worker's
          receipt JSON. *)
  ; action_status :
      instance_id:string ->
      request_id:string ->
      (Yojson.Safe.t Patchbay_addon_chain.lane_reading, string) result
      (** What the Lane's store shows for one request under one instance:
          the receipt JSON when it holds one. *)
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
  ; input_revision_digest : string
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
      ; settled_at : float
          (** When the outcome was recorded: the time the completion
              happened, however late it is published. *)
      }
      (** The action is confirmed. The host publishes [output_ref] from
          [out_jack], then calls {!Patchbay_addon_chain.mark_emitted}. *)
  | Closed of Patchbay_addon_chain.chain_receipt
      (** The receipt is [Emitted]: its signal went out, or the dispatch was
          aborted and nothing is published. *)

(** Why no [Act] reached a worker (RFC rule 3). *)
type refusal =
  | No_live_instance
      (** No live instance belongs to the add-on, and no receipt was written.
          Or the one that was chosen stopped before it took the request
          ({!Worker_unavailable}), and the receipt closed as aborted. *)
  | Ambiguous_instances of string list
      (** More than one live instance belongs to the add-on. No receipt was
          written. *)

type dispatch_result =
  | Dispatched of progress
      (** No receipt named the request. One was written and [Act] was sent. *)
  | Continued of progress
      (** A receipt already named the request. Nothing was sent again. *)
  | Not_dispatched of refusal

(** Starts the dispatch, or continues the one its [request_id] already names.

    With no receipt, asks for the live instances and goes ahead only when
    exactly one belongs to the add-on (RFC rule 3): the receipt is written fixed to that
    instance, then [Act] is sent. A refused [Act], or a request body that could
    not be built, closes the receipt as aborted. So does
    {!Worker_unavailable}, which answers [Not_dispatched No_live_instance].
    [Act_failed] is an [Error] and leaves the receipt [Preparing_dispatch] for
    {!advance_request}.

    With a receipt, neither the live instances nor [Act] are asked again: the
    recorded instance is asked for its status.

    [now] is when the call began. An outcome this call records is dated by
    it, which is no later than the outcome was written. *)
val dispatch :
  masc_dir:string ->
  now:float ->
  lane:lane ->
  request ->
  (dispatch_result, string) result

(** Moves the receipt of [request_id] as far as the worker's current answer
    allows. [Ok None] when no receipt exists.

    A Lane that holds no receipt for the request closes the chain receipt
    as aborted, and the request is not sent again. Before the worker
    answered, the request never reached it when the instance's record is on
    disk, and its outcome is unknown when that record is gone too. After
    the worker answered, its outcome can no longer be read. *)
val advance_request :
  masc_dir:string ->
  now:float ->
  lane:lane ->
  request_id:string ->
  (progress option, string) result
