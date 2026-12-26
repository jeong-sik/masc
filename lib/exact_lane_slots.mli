(** The slots of one exact lane as {!Exact_lane_walk} walks them, and the
    visit of each kind.

    RFC exact-lane-walks-one-slot-list sections 3.3 to 3.6. An HTTP slot is
    visited as an AGENT_CORE flow of one candidate, sent under the seat the
    walk took. A CLI slot is visited as one official client one-shot, run
    while the walk holds a seat of the client's account. *)

type t =
  | Http_slot of Runtime_exact_output_registry.selected_slot
  | Cli_slot of
      { runtime_id : string
      ; runtime : Runtime_instance.t option
          (** [None]: no configured runtime holds the id. *)
      }

val of_resolved_lane : Runtime_exact_output_registry.resolved_lane -> t list
(** The lane's slots in the one declared order, HTTP and CLI mixed as the
    registry lists them. A CLI slot's runtime is read here, once. *)

val id : t -> string
val kind : t -> Exact_lane_walk.kind

val window : t -> int option
(** The input window, in tokens, a request to the slot is admitted against:
    an HTTP slot's frozen registry window, a CLI runtime's resolved
    max-context. [None] when the slot declares none. *)
val quota_scope_of : t -> Runtime_quota_window.scope option
val candidate_backpressure_of : t -> Runtime_candidate_backpressure.candidate option

val account_scheduler : Runtime_instance.t -> Llm_provider.Slot_scheduler.t option
(** The seats of an official client runtime's account
    ({!Runtime_official_client_seats}). [None] for an Agent Core runtime, or
    for an account that published no number. *)

val limiting_scheduler : Runtime_instance.t -> Llm_provider.Slot_scheduler.t option
(** What a call of the runtime's client counts against, for a caller that runs
    without a seat when nothing limits the account
    ({!Runtime_official_client_seats.limiting}). *)

val seats : admission_class:Llm_provider.Admission_class.t -> t -> Exact_lane_walk.seats
(** An HTTP slot takes a seat of its endpoint
    ({!Agent_core.Exact_output.target_seats}). A target whose credential
    failed is [Refused_before_seat]: its flow rejects the candidate with that
    credential outcome before any request, so the failure names it. A CLI
    slot takes a seat of its account ({!Runtime_official_client_seats}). A
    CLI slot with no runtime, a runtime that is not an official client, or
    an account that published no seats is [Refused_before_seat], and its
    visit fails without running a client. A wait for a seat queues as
    [admission_class]. *)

(** What a CLI slot is asked: the lane's request written as one prompt. *)
type cli_request =
  { system_prompt : string
  ; prompt : string
  }

type ('accepted, 'rejection) answer =
  | Http_answered of
      { slot_id : string
      ; success : ('accepted, 'rejection) Agent_core.Exact_output.validated_flow_success
      }
  | Cli_answered of
      { runtime_id : string
      ; accepted : 'accepted
      }

type ('rejection, 'record_error) failure =
  | Http_failed of
      { slot_id : string
      ; error : ('record_error, 'rejection) Agent_core.Exact_output.validated_flow_error
      }
      (** The flow ended on a failure that would have advanced to another
          candidate ({!Agent_core.Exact_output.flow_execution_terminal_kind}),
          or the lane rejected its answer. *)
  | Cli_failed of
      { runtime_id : string
      ; failure : Keeper_lane_cli_oneshot.failure
      }
  | Cli_rejected of
      { runtime_id : string
      ; rejection : 'rejection
      }
      (** The client answered one JSON value and the lane rejected it. *)
  | Cli_unfit of { runtime_id : string }
      (** The slot cannot represent the prompt and all its pictures. No
          client was run. *)
  | Cli_seats_unpublished of
      { runtime_id : string
      ; provider_id : string
      }
      (** An official client whose account published no seats, so no
          client was run. *)
  | Http_unfit of
      { slot_id : string
      ; reason : string
      }
      (** The slot's own declaration could not become a flow candidate (a
          blank slot id, or an id the snapshot names twice), so no request
          was sent. This is the slot's fault and not the lane's: the walk
          moves on, as RFC exact-lane-walks-one-slot-list section 3.3 Q1
          requires, because another slot can still serve the request. *)

type ('rejection, 'record_error, 'wait_end) stop =
  | Cli_rerouted of { runtime_id : string; failure : Keeper_lane_cli_oneshot.failure }
      (** The guarded turn was dispatched. No other seat may be requested. *)
  | Http_unstartable of
      { slot_id : string
      ; reason : string
      }
      (** masc could not give the slot's flow an identity, so no request was
          sent. Masc's own failure ends the walk (section 3.3 Q1). *)
  | Http_stopped of
      { slot_id : string
      ; error : ('record_error, 'rejection) Agent_core.Exact_output.validated_flow_error
      }
      (** The flow stopped on masc's own failure: a record callback, a
          replayed flow, or an identity it could not allocate. *)
  | Record_failed of 'record_error
      (** The lane failed to record a CLI visit, the end of a failed one, or
          a move to the next slot. *)
  | Wait_ended of 'wait_end
      (** The lane's [await_stop] returned this while the walk waited for a
          seat. The question ended, and nothing failed. *)

type no_wait_end = |
(** What [await_stop] returns in a walk that was given none. *)

val rests : ('rejection, 'record_error) failure -> bool
(** [true] when the failure is a refusal of the account's standing, which
    says nothing about the request: every HTTP candidate the flow visited
    refused so ({!Agent_core.Exact_output.flow_execution_binding_standing}),
    or the client refused so ({!Keeper_lane_cli_oneshot.refused_for_binding_rest}).

    A slot the walk could not send to does not rest, because nothing was
    asked of its account: [Http_unfit], [Cli_unfit], [Cli_seats_unpublished],
    and a CLI slot with no runtime or one that is not an official client. A
    walk that passed one never ends [Every_slot_resting], so such a lane
    reads as failing, not as waiting for its accounts. *)

type ('accepted, 'rejection, 'record_error, 'wait_end) walk_result =
  ( t
    , ('accepted, 'rejection) answer
    , ('rejection, 'record_error) failure
    , ('rejection, 'record_error, 'wait_end) stop )
    Exact_lane_walk.walk_result

type cli_model_guard
(** One guard for one walk. Observations never survive a request. *)

val guard_cli_model : string -> cli_model_guard
val note_model_refusal : cli_model_guard -> string -> Fusion_official_client.model_refusal -> unit
val selection_unavailable : cli_model_guard -> string -> bool

(** Walk [slots] with {!Exact_lane_walk.walk}, ordering at [Eio.Time.now clock].

    {b HTTP visit.} A flow of the one candidate is sent with [messages] and
    [requirement] under the seat the walk took, with the lane's
    measurement and dispatch callbacks and [validate_http]. Its outcome is
    recorded on the slot's frozen runtime observation
    ({!Runtime_exact_lane_backpressure.execute_flow_once}). A flow that ended on a
    failure another candidate could have served moves on; one that ended
    on masc's own failure stops the walk. A slot that could not become a
    flow candidate at all is [Http_unfit] and the walk moves on.

    {b CLI visit.} Without [cli_request] no CLI slot is visited: the CLI
    slots take no seat and the HTTP slots wait for theirs in line. A walk no
    HTTP slot answered then passes each CLI slot as [Cli_unfit], after the
    HTTP slots. When [cli_images] is nonempty, only official clients with
    effective image input take part. Other CLI slots are passed as [Cli_unfit].
    The default runner sends the ordered pictures with the one prompt.
    [cli_model_guard] pins the model. A reroute stops the visit before
    waiting for another seat. An injected [runner] must already be bound
    to the pictures and report refusals to the same guard.
    [before_cli_visit] records the visit. The runtime selected for the seat
    stays the dispatch target even across a reload. It runs once and
    [validate_cli] reads its JSON value. The official client publishes the
    original typed result before returning. The walk records a refusal
    or an answer itself only for an injected runner. A shared quota does
    not become an additional candidate throttle on the default path.

    [on_failed] hears that a slot failed while others remain, and
    [on_advance] records the move once the next seat is held, as in
    {!Exact_lane_walk.walk}. [await_stop] ends a wait for a seat there: the
    walk stops with [Wait_ended] of what it returned.

    {b Capture.} Inside a run's {!Exact_lane_slot_capture.with_capture},
    each flow and each client run is recorded as the walks before this one
    recorded them, and so is a slot the walk passes: a full HTTP slot as a
    candidate passed for its seats, a held CLI slot as the one-shot's held
    refusal. Outside a capture nothing is recorded. *)
val walk
  :  ?runner:Keeper_lane_cli_oneshot.runner
  -> ?cli_model_guard:cli_model_guard
  -> ?cli_images:Fusion_official_client.image_input list
  -> ?await_stop:(unit -> 'wait_end)
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> clock:_ Eio.Time.clock
  -> base_dir:string
  -> admission_class:Llm_provider.Admission_class.t
  -> messages:Llm_provider.Types.message list
  -> requirement:Agent_core.Exact_output.output_requirement
  -> cli_request:cli_request option
  -> before_measurement_dispatch:
       (Agent_core.Exact_output.flow_measurement_receipt -> (unit, 'record_error) result)
  -> on_measurement_terminal:
       (Agent_core.Exact_output.flow_measurement_receipt -> (unit, 'record_error) result)
  -> before_dispatch:
       (Agent_core.Exact_output.flow_attempt_receipt -> (unit, 'record_error) result)
  -> validate_http:
       (Agent_core.Exact_output.flow_success
        -> ('accepted, 'rejection) Agent_core.Exact_output.semantic_verdict)
  -> validate_cli:(Yojson.Safe.t -> ('accepted, 'rejection) result)
  -> before_cli_visit:(runtime_id:string -> (unit, 'record_error) result)
  -> on_failed:(failed:('rejection, 'record_error) failure -> (unit, 'record_error) result)
  -> on_advance:
       (failed:('rejection, 'record_error) failure -> next:t -> (unit, 'record_error) result)
  -> t list
  -> ('accepted, 'rejection, 'record_error, 'wait_end) walk_result
