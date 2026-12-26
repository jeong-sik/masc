val machine_of_request_target : string -> (Machine_lane.t option, string) result
(** Read the optional ["machine"] query. An unknown value is an error; absence
    leaves the observer stream without a machine ticker. *)

type step_error =
  | Unavailable of string
  | Outcome_unknown of string
  | Host_refusal of string

val start :
  sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> stop_promise:unit Eio.Promise.t ->
  machine:Machine_lane.t -> config:Workspace.config -> unit
(** Run the selected machine's time only while its observer stream is open.
    Streams open on one machine of a workspace share its time: one of them
    runs it, and the next goes on when that one closes.
    Retry [Unavailable]. A stream that meets [Outcome_unknown] or
    [Host_refusal] calls the machine no more, and the next one goes on with a
    call of its own. *)

module For_testing : sig
  val with_step :
    (config:Workspace.config -> machine:Machine_lane.t -> (unit, step_error) result) ->
    (unit -> 'a) -> 'a
end
