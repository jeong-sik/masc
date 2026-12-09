(** Workspace_task_classify — State classification, task actor kind, working agents,
    event helpers.

    Extracted from Workspace_task to separate classification/observability helpers
    from task CRUD, claiming, and transitions.  All bindings are re-exported
    by [Workspace_task] via [include Workspace_task_classify]. *)

open Masc_domain
open! Workspace_utils
open! Workspace_state
open! Workspace_broadcast
open Workspace_backlog


type task_actor_kind =
  | Agent
  | Operator
  | System

let task_actor_kind_to_string = function
  | Agent -> "agent"
  | Operator -> "operator"
  | System -> "system"
;;

let trim_opt = Env_config_core.trim_opt

(* Agents who currently hold a Claimed or InProgress task.
    Used by the Hebbian hook to strengthen only against agents who are
    actively working, not everyone who happens to be joined.
    Falls back to active_agents if the backlog cannot be read. *)
let working_agents config =
  match read_backlog_r config with
  | Error _ -> (Workspace_state.read_state config).active_agents
  | Ok backlog ->
    List.filter_map
      (fun (t : task) ->
         match t.task_status with
         | Claimed { assignee; _ } | InProgress { assignee; _ } -> Some assignee
         | Todo | Done _ | Cancelled _ | AwaitingVerification _ -> None)
      backlog.tasks
    |> List.sort_uniq String.compare
;;

(** Update the on-disk agent state record under its own file lock.

    Task transitions ([claim], [complete], [cancel], …) need to
    reflect the new task assignment on the agent record at
    [<agents_dir>/<name>.json].  Every pre-existing call site in this
    module did the read→modify→write inline without holding any lock
    on that file — the enclosing [with_file_lock config backlog_path]
    only serializes backlog writers, not agent-state writers.  Sibling
    Other task writers correctly take
    [with_file_lock_r config agent_file], so concurrent
    workspace_task transitions cannot race and lose each other's updates.

    This helper centralises the pattern, takes [with_file_lock] on the
    agent file, and silently skips the write when the file is missing
    (the guard is backend-aware [path_exists config], so a Memory-backend
    workspace sees its own agent records).  It never blocks the caller on a missing/corrupt agent
    record — the backlog transition is the source of truth and the
    agent mirror is best-effort telemetry.  On JSON parse failure the
    error is logged with the agent name for diagnostic context. *)
let update_local_agent_state config ~agent_name f =
  let agent_file =
    Filename.concat (agents_dir config) (safe_filename agent_name ^ ".json")
  in
  if path_exists config agent_file
  then
    with_file_lock config agent_file (fun () ->
      let json = read_json config agent_file in
      match agent_of_yojson json with
      | Ok agent ->
        Workspace_agent_record.write config agent_file ~previous:(Some agent) (f agent)
      | Error msg ->
        Log.Misc.error "update_local_agent_state: parse failed for %s: %s" agent_name msg)
;;

let same_task_actor _config left right =
  String.equal left right
;;

