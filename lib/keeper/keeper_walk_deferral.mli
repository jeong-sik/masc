(** How a turn goes on after the walk that dispatched it failed: from the
    operation's saved checkpoint, from its admitted input, or as a new cycle. *)

(** Where a chat operation's turn started, which says what the operation can
    go back to when the turn fails before it saves anything.
    - [From_admitted_input]: the turn ran the operation's admitted input.
      [on_input_restart] answers whether a stalled turn runs that input again;
      [false] leaves the failure as it is.
    - [From_runtime_retry]: the turn resumed a runtime retry whose checkpoint
      {!Keeper_direct_runtime_continuation.load} checked against the
      operation's original input and effects and saved as the session's
      current checkpoint. A request that was not sent changes nothing in that
      checkpoint, so the operation waits on it again.
    - [From_other_continuation]: the turn resumed a native session, a Gate
      approval or an official checkpoint continuation. Neither way back
      applies. *)
type operation_start =
  | From_admitted_input of { on_input_restart : unit -> bool }
  | From_runtime_retry
  | From_other_continuation

(** How the lane that dispatched a turn continues after the turn fails.
    - [Resume_operation_checkpoint]: the chat lane. The named operation resumes
      from its latest saved checkpoint, so tool results it saved are not run
      again. It carries the operation because only a lane that has one can
      resume: the heartbeat lane runs no chat operation, and a cycle that
      resumed a path this way would never end. The driver reports the
      operation when it defers one to the path it failed on. A turn that saved
      a checkpoint resumes from it. A turn that saved none goes back to where
      it started: a stalled turn from [From_admitted_input] runs the input
      again, and a turn from [From_runtime_retry] whose request was not sent
      waits on the checkpoint it resumed.
    - [Restart_cycle]: the heartbeat lane. The next cycle is a new turn. *)
type continuation =
  | Resume_operation_checkpoint of
      { operation_id : Keeper_operation_id.t
      ; start : operation_start
      }
  | Restart_cycle

(** Where a lane walk hands the suffix a failed turn defers to, and how that
    lane continues. A walk without one defers nothing. *)
type t =
  { continuation : continuation
  ; on_deferred : Keeper_walk_order.deferred_runtime_lane -> unit
  }

val past_input_limit : t option -> Keeper_turn_input_limit.past_input_limit

type emit_manifest =
  ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit

(** The attempt whose failure ended the walk. *)
type failed_path =
  { assignment_id : string
  ; attempt : int
  ; runtime_id : string
  ; route : Keeper_runtime_failure_route.route
  ; error : Agent_core.Error.t
  ; contact : Keeper_attempt_dispatch.contact
  ; sent_before : bool
    (** An earlier attempt of the walk may have sent the turn. *)
  }

(** A failed connection, or a stalled token count that never reached
    generation. This classifies just this path. An earlier generation can
    still rule out reusing the original checkpoint. *)
val stalled_before_input : failed_path -> bool

(** A chat operation whose last callable candidate failed goes back to that
    candidate. A turn that saved a checkpoint resumes from it when the failure
    passes with time. Each such resume needs a checkpoint saved after the
    previous one, so resumes cannot outnumber the tool rounds the operation
    ran. A turn that saved none goes back to where it started. One that
    resumed a runtime retry and whose request was not sent waits on that same
    checkpoint. A stalled count can reach the provider but cannot
    execute the turn. One that ran the admitted input and stalled runs it
    again. A cycle-restarting lane starts a new turn that regains progress
    with its first tool, so it never resumes here. *)
val go_back
  :  t option
  -> emit_runtime_manifest:emit_manifest
  -> tool_results_saved:(unit -> bool)
  -> stated_paths:Runtime_candidate_standing.stated_path list
  -> failed_path
  -> unit

(** The walk ends before the first release its candidates' providers stated,
    and nothing sent the turn. An operation that resumed a runtime retry keeps
    its checkpoint until [first] ends, and then asks [others] after it. *)
val wait_for_release
  :  t option
  -> emit_runtime_manifest:emit_manifest
  -> assignment_id:string
  -> attempt:int
  -> first:Keeper_runtime_walk_evidence.held
  -> others:string list
  -> stated_paths:Runtime_candidate_standing.stated_path list
  -> failure:Agent_core.Error.t
  -> unit
