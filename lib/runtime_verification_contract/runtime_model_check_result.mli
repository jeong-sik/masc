(** Evidence from one step of [/api/v1/runtime/models/check]. *)

type identity = { check_id : string; source_revision : string }

type t = private
  | Answered of { account : string; model : string option; seconds : float }
  | Silent of { account : string; code : string; message : string; detail : string option }
  | Refused of Yojson.Safe.t list

type event = private { step : int; outcome : (t, string) result }

val read : identity:identity option -> Yojson.Safe.t -> (event, string) result
(** An event for a different file or check is an error. A malformed answer
    with a known position can still be displayed on its own line. Legacy
    events are only accepted on requests sent without an identity. *)

val matches : accounts:string list option -> t -> bool
(** A named account must be one the step can call. A step with no account
    can only be refused. The caller knows the order of enabled accounts. *)

val usable : t -> bool
(** A verified answer or a temporary usage limit. The flag in the event must
    agree with the outcome. An exhausted allowance does not prove a tool call. *)