(** Trim and drop blanks from a contract a caller stated. Shaping only — there
    is deliberately no counterpart that produces a contract from a task that
    lacks one. A criterion derived from the title ("Task scope satisfied:
    <title>") answers "what counts as done" with "being done", so a verifier
    reading it learns nothing and falls back to a standard of its own, which
    the worker never sees. A task states its criteria or has none, and
    [contract = None] says which. *)
let normalize_task_contract (contract : Masc_domain.task_contract) :
    Masc_domain.task_contract =
  { completion_contract = normalized_string_list contract.completion_contract
  ; required_evidence = normalized_string_list contract.required_evidence
  ; inspect_gate_evidence = normalized_string_list contract.inspect_gate_evidence
  ; verify_gate_evidence = normalized_string_list contract.verify_gate_evidence
  }
;;

(** Record which runtime carried the task out. Later identifiers win; blanks do
    not overwrite what is already recorded. *)
let merge_execution_links
      (existing : Masc_domain.task_execution_links)
      ?session_id
      ?operation_id
      ()
  =
  { session_id =
      (match trim_opt session_id with
       | Some _ as value -> value
       | None -> trim_opt existing.session_id)
  ; operation_id =
      (match trim_opt operation_id with
       | Some _ as value -> value
       | None -> trim_opt existing.operation_id)
  }
;;

(** Merge optional AGENT_CORE event_bus envelope identifiers (correlation_id,
    run_id) into the task activity payload. When both ids are absent the
    original payload is returned untouched, so existing callers compile
    and behave identically. *)
let merge_envelope_into_payload ?correlation_id ?run_id payload =
  let optional name = function
    | Some v -> [ name, `String v ]
    | None -> []
  in
  let extras = optional "correlation_id" correlation_id @ optional "run_id" run_id in
  if extras = []
  then payload
  else (
    match payload with
    | `Assoc fields -> `Assoc (fields @ extras)
    | _ ->
      Log.Misc.warn "emit_task_activity: non-Assoc payload, envelope fields skipped";
      payload)
;;

let emit_task_activity
    ?correlation_id
    ?run_id
    ?(actor_kind = Agent)
    config
    ~agent_name
    ~task_id
    ~kind
    ~payload
  =
  let payload = merge_envelope_into_payload ?correlation_id ?run_id payload in
  try
    (Atomic.get Workspace_hooks.activity_emit_fn)
      config
      ~actor:
        Workspace_hooks.
          { kind = task_actor_kind_to_string actor_kind
          ; id = agent_name
          }
      ~subject:Workspace_hooks.{ kind = "task"; id = task_id }
      ~kind
      ~payload
      ~tags:[ "task"; kind ]
      ()
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Misc.warn ~keeper_name:task_id
      "task activity emit failed (%s %s): %s"
      kind
      task_id
      (Printexc.to_string exn)
;;

(* Issue #8354: was a verbatim duplicate of [Masc_domain.task_status_to_string].
   Folded to a single-line alias so adding a 7th task_status constructor
   only requires updating [Types]. The local name is kept so caller
   sites (224, 269, 863, 870, 1019, 1020) need no churn. *)
let task_status_to_string = Masc_domain.task_status_to_string

(** Current assignee from the task status, for error messages.
    LLMs that see "Invalid transition: claimed -> release" have no way
    to tell whether they're trying to release someone else's task vs
    using the wrong action name. Surfacing the current assignee in the
    failure lets the LLM see the ownership mismatch and stop retrying.

    Evidence: 2026-04-16 /loop iter 4 — 12+/15 masc_transition failures
    are "Invalid transition: claimed -> release" from keepers trying to
    release tasks owned by a different keeper. *)
let task_assignee_of_status = Masc_domain.task_assignee_of_status

(** Issue #7646: symmetric to [task_assignee_of_status]. When a transition
    fails for a reason other than ownership mismatch, surface what actions ARE
    legal from the current state so the LLM stops guess-retrying.

    Derived from the FSM rather than restated beside it. This was a
    hand-maintained match whose own doc said "keep this in sync if you add new
    transitions there", while [Workspace_task_lifecycle.valid_next_actions] —
    which asks [decide] directly and therefore cannot drift — sat unused next
    to it. The hint can no longer disagree with the transition it describes.

    [same_agent:true]: the hint is shown to the actor that just failed a
    transition on a task it owns. Ownership mismatch is reported separately and
    suppresses this hint entirely, so the not-same-agent projection is never
    the one rendered. *)
let valid_next_actions_for_status (status : Masc_domain.task_status) =
  Workspace_task_lifecycle.valid_next_actions ~same_agent:true ~task_status:status
;;

let next_actions_hint status =
  match valid_next_actions_for_status status with
  | [] -> ""
  | xs ->
    Printf.sprintf
      ", valid_next_actions=[%s]"
      (String.concat ";" (List.map Masc_domain.task_action_to_string xs))
;;

let task_started_at_unix status =
  match status with
  | Masc_domain.Claimed { claimed_at; _ } -> Masc_domain.parse_iso8601_opt claimed_at
  | Masc_domain.InProgress { started_at; _ } -> Masc_domain.parse_iso8601_opt started_at
  | Masc_domain.AwaitingVerification { started_at; _ } ->
    Masc_domain.parse_iso8601_opt started_at
  | Masc_domain.Todo
  | Masc_domain.Done _
  | Masc_domain.Cancelled _ -> None
;;

let task_duration_ms_since ~now status =
  Option.bind (task_started_at_unix status) (fun started_at ->
    let ms = (now -. started_at) *. 1000.0 in
    if ms >= 0.0 && ms < Float.ldexp 1.0 (Sys.int_size - 1)
    then Some (int_of_float ms)
    else None)
;;

(* What a handoff says, as one sha256 hex. [updated_at] and [updated_by] are
   left out: the task tools stamp a new [updated_at] on every call, so the same
   handoff sent again would never hash the same. The evidence refs are a set:
   they are sorted and their repeats dropped. Every field is named in the
   pattern, so a field added to the handoff has to be placed here (warning 9
   in the dev build). *)
let handoff_content_digest
      ({ summary
       ; reason
       ; next_step
       ; failure_mode
       ; evidence_refs
       ; updated_at = _
       ; updated_by = _
       } :
        task_handoff_context)
  =
  let optional_field name = function
    | Some value -> [ name, `String value ]
    | None -> []
  in
  let content : Yojson.Safe.t =
    `Assoc
      ([ "summary", `String summary ]
       @ optional_field "reason" reason
       @ optional_field "next_step" next_step
       @ optional_field "failure_mode" failure_mode
       @ [ ( "evidence_refs"
           , `List
               (List.map
                  (fun evidence_ref -> `String evidence_ref)
                  (List.sort_uniq String.compare evidence_refs)) )
         ])
  in
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string content) |> to_hex)
;;

