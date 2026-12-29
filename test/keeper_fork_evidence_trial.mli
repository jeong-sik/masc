(** Run the same frozen evidence case as a single request, serial Forks and
    independent Forks. Each later stage starts after the previous answers
    reach the durable parent queue. Blind candidates contain no run metadata. *)
type t

val of_json : Yojson.Safe.t -> (t, string) result

val run :
  Eio_unix.Stdenv.base ->
  case:t ->
  trial:int ->
  new_candidate_id:(unit -> string) ->
  worker:((int -> Keeper_fork.input -> Keeper_fork.input) -> Keeper_fork_workload.model) ->
  record:(Yojson.Safe.t -> unit) ->
  blind:(Yojson.Safe.t -> unit) ->
  unit
(** [record] receives one observation per arm, including incomplete arms.
    [blind] receives only complete candidates, ordered by their opaque IDs
    after all three arms finish. Use unrelated random IDs. *)
