(** One row of a Keeper's Slack guest inbox (RFC
    a-keeper-answers-its-slack-guests §3.2).

    A guest's message is a group of rows tied by its event id: [received]
    once, then the rows a guest walk executor and the server start write
    about it. {!Keeper_slack_guest_inbox_wire} writes and reads the bytes. *)

(** The id the gateway gives a Slack event. *)
module Event_id : sig
  type t = private string

  (** A portable name ({!Safe_identifier.is_portable_name}). *)
  val of_string : string -> (t, string) result

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

(** One run of the server, from its start to its end. A [claimed] row names
    the run that took the message, so a later run knows the claim ended with
    the run that made it. A run id is never used twice: a start with an id
    the inbox has seen is refused, because the old rows would look like the
    new run's own work in flight. *)
module Run_id : sig
  type t

  (** A new id for a server start: a UUIDv7, the start time and random bits
      ({!Random_id.uuid_v7}), so another process cannot make it again. *)
  val fresh : unit -> t

  (** Reads the id of a [claimed] row: a portable name
      ({!Safe_identifier.is_portable_name}). Only for decoding; a server
      start makes its id with {!fresh}. *)
  val of_string : string -> (t, string) result

  val to_string : t -> string
  val equal : t -> t -> bool
  val compare : t -> t -> int
end

(** A Slack message [ts]. *)
module Ts : sig
  type t = private string

  (** A portable name ({!Safe_identifier.is_portable_name}). *)
  val of_string : string -> (t, string) result

  val to_string : t -> string
end

type sender =
  { team_id : Authz_types.Slack_team_id.t
  ; user_id : Authz_types.Slack_user_id.t
  }

type dm_thread =
  | Direct_reply of Ts.t
  | Messages_tab of Ts.t

(** A guest's message as the gateway admitted it. *)
type received =
  { event_id : Event_id.t
  ; app : Slack_app.t  (** The app that received it, and so the one that answers. *)
  ; conversation : Keeper_slack_guest_conversation.key
  ; sender : sender
  ; grant_id : Authz_types.Slack_guest_grant_id.t
        (** The grant the gate saw. Only a record: the executor judges again
            and does not trust it. *)
  ; text : string
        (** What the guest wrote, mentions written as names. The gateway
            writes no row for a message without text, and keeps no file a
            message carries. *)
  ; ts : Ts.t
  ; dm_thread : dm_thread option
        (** A reply in a direct message uses this root without splitting the DM history. *)
  }

(** Why an executor stopped a claimed message before [answering]. The inbox
    writes [released] with it when the message has no [acting] row, and
    [failed] with {!After_acting} when it has one. *)
module Before_answer_cause : sig
  type t =
    | Account_busy  (** The account's call slot stayed taken (§3.4). *)
    | Zone_uncertain  (** The grant could not be judged again. *)
    | Exit_without_state  (** The executor left without writing a row. *)
end

(** Why an executor closed a message. *)
module Executor_failure : sig
  type t =
    | Refused_on_recheck  (** Judged again before the walk or the send: refused. *)
    | Runtime_refused
        (** The runtime would not run a guest walk: a lent runtime, or one
            whose own tools cannot be turned off (§3.3, §3.4). *)
    | Walk_failed  (** The walk ended before it had an answer. *)
    | Size_refused  (** The input was over the runtime's limit (§3.3). *)
    | Send_failed  (** Sending the answer failed; it may still have arrived. *)
    | Exit_after_answering
        (** The executor left after [answering] without writing a row; the
            answer may have gone out. *)
    | Executor_raised
        (** The executor raised before [answering]. Released, the message
            would raise again ahead of each newer message of the Keeper, so
            it is closed and the guest is told the Keeper cannot answer. *)
end

type failed_reason =
  | Executor of Executor_failure.t
  | After_acting of Before_answer_cause.t
      (** Stopped before [answering], and the walk had acted, so the message
          is not taken again. *)
  | Restart_after_acting
      (** The server started while the message had acted and was not
          finished. *)
  | Restart_while_answering
      (** The server started while the message's last row was [answering]. *)

type t =
  | Received of received
  | Claimed of
      { event_id : Event_id.t
      ; run_id : Run_id.t
      }
  | Released of
      { event_id : Event_id.t
      ; reason : Before_answer_cause.t
      }
  | Acting of { event_id : Event_id.t }
      (** Just before a tool's first effect. *)
  | Answering of
      { event_id : Event_id.t
      ; text : string  (** The answer about to be sent. *)
      }
  | Answered of
      { event_id : Event_id.t
      ; reply_ts : Ts.t
      }
  | Failed of
      { event_id : Event_id.t
      ; reason : failed_reason
      }

val event_id : t -> Event_id.t

type kind =
  | Received_kind
  | Claimed_kind
  | Released_kind
  | Acting_kind
  | Answering_kind
  | Answered_kind
  | Failed_kind

val kind : t -> kind

(** The [kind] word on disk. *)
val kind_to_string : kind -> string
