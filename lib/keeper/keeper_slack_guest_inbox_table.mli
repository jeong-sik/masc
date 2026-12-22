(** The state of a Keeper's Slack guest inbox, built from its rows (RFC
    a-keeper-answers-its-slack-guests §3.2). Pure: no file, no clock.

    The table answers what claims, order, the server start and thread joining
    ask: each message's state, the unfinished messages of each conversation
    in the order they were received, the runs that claimed, and the threads
    guests called the Keeper in. It is derived from every row of the inbox,
    never from a tail window, and a row is taken into it only when the
    transition matrix allows it. *)

module Line = Keeper_slack_guest_inbox_line

(** One [claimed] row: the message, the run that wrote it, and the row's
    place in the inbox. Every later write about the message names it, and is
    refused unless it is the claim that holds the message now. *)
module Claim : sig
  type t

  val event_id : t -> Line.Event_id.t
  val run_id : t -> Line.Run_id.t
  val equal : t -> t -> bool
end

(** A claim given back with [released]. *)
type release =
  { released_by : Line.Run_id.t  (** The run whose claim it was. *)
  ; received_before : int
        (** How many [received] rows the inbox had then. The same run takes
            the message again only after a newer one. *)
  }

type state =
  | Received
  | Claimed of Claim.t
  | Released of release
  | Acting of Claim.t  (** The walk of this claim acted. *)
  | Answering of Claim.t  (** This claim is sending the answer. *)
  | Answered
  | Failed

val state_equal : state -> state -> bool
val state_to_string : state -> string

(** One message. *)
type entry =
  { received : Line.received
  ; state : state
  ; order : int  (** Its place among the [received] rows, from 0. *)
  }

(** The (current state, row) pair the matrix refuses. [from] is [None] when
    the event has no [received] row. *)
type illegal_transition =
  { event_id : Line.Event_id.t
  ; from : state option
  ; line : Line.kind
  }

val illegal_transition_to_string : illegal_transition -> string

type apply_error =
  | Illegal of illegal_transition
  | Foreign_keeper of
      { event_id : Line.Event_id.t
      ; engine_name : string  (** The Keeper the row's conversation names. *)
      }
      (** A [received] row for another Keeper's conversation. *)

val apply_error_to_string : apply_error -> string

type t

(** No message. [engine_name] is the Keeper whose inbox this is. *)
val empty : engine_name:string -> t

(** Takes one row when the transition matrix allows it. Every (state, row)
    pair is decided: [received] only for a new event; [claimed] only for a
    message {!claimable} by the row's run; [released] and [acting] only after
    [claimed]; [answering] after [claimed] or [acting]; [answered] only after
    [answering]; [failed] after [claimed], [acting] or [answering]. *)
val apply : t -> Line.t -> (t, apply_error) result

val find : t -> Line.Event_id.t -> entry option

(** A write named [claim], but the message is not held by it. [current] is
    [None] when the inbox has no such event. *)
type stale_claim =
  { claim : Claim.t
  ; current : state option
  }

val stale_claim_to_string : stale_claim -> string

(** The message, when [claim] holds it: its state is [Claimed], [Acting] or
    [Answering] with that very claim. *)
val holding : t -> Claim.t -> (entry, stale_claim) result

(** [run_id] may take the message: it is received; or released by another
    run, or by [run_id] before a newer [received] row; or claimed by another
    run, whose claim ended with that run. A message that acted is never
    taken again. *)
val claimable : t -> run_id:Line.Run_id.t -> entry -> bool

(** The oldest claimable message that is first among its conversation's
    unfinished messages. A conversation whose first unfinished message is
    not claimable gives nothing. *)
val next_claim : t -> run_id:Line.Run_id.t -> entry option

(** {!next_claim} taken by [run_id]: the [claimed] row to write, the table
    with it, and the claim it makes. *)
type claim_taken =
  { line : Line.t
  ; table : t
  ; claim : Claim.t
  ; received : Line.received
  }

val take_next : t -> run_id:Line.Run_id.t -> claim_taken option

(** The unfinished messages a start of a new run finds, each in received
    order. *)
type restart =
  { rerunnable : entry list  (** Not acted: the next claims take them. *)
  ; notify : entry list
        (** Acted and unfinished: closed with a notice to the guest. *)
  ; close_silently : entry list
        (** Last row [answering]: closed without a word, so an answer is
            never sent twice. *)
  }

(** A start named a run that already claimed in this inbox. *)
type restart_refusal = Run_seen of Line.Run_id.t

val restart_refusal_to_string : restart_refusal -> string

(** What a start of [run_id] closes and leaves. A run id a [claimed] row
    names is refused: its rows would look like the new run's own work. *)
val restart : t -> run_id:Line.Run_id.t -> (restart, restart_refusal) result

(** A guest's [received] row named this thread (§3.1). A DM joins no thread.
    The Messages tab shares DM history but uses channel thread routing. *)
val joined_thread :
  t -> grant_id:Authz_types.Slack_guest_grant_id.t ->
  team_id:string -> channel_id:string -> root_ts:string -> bool

(** Every message, in received order. *)
val entries : t -> entry list

(** The same messages in the same states, the same unfinished messages per
    conversation in the same order, the same runs, the same number of rows
    and the same joined threads. *)
val equal : t -> t -> bool
