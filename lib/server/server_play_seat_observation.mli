(** Who holds the DOS controller, read from the DOS worker's last completed
    observation. The seat route answers it, and the play event stream uses it
    to pass a Keeper's changes only while that Keeper holds the seat (RFC
    keeper-events-reach-their-readers §6-4). *)

type t =
  | Seat_no_machine
  | Seat_machine of { controller : string option; saves_name : string option }

val read : config:Workspace.config -> (t, string) result
(** Reads the worker's last completed observation, not the worker itself, so
    it does not wait behind the worker's other calls. *)
