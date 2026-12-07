(** One durable Board candidate judged by one walk over the Board judgment
    lane.

    MASC owns the immutable Board input, the strict domain decoder and the
    durable callbacks. The shared walk ({!Exact_lane_slots.walk}) orders the
    lane's slots, takes their seats and calls one slot per step, HTTP and CLI
    alike (RFC exact-lane-walks-one-slot-list). This interface exposes no
    receipt phase or dispatch count. *)

type setup_error =
  | Network_unavailable
  | Candidate_not_pending
  | Prompt_contract_unavailable of string
  | Registry_fenced
      (** A runtime configuration write held the registry while this setup
          read it. Closing that write wakes every
          {!Runtime_exact_output_registry.subscribe_lane_changes} consumer. *)
  | Registry_unavailable
  | Lane_unavailable
  | Lane_resolved_without_slots

(** Why a walk stopped before it passed every slot: masc failed to record its
    own fact (RFC exact-lane-walks-one-slot-list 3.3 Q1). *)
type 'callback_error stop =
  | Flow_replayed
      (** An HTTP slot's flow had already started: a concurrent duplicate
          reached it. *)
  | Flow_bookkeeping_failed
      (** An HTTP slot's flow could not establish its own bookkeeping, or
          masc could not give the flow an identity. *)
  | Record_failed of 'callback_error
      (** The caller did not record the bind before a visit, or the move to
          the next slot. *)

type 'callback_error execution_error =
  | Lane_exhausted of
      { standing : Exact_lane_walk.standing
          (** The walk's own: [Every_slot_resting] when every slot it passed
              was held, full, or refused for its account's standing. *)
      ; detail : string
      }
      (** No slot answered. A rejected answer is the failure of its slot,
          and the walk moved on from it. *)
  | Walk_stopped of
      { stop : 'callback_error stop
      ; detail : string
      }

type prepared

val lane_id : string

val terminal_of_stopped_flow
  :  callback_error_to_string:('callback_error -> string)
  -> slot_id:string
  -> 'callback_error Agent_core.Exact_output.flow_execution_error
  -> 'callback_error execution_error
(** How a walk reads that stopped on the flow of HTTP slot [slot_id]: a
    replayed flow, a bookkeeping failure, or a record the caller did not
    write. The closed input and output variants make a new flow terminal a
    compile-time classification request. The [detail] is the flow's own
    sentence ({!Agent_core.Exact_output.flow_execution_error_to_string} with
    [callback_error_to_string]), so a failed callback keeps its cause. *)

val error_detail : 'callback_error execution_error -> string
(** The durable-record sentence for a lane terminal: what the walk saw at
    each slot. The run record's [detail] field and the Blocked partition
    reason quote the same words. No caller branches on it. *)

(** Snapshot only an effective resumable pending candidate. Quarantined and
    requeue-requested candidates are not executable; a durably requeued pending
    candidate is executable through the same walk as a normal pending one. *)
val prepare :
  base_path:string ->
  net:Eio_context.eio_net option ->
  Keeper_board_attention_candidate.candidate ->
  (prepared, setup_error) result
(** Render the judgment prompt and read the lane's slots once. Missing network
    context fails before any slot is read. *)

val execute :
  ?cli_runner:Keeper_lane_cli_oneshot.runner ->
  clock:_ Eio.Time.clock ->
  callback_error_to_string:('callback_error -> string) ->
  before_visit:
    (Keeper_board_attention_partition.visit -> (unit, 'callback_error) result) ->
  on_advance:
    (left:Keeper_board_attention_partition.slot ->
     next:Keeper_board_attention_partition.slot ->
     (unit, 'callback_error) result) ->
  prepared ->
  ( Keeper_board_attention_candidate.judgment
  , 'callback_error execution_error )
  result
(** Ask Jev first when the lane declares an HTTP slot, then walk the prepared
    slots once. [before_visit] binds a slot before the walk calls it: an HTTP
    slot with its flow's receipt before dispatch, a CLI slot before its client
    ([cli_runner], default the real client) runs. [on_advance] records the
    move from a failed slot to the next one the walk calls. An [Error] from
    either stops the walk as [Record_failed], and the slot is not called. The
    run record is closed after the walk and names the slot that answered, the
    one the walk stopped at, or the last one it called. Cancellation is not
    caught. The caller's durable progress is the sole terminalization
    authority; a [Bound] or [Advancing] row a cancellation leaves returns to
    [Ready] only through the next process-start recovery. *)
