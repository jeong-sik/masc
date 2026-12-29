(** Run the same frozen evidence case as a single request, serial Forks and
    independent Forks. Each later stage starts after the previous answers
    reach the durable parent queue. Use a single final source for synthesis, or
    multiple final sources for independent contributions joined in source order.
    Blind candidates contain no run metadata. *)
type t

val of_json : Yojson.Safe.t -> (t, string) result

val identity : t -> string * string
(** Case ID and SHA-256 of the parsed manifest in the runner's JSON encoding. *)

val requests :
  t -> Keeper_fork_workload.comparison_mode -> (string option * string) list
(** Planned stage and call IDs for a single configuration, in source order. *)

val request_id : arm_id:string -> stage:string option -> call:string -> string
(** The Fork identity expected for this source within the comparison. *)

val run :
  ?deadline_s:float ->
  Eio_unix.Stdenv.base ->
  case:t ->
  trial:int ->
  run_id:string ->
  runtime:string ->
  max_output_tokens:int ->
  new_candidate_id:(unit -> string) ->
  worker:((int -> Keeper_fork.input -> Keeper_fork.input) -> Keeper_fork_workload.model) ->
  record:(Yojson.Safe.t -> unit) ->
  blind:(Yojson.Safe.t -> unit) ->
  unit
(** [deadline_s] bounds the time available to admit and run requests per arm.
    After all arms finish, [blind] receives complete candidates ordered by their
    opaque IDs. Then [record] receives one observation per arm, including
    incomplete arms. Each observation has a private arm ID, wall-clock input,
    finish and batch release times, a monotonic duration and the requests
    whose workers started, even if they never delivered. Peak active workers
    count overlapping preparations. Interrupted stages leave the peak unknown.
    The content digest covers the corresponding blind JSON object, excluding
    the trailing newline. Use unrelated random IDs. A failed output write leaves a
    partial group that callers can detect by its missing observation rows. *)
