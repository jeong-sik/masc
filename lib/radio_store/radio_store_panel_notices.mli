(** Post the two ends of a panel exchange from its stored identities.
    Neither message carries the private prompt or the guest's words. *)

type lines = {
  outputs : string list;
  returns : string -> string option;
}

val invite :
  Radio_store_database.writing -> lines -> channel:string -> question:string ->
  prepare:bool -> on_duty:(Radio_store_ask.kept -> (bool, string) result) ->
  fits:(Radio_store_piece.kept -> (bool, string) result) ->
  at:float -> (bool, string) result
(** Call when admitting a prepared question and when the clock actually
    starts its voice. [on_duty] checks this programme, roster and answer
    deadline under the writer. [fits] checks whether the queued question
    can still air. Only an aired question can use a shared cue. *)

val answered :
  Radio_store_database.writing -> Radio_station.Config.t -> lines ->
  ask:string -> at:float -> (bool, string) result
(** Immediately after the authorized decision, in the same transaction.
    The saved answer must belong to the guest and still be queued.
    Both operations return whether to wake the sender after commit. *)
