(** Whether an answer comes: [POST /api/v1/runtime/models/check] asks one
    account of each step a short question. It uses the allowance up, so a person
    starts it. *)

open Wire_models

type silence =
  | Client_missing
  | Signed_out
  | Not_allowed
      (** By an HTTP account's own rights. A client answers so when its login is
          over. *)
  | Key_refused
  | Used_up  (** The account is connected, and rests. *)
  | No_such_model
  | Unreachable
  | Timed_out
  | Tools_unused  (** It answered, and did not call the tool it was given. *)
  | Not_started  (** The server could not begin to ask. *)
  | Unnamed  (** Only the message says what happened. *)

type outcome =
  | Answered of {
      account : string;
      model : string option;  (** What the service says answered. *)
      seconds : float;
    }
  | Silent of {
      account : string;
      why : silence;
      message : string;  (** The server's own sentence. *)
      detail : string option;
    }
  | Cannot_be_asked of Wire_models_answer.refusal list
      (** A save would refuse the step the same way. *)
  | Unread of string
      (** Something came for the step, in a form that is not known here. *)

type event = {
  step : int;  (** Which of the steps that were sent, counted from 0. *)
  outcome : outcome;
}

val path : string

type request = private { check_id : string; revision : string; steps : spec list }

val make : revision:string -> spec list -> request
(** A new ID for this stream. The server checks the selected file before asking. *)

val body : request -> Yojson.Safe.t

val decode : request -> event:string -> Yojson.Safe.t -> (event, string) result
(** Match the attempt, file revision and position before reading an outcome.
    The order of events is unrestricted. The selection of an implicit account
    is checked by the store against the order as displayed. *)