let task_transition_details
      ~from_status
      ~to_status
      ?notes
      ?reason
      ~(handoff : task_handoff_context option)
      ?duration_ms
      ()
  =
  let optional_field name = function
    | Some value -> [ name, value ]
    | None -> []
  in
  let performer_field name status =
    optional_field
      name
      (Option.map (fun performer -> `String performer) (task_performer_of_status status))
  in
  `Assoc
    ([ "from_status", `String (task_status_to_string from_status)
     ; "to_status", `String (task_status_to_string to_status)
     ]
     @ performer_field "from_performer" from_status
     @ performer_field "to_performer" to_status
     @ optional_field "notes" (Option.map (fun value -> `String value) notes)
     @ optional_field "reason" (Option.map (fun value -> `String value) reason)
     @ optional_field
         "handoff_digest"
         (Option.map (fun handoff -> `String (handoff_content_digest handoff)) handoff)
     @ optional_field "duration_ms" (Option.map (fun value -> `Int value) duration_ms))
;;

let observe_task_transition
      config
      ~agent_name
      ~task_id
      ~(transition : Masc_domain.task_action)
      ~details
  =
  (Atomic.get Workspace_hooks.observe_task_transition_fn)
    config
    ~agent_name
    ~task_id
    ~transition
    ~details
;;

(** SSOT structured event for [log_event] sink. Wraps [task_transition_details]
    with an envelope (type/agent/actor_kind/task/from_status/to_status/ts) so
    every transition log line carries the same schema. Optional [?action]
    carries the typed transition label used by the unified transition path. *)
let transition_log_event
      ?(actor_kind = Agent)
      ~agent_name
      ~task_id
      ~from_status
      ~to_status
      ?action
      ?notes
      ?reason
      ?duration_ms
      ?handoff_context
      ?replaced_unreadable_handoff
      ?assignee
      ?(now = now_iso ())
      ()
  : Yojson.Safe.t
  =
  let optional_field name = function
    | Some value -> [ name, value ]
    | None -> []
  in
  `Assoc
    ([ Workspace_task_loop_event.Key.event_type, `String Workspace_task_loop_event.transition_type
     ; "agent", `String agent_name
     ; "actor_kind", `String (task_actor_kind_to_string actor_kind)
     ; Workspace_task_loop_event.Key.transition_task, `String task_id
     ; Workspace_task_loop_event.Key.from_status, `String (task_status_to_string from_status)
     ; Workspace_task_loop_event.Key.to_status, `String (task_status_to_string to_status)
     ; Workspace_task_loop_event.Key.recorded_at, `String now
     ]
     (* The task's owner *before* this transition (the [from_status]
        assignee). Recorded so a foreign-completion check is a direct
        [actor <> assignee] comparison instead of reconstructing ownership from
        the claim stream — the latter is blind to any claim outside the audited
        window. [None] for Todo / Cancelled from-states (no owner). *)
     @ optional_field "assignee" (Option.map (fun v -> `String v) assignee)
     @ optional_field "action" (Option.map (fun v -> `String v) action)
     @ optional_field "notes" (Option.map (fun v -> `String v) notes)
     @ optional_field "reason" (Option.map (fun v -> `String v) reason)
     @ optional_field "duration_ms" (Option.map (fun v -> `Int v) duration_ms)
     @ optional_field
         "handoff_context"
         (Option.map Masc_domain.task_handoff_context_to_yojson handoff_context)
     (* #38219: the stored note this exit replaced because it could not be
        read. Present only then, so the raw value is recorded, not dropped. *)
     @ optional_field
         "replaced_unreadable_handoff"
         (Option.map
            Masc_domain.replaced_unreadable_handoff_to_yojson
            replaced_unreadable_handoff))
;;
