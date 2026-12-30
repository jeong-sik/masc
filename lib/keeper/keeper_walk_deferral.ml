module Route = Keeper_runtime_failure_route

type operation_start =
  | From_admitted_input of { on_input_restart : unit -> bool }
  | From_runtime_retry
  | From_other_continuation

type continuation =
  | Resume_operation_checkpoint of
      { operation_id : Keeper_operation_id.t
      ; start : operation_start
      }
  | Restart_cycle

type t =
  { continuation : continuation
  ; on_deferred : Keeper_walk_order.deferred_runtime_lane -> unit
  }

(* Both lanes with a continuation roll over at the active binding's declared
   input limit (#58097, updating RFC
   turn-rolls-over-when-one-turn-overflows-the-window D8):
   - [Restart_cycle] (heartbeat): the next cycle opens a new turn.
   - [Resume_operation_checkpoint] (message operation): [Rolled_over] maps to
     [Continuation_checkpoint], retains the checkpoint with the last round open
     and empty receipt obligations, and requeues the same [operation_id] while
     the SSE/TUI stream stays open until the continuation turn answers.
   A run with no lane continuation ([None]) has no next turn and runs to a
   provider size refusal. *)
let past_input_limit = function
  | Some { continuation = Restart_cycle | Resume_operation_checkpoint _; on_deferred = _ } ->
    Keeper_turn_input_limit.Rolls_over
  | None -> Keeper_turn_input_limit.Runs_to_size_refusal
;;

type emit_manifest =
  ?status:string -> ?decision:Yojson.Safe.t -> Keeper_runtime_manifest.event_kind -> unit

type failed_path =
  { assignment_id : string
  ; attempt : int
  ; runtime_id : string
  ; route : Route.route
  ; error : Agent_core.Error.t
  ; contact : Keeper_attempt_dispatch.contact
  ; sent_before : bool
  }

(* Why a chat operation goes back to the candidate it failed on: its turn
   saved a checkpoint, or its turn resumed a runtime retry and the request was
   not sent. *)
type same_path_basis =
  | Checkpoint_saved
  | Request_not_sent

let same_path_basis_label = function
  | Checkpoint_saved -> "checkpoint_saved"
  | Request_not_sent -> "request_not_sent"
;;

let route_label route = Route.route_kind_label route ^ ":" ^ Route.route_class_label route

(* The row a reader counts a same-path deferral by. Only a lane that named an
   operation reaches it, so a lane that must not resume is the lane whose walks
   never carry this status. *)
let emit_same_path
      ~(emit_runtime_manifest : emit_manifest)
      ~attempt
      ~runtime_id
      ~operation_id
      ~route
      basis
  =
  emit_runtime_manifest
    ~status:"deferred_same_path"
    ~decision:
      (`Assoc
        [ "idx", `Int attempt
        ; "runtime_id", `String runtime_id
        ; "operation_id", `String (Keeper_operation_id.to_string operation_id)
        ; "route", `String route
        ; "basis", `String (same_path_basis_label basis)
        ])
    Keeper_runtime_manifest.Runtime_routed
;;

let stalled_before_input failed =
  Route.route_connection_not_opened failed.route
  ||
  match failed.contact with
  | Keeper_attempt_dispatch.Input_count -> Route.route_is_stall failed.route
  | Local | Scope_probe | Turn_request -> false
;;

let defer_same_path ~emit_runtime_manifest ~operation_id ~on_deferred ~stated_paths failed basis =
  Log.Keeper.info
    "deferred operation %s to the path it failed on (runtime_id=%s assignment=%s route=%s \
     basis=%s)"
    (Keeper_operation_id.to_string operation_id)
    failed.runtime_id
    failed.assignment_id
    (route_label failed.route)
    (same_path_basis_label basis);
  emit_same_path
    ~emit_runtime_manifest
    ~attempt:failed.attempt
    ~runtime_id:failed.runtime_id
    ~operation_id
    ~route:(route_label failed.route)
    basis;
  on_deferred
    { Keeper_walk_order.assignment_id = failed.assignment_id
    ; failed_runtime_id = failed.runtime_id
    ; next_runtime_id = failed.runtime_id
    ; later_runtime_ids = []
    ; failure = failed.error
    ; resumed = Keeper_walk_order.Not_resumed
    ; retry_pacing =
        (match basis with
         | Request_not_sent -> Keeper_walk_order.Stall_before_retry
         | Checkpoint_saved ->
           if stalled_before_input failed then Stall_before_retry else Follow_standing)
    ; stated_paths
    }
