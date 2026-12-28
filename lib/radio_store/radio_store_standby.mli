(** Offers to the standby roster: who may come for a presenter who does not
    speak. [Radio_shifts_laws] says how one ends and when nobody is left. *)

type kept = {
  id : string;
  channel : string;
  slot_start : int;
  primary : string;  (** Whose shift it is. *)
  relief : string;  (** Who is asked to come. *)
  programme : string option;
  answer : Radio_shifts_laws.answer;
  accepted_segment : string option;
  reason : string option;  (** Why nobody came. *)
  created_at : float;
  expires_at : float;
  updated_at : float;
}

(** How an offer ends. *)
type outcome =
  | Covered of string  (** By this piece on the air. *)
  | Passed of string
  | Timed_out
  | Called_off of string

(** {1 Changes} *)

val offer :
  Radio_store_database.writing -> channel:string -> slot_start:int -> primary:string -> relief:string ->
  programme:string option -> expires_at:float -> at:float -> (kept, string) result

val settle : Radio_store_database.writing -> string -> outcome -> at:float -> (bool, string) result
(** [false] when there is no such offer or it has its answer already. *)

val expire : Radio_store_database.writing -> ?channel:string -> now:float -> unit -> (int, string) result

val call_off :
  Radio_store_database.writing -> ?channel:string -> ?primary:string -> ?relief:string -> reason:string ->
  at:float -> unit -> (int, string) result
(** Every offer that nobody has answered, or only those of one channel, for one
    presenter or to one. *)

(** {1 Questions} *)

val find : Radio_store_database.t -> string -> (kept option, string) result

val open_at : kept -> at:float -> bool

val fields : kept -> Radio_store_fields.fields

val awaited :
  Radio_store_database.t -> ?channel:string -> ?relief:string -> ?now:float -> unit -> (kept list, string) result
(** Those without an answer, the oldest first. With [now], without those whose
    time is over. *)

val asked_since : Radio_store_database.t -> channel:string -> float -> (string list, string) result
(** Who was asked for this channel since an instant and has not come. *)

val relief :
  Radio_store_database.t -> channel:string -> primary:string -> programme:string -> since:float ->
  reminder:string -> boundary:float -> roster:string list -> (Radio_shifts_laws.relief, string) result
(** What came of the offers since an instant, for the presenter whom the signal
    [reminder] told. [boundary] is the end of the piece on the air. *)
