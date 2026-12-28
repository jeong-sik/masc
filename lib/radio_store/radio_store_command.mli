(** An action on the station's records. A refusal occurs before any mutation. *)

type trouble = Refused of { code : string; reason : string } | Failed of string

val refused : string -> string -> ('a, trouble) result
val failed : ('a, string) result -> ('a, trouble) result

type delivery
val delivery : grant:string option -> requested:string option -> (delivery option, trouble) result
(** Pass the host's verified grant separately from the tool's request.
    Only an ordinary call with neither id produces [Ok None]. *)

val event : delivery -> string

val read :
  Radio_store_database.t -> (Radio_store_database.t -> ('a, trouble) result) -> ('a, trouble) result
(** Keep the roster, the authority to read, and the records read together. *)

val in_one_piece :
  Radio_store_database.t -> now:(unit -> float) ->
  (Radio_store_database.writing -> now:float -> ('a, trouble) result) -> ('a, trouble) result
(** Sample time once after acquiring the writer. Every read and change for
    this decision uses that transaction. A failure rolls its changes back. *)
