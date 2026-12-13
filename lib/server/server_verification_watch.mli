(** A process observation source owns one sealed native generation at a time.
    Each instance has independent health, bindings and failure recovery. *)

type topic = Sse_event.Types.dashboard_observation_topic

module Make (Error : sig
  type t
  val native : Native_file_change.error -> t
  val describe : t -> string
end) : sig
  type state = Starting | Available | Unavailable of Error.t | Stopped

  val health_json : unit -> Yojson.Safe.t

  val start :
    sw:Eio.Switch.t -> mono_clock:_ Eio.Time.Mono.t -> report:(state -> unit) ->
    all:topic list ->
    scan:(unit -> ('plan, Error.t) result) ->
    equal:('plan -> 'plan -> bool) ->
    targets:('plan -> Native_file_change.target list) ->
    inspect:('plan -> Native_file_change.target list -> (topic list * bool, Error.t) result) ->
    unit
  (** [scan] runs in a system thread before and after native registration.
      [inspect] runs in the owning fiber, moving any blocking reads into a
      system thread. It supplies content topics and a flag for binding drift.
      Stable generations emit only affected topics. New coverage refreshes
      [all], as does entering an unavailable state. No idle timer. *)
end
