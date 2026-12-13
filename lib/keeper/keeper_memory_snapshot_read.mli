(** Private reader shared by current memory and journal reconciliation.
    Compute evidence against the entire image inside the reader. Public
    health and recall paths may only return the ordinary projection. *)
module Current := Keeper_memory_os_current_types

type error = Unreadable of string | Undecodable of string

val parse : string -> string -> (Current.t, string) result
val ordinary_projection : Current.t -> Current.t

val read
  :  keepers_dir:string
  -> keeper_id:string
  -> project:(Current.t -> string -> 'a)
  -> ('a option, error) result
(** Apply [project] to one decoded image and its exact bytes. [Ok None]
    denotes confirmed absence. An unstable sample is retried before the
    locked read. Cancellation propagates. *)
