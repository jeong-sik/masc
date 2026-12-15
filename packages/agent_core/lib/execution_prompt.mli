(** Evidence that a checkpoint still carries the particular message with
    which this run started. The locator contains no user content. *)
type t

val create : run_id:string -> index:int -> Types.message -> t
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result

val verify :
  run_id:string -> messages:Types.message list ->
  supplied:Types.content_block list option -> t option -> (unit, Error.t) result
