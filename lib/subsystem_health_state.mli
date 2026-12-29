(** The lifetime of the registered bootstrap work itself. Registration, an
    observed pass, and a fiber's return are distinct facts. *)
type name = Session_cleanup | Keeper_shutdown_recovery | Keeper_autoboot | Discord_presence

type role = Required_loop | Optional_loop | Boot_step
type status =
  | Registered
  | Alive
  | Disabled
  | Completed
  | Completed_with_errors of int
  | Stopped
  | Cancelled
  | Dead

type observation =
  { name : name
  ; status : status
  ; registered_at : float
  ; started_at : float option
  ; last_progress_at : float option
  ; ended_at : float option
  }

type outcome = Returned | Failed_items of int
type event = Start | Progress | Disable | Finish of outcome | Cancel | Crash

type run
type t

val name : name -> string
val role : name -> role
val empty : t
val register : t -> name -> at:float -> t * run
val apply : t -> run -> at:float -> event -> t
(** Ignore late callbacks after a terminal state or a new registration. *)

val entries : t -> observation list
(** Alphabetical by wire name. *)
