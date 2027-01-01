(** What the Models screen saves (RFC models-are-accounts-and-orders D8 and
    D10). Every change of a request is saved or none is. *)

open Wire_models

type 'a kept =
  | Keep  (** Every step keeps what it says now. *)
  | Clear  (** No step says it any more, and the service decides. *)
  | Put of 'a

type replacement = {
  service : string;
  model : string;
  effort : effort kept;
  thinking : bool kept;
  drops_request : bool;
      (** No step sends its request values along any more. Without it each step
          keeps its own. *)
}
(** What a model is replaced with. The accounts of a step stay while the
    service does. *)

type lone_step =
  | In_an_order of { order : string; step : int }
  | In_a_job of { job : string; step : int }
  | In_a_seat of media_seat  (** It has one step, which has no number. *)
(** A step that calls no account but one. They are counted from 0. *)

type setting =
  | Rename_order of { order : string; name : string }
  | Set_default of { order : string }
  | Set_spare of { order : string option }
  | Set_takes_spare of { order : string; takes_spare : bool }
  | Set_context_cap of { tokens : int option }
  | Describe_model of {
      service : string;
      model : string;
      max_context : int;
      tools_support : bool option;
      efforts : effort list option;  (** Those the model takes. *)
      images_support : bool option;  (** Whether it reads them. *)
    }
      (** The last three are for an HTTP model only. Efforts and images that
          nothing is said of stay as they are written. *)
  | Forget_model of { service : string; model : string }
  | Enable_account of { account : string; enabled : bool }
  | Label_account of { account : string; label : string }
  | Limit_account of { account : string; max_concurrent : int option }
  | Disconnect_account of { account : string; with_steps : lone_step list }
      (** Refused unless [with_steps] are the steps that call nobody else, in any
          order. They go with it. *)
  | Enable_job of { job : string; enabled : bool }
  | Limit_job of { job : string; max_output_tokens : int option }
(** A change that says the same whatever else the settings hold. *)

type change =
  | Setting of setting
  | Set_order of {
      order : string;
      steps : spec list;
      max_context : int option;
    }  (** Makes the order, or replaces the whole of it. *)
  | Remove_order of { order : string }
  | Assign of { keepers : string list; order : string option }
      (** [order = None] follows the default. *)
  | Replace_model of { service : string; model : string; with_ : replacement }
      (** In every step that calls it. *)
  | Set_service of {
      service : string;
      accounts : string list;
      start : service_start;
    }
  | Set_job_steps of { job : string; steps : spec list option }
      (** [None] gives its own steps up, and it follows the default order. An
          empty list is refused. *)
  | Set_media of { seat : media_seat; step : spec option }

type owner =
  | In_order of string
  | In_job of string
  | In_seat of media_seat
(** What a list of steps belongs to. *)

type undo
(** What the server says takes the last save back. It is sent as it came. *)

val undo_of_answer : Yojson.Safe.t list -> undo

val takes_nothing_back : undo -> bool
(** The save it came with left the settings as they were. *)

type way_in =
  | Own_login
  | Kept_login of string
  | Finished_login of string  (** The login that just ended. *)
  | Variable of string
  | Pasted_key of string
  | Nothing_asked

type target =
  | Of_service of { service : string; way_in : way_in }
  | At_address of { address : string; key : string option; label : string }

type first_call = {
  order : string;
  model : string;
  effort : effort option;
}

type connection = {
  target : target;
  call : first_call option;
      (** A step at the end of an order. Only for a service that no order calls
          yet. *)
}
(** An account that is not in the settings yet. *)

type changes =
  | Edit of change list
  | Undo of undo
  | Connect of { account : connection; along : change list }
      (** [along] is made once the account is there, in the same save: the first
          order, while there is none. *)

val path : changes -> string
val steps_json : spec list -> Yojson.Safe.t
val seat_of_token : string -> media_seat option

type submission = private {
  expected_revision : string;
  changes : changes;
  connection_id : string option;
}
(** A single attempt. A connection gets its own identity even when retried. *)

val prepare : expected_revision:string -> changes -> submission
val body : submission -> Yojson.Safe.t
(** A key the person set nothing for is left out. [Edit []] saves nothing and
    makes the server read the file named by [expected_revision]. *)