;;

let report_input_restart ~(emit_runtime_manifest : emit_manifest) ~operation_id failed =
  Log.Keeper.info
    "restarting operation %s from its input after a stall (runtime_id=%s assignment=%s \
     route=%s)"
    (Keeper_operation_id.to_string operation_id)
    failed.runtime_id
    failed.assignment_id
    (route_label failed.route);
  emit_runtime_manifest
    ~status:"restart_from_input"
    ~decision:
      (`Assoc
        [ "idx", `Int failed.attempt
        ; "runtime_id", `String failed.runtime_id
        ; "operation_id", `String (Keeper_operation_id.to_string operation_id)
        ; "route", `String (route_label failed.route)
        ])
    Keeper_runtime_manifest.Runtime_routed
;;

let go_back t ~emit_runtime_manifest ~tool_results_saved ~stated_paths failed =
  match t with
  | None | Some { continuation = Restart_cycle; on_deferred = _ } -> ()
  | Some { continuation = Resume_operation_checkpoint { operation_id; start }; on_deferred } ->
    (* Whether tool results were saved decides which way a stalled chat turn
       takes, so a turn never resumes and restarts at once. *)
    if tool_results_saved ()
    then (
      if Route.route_resumes_on_same_path failed.route
      then defer_same_path ~emit_runtime_manifest ~operation_id ~on_deferred ~stated_paths failed Checkpoint_saved)
    else (
      match start with
      | From_runtime_retry ->
        if (not failed.sent_before) && stalled_before_input failed
        then
          defer_same_path ~emit_runtime_manifest ~operation_id ~on_deferred ~stated_paths failed Request_not_sent
      | From_admitted_input { on_input_restart } ->
        (* Nothing saved and nothing resumed means nothing to resume from: the
           operation runs again from its admitted input. *)
        if Route.route_is_stall failed.route && on_input_restart ()
        then report_input_restart ~emit_runtime_manifest ~operation_id failed
      | From_other_continuation -> ())
;;

let wait_for_release
      t
      ~emit_runtime_manifest
      ~assignment_id
      ~attempt
      ~(first : Keeper_runtime_walk_evidence.held)
      ~others
      ~stated_paths
      ~failure
  =
  match t with
  | Some
      { continuation = Resume_operation_checkpoint { operation_id; start = From_runtime_retry }
      ; on_deferred
      } ->
    Log.Keeper.info
      "deferred operation %s to stated release wait (waiting_on=%s assignment=%s \
       release_at=%.0f)"
      (Keeper_operation_id.to_string operation_id)
      first.runtime_id
      assignment_id
      first.until;
    emit_same_path
      ~emit_runtime_manifest
      ~attempt
      ~runtime_id:first.runtime_id
      ~operation_id
      ~route:"wait_for_stated_release:provider_paths_waiting"
      Request_not_sent;
    on_deferred
      { Keeper_walk_order.assignment_id
      ; failed_runtime_id = first.runtime_id
      ; next_runtime_id = first.runtime_id
      ; later_runtime_ids = others
      ; failure
      ; resumed = Keeper_walk_order.Not_resumed
      ; retry_pacing = Keeper_walk_order.Follow_standing
      ; stated_paths
      }
  | Some
      { continuation =
          ( Resume_operation_checkpoint
              { operation_id = _; start = From_admitted_input _ | From_other_continuation }
          | Restart_cycle )
      ; on_deferred = _
      }
  | None -> ()
;;
