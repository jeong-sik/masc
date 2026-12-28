(** Jobs of one fiber, each with its own period. *)

type job

type first_run =
  | At_the_first_pass
      (** For a job nothing else runs. Counted from the start alone, a server
          that restarts sooner than the period would never run it. *)
  | After_one_period  (** For a job the start of the server has run. *)

val each_pass : string -> (unit -> unit) -> job
val every : float -> first_run -> string -> (unit -> unit) -> job
(** [every seconds first_run name run]. *)

val start :
  sw:Eio.Switch.t ->
  clock:_ Eio.Time.clock ->
  label:string ->
  pass_every_s:float ->
  job list ->
  unit
(** After each [pass_every_s], runs the jobs that are due, in the order of the
    list and one at a time. A job that raises is logged under its name; the
    jobs after it run, and it is tried again at the next pass. Only a run that
    returns moves its next due time forward by its period. *)
