(** The wake a Keeper gets when a group check it started ends (RFC
    a-production-template-brings-qualified-desks-and-typed-checks, D3).

    The row goes to the Keeper's event queue by name, so a Keeper that does
    not run, or a server that started after the run, loses nothing. *)

val sentence : Keeper_check_run_record.run -> Keeper_check_run_record.completion -> string
(** The one sentence the Keeper reads: which check of which group on which
    Task, the run's id and how it ended. A reason is put on one line and cut;
    the record has it whole. *)

type delivery =
  | Queued
      (** The row is in the queue, or a turn has already taken it. A run has
          one row however often this is called. *)
  | Held_by_shutdown of Keeper_shutdown_types.Operation_id.t
      (** This shutdown holds the Keeper's intake. Nothing was written; call
          again once it lets go. *)
  | Not_queued of string

val deliver :
  base_path:string ->
  Keeper_check_run_record.run ->
  Keeper_check_run_record.completion ->
  delivery
(** Put the row in the calling Keeper's queue and, when the Keeper runs, wake
    it. *)
