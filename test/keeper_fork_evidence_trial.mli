(** Run the same frozen evidence case as a single request, serial Forks and
    independent Forks. Each later stage starts after the previous answers
    reach the durable parent queue. Use a single final source for synthesis, or
    multiple final sources for independent contributions joined in source order.
    Blind candidates contain no run metadata. *)
type t

val of_json : Yojson.Safe.t -> (t, string) result

val run :
  ?deadline_s:float ->
  Eio_unix.Stdenv.base ->
  case:t ->
  trial:int ->
  new_candidate_id:(unit -> string) ->
  worker:((int -> Keeper_fork.input -> Keeper_fork.input) -> Keeper_fork_workload.model) ->
  record:(Yojson.Safe.t -> unit) ->
  blind:(Yojson.Safe.t -> unit) ->
  unit
(** [deadline_s] bounds the time available to admit and run requests per arm.
    After all arms finish, [blind] receives complete candidates ordered by their
    opaque IDs. Then [record] receives one observation per arm, including
    incomplete arms. Use unrelated random IDs. A failed output write leaves a
    partial group that callers can detect by its missing observation rows. *)
