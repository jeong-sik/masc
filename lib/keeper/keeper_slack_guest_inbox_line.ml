module Conversation = Keeper_slack_guest_conversation

(* Event ids, run ids and Slack [ts] values become JSON strings and log
   words, never paths; the portable-name grammar keeps them plain. *)
module Portable_name = struct
  type t = string

  let of_string ~field value =
    if Safe_identifier.is_portable_name value
    then Ok value
    else Error (Safe_identifier.portable_name_error ~field)
  ;;
end

module Event_id = struct
  type t = Portable_name.t

  let of_string = Portable_name.of_string ~field:"event_id"
  let to_string id = id
  let equal = String.equal
  let compare = String.compare
end

module Run_id = struct
  type t = Portable_name.t

  (* A canonical UUIDv7 is lowercase hex and '-', a portable name. *)
  let fresh () = Random_id.uuid_v7 ()
  let of_string = Portable_name.of_string ~field:"run_id"
  let to_string id = id
  let equal = String.equal
  let compare = String.compare
end

module Ts = struct
  type t = Portable_name.t

  let of_string = Portable_name.of_string ~field:"ts"
  let to_string ts = ts
end

type sender =
  { team_id : Authz_types.Slack_team_id.t
  ; user_id : Authz_types.Slack_user_id.t
  }

type dm_thread =
  | Direct_reply of Ts.t
  | Messages_tab of Ts.t

type received =
  { event_id : Event_id.t
  ; app : Slack_app.t
  ; conversation : Conversation.key
  ; sender : sender
  ; grant_id : Authz_types.Slack_guest_grant_id.t
  ; text : string
  ; ts : Ts.t
  ; dm_thread : dm_thread option
  }

module Before_answer_cause = struct
  type t =
    | Account_busy
    | Zone_uncertain
    | Exit_without_state
end

module Executor_failure = struct
  type t =
    | Refused_on_recheck
    | Runtime_refused
    | Walk_failed
    | Size_refused
    | Send_failed
    | Exit_after_answering
    | Executor_raised
end

type failed_reason =
  | Executor of Executor_failure.t
  | After_acting of Before_answer_cause.t
  | Restart_after_acting
  | Restart_while_answering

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
  | Answering of
      { event_id : Event_id.t
      ; text : string
      }
  | Answered of
      { event_id : Event_id.t
      ; reply_ts : Ts.t
      }
  | Failed of
      { event_id : Event_id.t
      ; reason : failed_reason
      }

let event_id = function
  | Received { event_id; _ }
  | Claimed { event_id; _ }
  | Released { event_id; _ }
  | Acting { event_id }
  | Answering { event_id; _ }
  | Answered { event_id; _ }
  | Failed { event_id; _ } -> event_id
;;

type kind =
  | Received_kind
  | Claimed_kind
  | Released_kind
  | Acting_kind
  | Answering_kind
  | Answered_kind
  | Failed_kind

let kind = function
  | Received _ -> Received_kind
  | Claimed _ -> Claimed_kind
  | Released _ -> Released_kind
  | Acting _ -> Acting_kind
  | Answering _ -> Answering_kind
  | Answered _ -> Answered_kind
  | Failed _ -> Failed_kind
;;

let kind_to_string = function
  | Received_kind -> "received"
  | Claimed_kind -> "claimed"
  | Released_kind -> "released"
  | Acting_kind -> "acting"
  | Answering_kind -> "answering"
  | Answered_kind -> "answered"
  | Failed_kind -> "failed"
;;
