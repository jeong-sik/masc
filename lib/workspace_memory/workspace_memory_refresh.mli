(** What became of a request to the curator of a workspace to sort the shared
    memory again. The request queues work and waits for no model. *)
type t =
  | Queued
  | No_owner  (** No curator runs for the workspace in this process. *)
  | Unavailable of string  (** Why the workspace could not be found. *)
