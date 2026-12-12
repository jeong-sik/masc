(** Coalesce simultaneous reads of the same skill on one executor. *)

type t

val create : unit -> t

val run :
  t ->
  epoch:Masc_tui_core.Epoch.t ->
  reference:string ->
  reference_json:Yojson.Safe.t ->
  (unit -> 'a) -> 'a option
(** [None] means the same epoch, inspector reference and structured
    source are already being read. Distinct reads can run concurrently.
    The claim ends on return, exception or cancellation. *)
