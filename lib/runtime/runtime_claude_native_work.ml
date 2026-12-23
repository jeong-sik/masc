open Runtime_claude_error.Shared_json
open Result.Syntax

type native_task_status = Runtime_native_tasks.status =
  | Task_pending | Task_running | Task_completed | Task_failed | Task_killed | Task_paused

type native_task_terminal = Runtime_native_tasks.terminal = Task_completed_notice | Task_failed_notice | Task_stopped_notice
type native_task_reason = Runtime_native_tasks.reason = Worker_restart
type native_task_boundary = Runtime_native_tasks.boundary = Task_terminal_unobserved | Task_terminal_observed

type native_task_usage = Runtime_native_tasks.usage =
  { total_tokens : int; tool_uses : int; duration_ms : int }
(** Provider task observations, never the root model's usage. [duration_ms]
    preserves the signed safe integer reported by the provider's wall-clock
    subtraction; a negative value neither fails nor terminates the task. *)

type native_task_event = Runtime_native_tasks.event =
  | Task_registered of
      { subagent_type : string option; is_backgrounded : bool option
      ; skip_transcript : bool option; ambient : bool option }
      (** Registration declares no task status. [None] means not reported. *)
  | Task_patched of
      { status : native_task_status option; is_backgrounded : bool option
      ; end_time : int option; total_paused_ms : int option }
      (** [total_paused_ms] retains signed safe integers; absence is
          unreported, not zero. [end_time] admission retains the separate
          nonnegative timestamp check. *)
  | Task_progress_reported of
      { usage : native_task_usage; last_tool_name : string option }
  | Task_terminal_reported of
      { outcome : native_task_terminal; reason : native_task_reason option
      ; usage : native_task_usage option; skip_transcript : bool option
      ; ambient : bool option }

type native_task_owner =
  { invocation : Runtime_claude_input_attribution.ticket
  ; task_id : string; run_id : string; call_id : string
  ; call_envelope_uuid : string; call_ordinal : int }
(** Exact root Agent occurrence that registered this task run. The call may
    already have returned an async launch result. [run_id] is opaque except
    for the provider-declared lexical ordering of runs of the same task. *)

type native_task_observation =
  { owner : native_task_owner; uuid : string; event : native_task_event
  ; boundary : native_task_boundary }
(** Invocation-local observations: explicit session/run identity, Native_full,
    unambiguous Root_response/Built_in Agent and provider root spawn depth.
    No ownership is inferred for run-less, unknown or child task frames.
    Raw prompt, summary, description, error and output-file bodies are excluded.
    Task termination does not terminate the native call, model response or turn.
    This client still returns on the first root result; post-result receiving
    requires a separate process/session lifetime implementation. *)

type native_agent_parent_witness =
  { invocation : Runtime_claude_input_attribution.ticket
  ; call_id : string
  ; call_envelope_uuid : string
  ; call_ordinal : int
  }

(* Native observations have the same parent scope as their SDK envelope.
   Retain closed/ambiguous identities for this invocation so replay cannot
   reopen an ended call or attach a heartbeat to a reused provider id. *)
type native_call_owner =
  { observation : Runtime_native_tools.observation
  ; scope : Runtime_claude_frame.assistant_scope
  ; envelope_uuid : string
  ; ordinal : int
  }

type native_call_state =
  | Native_open of native_call_owner
  | Native_closed of native_call_owner
  | Native_ambiguous

type heartbeat =
  { uuid : string
  ; progress_id : string
  ; parent_id : string
  ; tool_name : string
  ; elapsed_seconds : int
  }

type agent_retry_frame =
  { retry_uuid : string
  ; progress_id : string
  ; parent_id : string
  ; subagent_type : string
  ; note : Runtime_native_tools.retry_note option
  }

type task_frame =
  { task_uuid : string; task_id : string; run_id : string option
  ; tool_use_id : string option; root_registration : bool
  ; task_event : native_task_event }

type observed_progress =
  | Heartbeat_frame of heartbeat
  | Agent_retry_frame of agent_retry_frame
  | Task_frame of task_frame

type task_binding =
  | Task_unowned
  | Task_owned of
      { owner : native_task_owner; registration : native_task_event
      ; mutable boundary : native_task_boundary }

type task_run = { run_id : string; mutable binding : task_binding }

type retry_binding =
  { progress_id : string; agent : Runtime_native_tools.retry_agent; mutable pending : bool }

type native_call_registry =
  { invocation : Runtime_claude_input_attribution.ticket
  ; calls : (string, native_call_state) Hashtbl.t
  ; progress_uuids : (string, observed_progress) Hashtbl.t
  ; retry_bindings : (string, retry_binding) Hashtbl.t
  ; task_runs : (string, task_run) Hashtbl.t
  ; native_posture : Runtime_native_tools.posture
  }

type native_start =
  | Native_start_new
  | Native_start_active_replay
  | Native_start_closed_replay
  | Native_start_conflict

let same_native_owner left right =
  left.scope=right.scope && left.envelope_uuid=right.envelope_uuid
  && left.ordinal=right.ordinal && left.observation=right.observation
;;

let same_heartbeat left right =
  left.uuid=right.uuid && left.progress_id=right.progress_id
  && left.parent_id=right.parent_id && left.tool_name=right.tool_name
  && left.elapsed_seconds=right.elapsed_seconds
;;

let observe_native_start registry ~scope ~uuid ~ordinal observation =
  match Runtime_native_tools.call_id observation with
  | None -> Native_start_new
  | Some id ->
    let owner = {observation; scope; envelope_uuid=uuid; ordinal} in
    match Hashtbl.find_opt registry.calls id with
    | None -> Hashtbl.add registry.calls id (Native_open owner); Native_start_new
    | Some (Native_open previous) when same_native_owner previous owner -> Native_start_active_replay
    | Some (Native_closed previous) when same_native_owner previous owner -> Native_start_closed_replay
    | Some (Native_open _ | Native_closed _ | Native_ambiguous) ->
        Hashtbl.replace registry.calls id Native_ambiguous;
        Native_start_conflict
;;

let finish_native_call registry ~scope id =
  match Hashtbl.find_opt registry.calls id with
  | Some (Native_open owner) when scope=Some owner.scope ->
      Hashtbl.replace registry.calls id (Native_closed owner);
      Some owner.observation
  | Some (Native_open _) when scope=None ->
      (* An unattributed result cannot certify which call ended, and the
         remaining open row no longer has authority to receive heartbeats. *)
      Hashtbl.replace registry.calls id Native_ambiguous;
      None
  | Some (Native_open _ | Native_closed _ | Native_ambiguous) | None -> None
;;

let root_native_agent_parent registry ~call_id : native_agent_parent_witness option =
  match registry.native_posture, Hashtbl.find_opt registry.calls call_id with
  | Runtime_native_tools.Native_full,
    Some (Native_open {scope=Runtime_claude_frame.Root_response;envelope_uuid;ordinal;
            observation={origin=Built_in;tool_name=Some "Agent";_}}
        | Native_closed {scope=Runtime_claude_frame.Root_response;envelope_uuid;ordinal;
            observation={origin=Built_in;tool_name=Some "Agent";_}}) ->
      Some {invocation=registry.invocation;call_id;
        call_envelope_uuid=envelope_uuid;call_ordinal=ordinal}
  | (Native_full | Native_read | Native_none),
    ( Some
        ( Native_open
            { observation = { identity = Some _ | None
                            ; tool_name = Some _ | None
                            ; origin = Built_in | Mcp_wrapper }
            ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
            ; envelope_uuid = _; ordinal = _ }
        | Native_closed
            { observation = { identity = Some _ | None
                            ; tool_name = Some _ | None
                            ; origin = Built_in | Mcp_wrapper }
            ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
            ; envelope_uuid = _; ordinal = _ }
        | Native_ambiguous )
    | None ) -> None
;;

type heartbeat_ignored =
  | Not_heartbeat
  | Malformed_heartbeat
  | Other_session
  | Replayed_heartbeat
  | Conflicting_heartbeat
  | No_active_root_call

type heartbeat_projection =
  | Heartbeat_observed of Runtime_native_tools.action_identity * int
  | Heartbeat_ignored of heartbeat_ignored

let parse_native_heartbeat ~expected_session_id fields =
  let open Result.Syntax in
  let malformed = Error Malformed_heartbeat in
  let unique key = match List.filter (fun (name,_) -> name=key) fields with
    | [_,value] -> Ok value
    | [] | _::_ -> malformed in
  let string key =
    let* value = unique key in
    match value with `String value when String.trim value <> "" -> Ok value
    | _ -> malformed in
  match List.assoc_opt "heartbeat" fields with
  | None -> Error Not_heartbeat
  | Some _ ->
    let* heartbeat = unique "heartbeat" in
    let* () = match heartbeat with
      | `Bool true -> Ok () | `Bool false -> Error Not_heartbeat | _ -> malformed in
    let* session = string "session_id" in
    let* () = if session=expected_session_id then Ok () else Error Other_session in
    let* uuid = string "uuid" in
    let* progress_id = string "tool_use_id" in
    let* parent_id = string "parent_tool_use_id" in
    let* tool_name = string "tool_name" in
    let* elapsed = unique "elapsed_time_seconds" in
    let* elapsed_seconds = match Shared_types.Json_safe_integer.of_json elapsed with
      | Ok seconds when seconds >= 0 -> Ok seconds | Ok _ | Error _ -> malformed in
    Ok {uuid; progress_id; parent_id; tool_name; elapsed_seconds}
;;

let project_native_heartbeat registry ~expected_session_id fields =
  match parse_native_heartbeat ~expected_session_id fields with
  | Error reason -> Heartbeat_ignored reason
  | Ok heartbeat ->
    match Hashtbl.find_opt registry.progress_uuids heartbeat.uuid with
    | Some (Heartbeat_frame previous) when same_heartbeat previous heartbeat -> Heartbeat_ignored Replayed_heartbeat
    | Some (Heartbeat_frame _ | Agent_retry_frame _ | Task_frame _) ->
      Heartbeat_ignored Conflicting_heartbeat
    | None ->
      Hashtbl.add registry.progress_uuids heartbeat.uuid (Heartbeat_frame heartbeat);
      match Hashtbl.find_opt registry.calls heartbeat.parent_id with
      | Some (Native_open {scope=Runtime_claude_frame.Root_response;
          observation={origin=Runtime_native_tools.Built_in; tool_name=Some name; _}; _})
        when name=heartbeat.tool_name ->
          Heartbeat_observed (Runtime_native_tools.Call_id heartbeat.parent_id, heartbeat.elapsed_seconds)
      | Some
          ( Native_open
              { observation = { identity = Some _ | None
                              ; tool_name = Some _ | None
                              ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
              ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
              ; envelope_uuid = _; ordinal = _ }
          | Native_closed
              { observation = { identity = Some _ | None
                              ; tool_name = Some _ | None
                              ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
              ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
              ; envelope_uuid = _; ordinal = _ }
          | Native_ambiguous )
      | None ->
          Heartbeat_ignored No_active_root_call
;;

type retry_projection =
  | Retry_observed of Runtime_native_tools.action_identity * Runtime_native_tools.retry_observation
  | Retry_ignored

let parse_agent_retry ~expected_session_id fields =
  let open Option.Syntax in
  let unique key = match List.filter (fun (name,_) -> name=key) fields with
    | [_,value] -> Some value | [] | _::_ -> None in
  let string key = let* value = unique key in
    match value with `String value when String.trim value <> "" -> Some value | _ -> None in
  let* name = string "tool_name" in
  let* session = string "session_id" in
  if name <> "Agent" || session <> expected_session_id || List.mem_assoc "heartbeat" fields
     || not (List.for_all (fun (key,_) -> List.mem key Runtime_claude_frame.agent_retry_fields) fields) then None
  else
    let* elapsed = unique "elapsed_time_seconds" in
    let* () = match Shared_types.Json_safe_integer.of_json elapsed with Ok 0 -> Some () | Ok _ | Error _ -> None in
    let* retry_uuid = string "uuid" in
    let* progress_id = string "tool_use_id" in
    let* parent_id = string "parent_tool_use_id" in
    let* subagent_type = string "subagent_type" in
    let* note = match List.filter (fun (key,_) -> key="subagent_retry") fields with
      | [] -> Some None
      | [_,`Assoc note_fields] ->
          (match Runtime_native_tools.progress_of_json
            (`Assoc (("kind",`String "retry_reported")::("subagent_type",`String subagent_type)::note_fields)) with
           | Ok (Runtime_native_tools.Retry_observed (Retry_reported note)) -> Some (Some note)
           | Ok (Runtime_native_tools.Output_observed _) | Error _
           | Ok (Runtime_native_tools.Message_reported _)
           | Ok (Runtime_native_tools.Heartbeat_reported _)
           | Ok (Runtime_native_tools.Retry_observed (Runtime_native_tools.Retry_cleared _)) -> None)
      | [_] | _::_ -> None in
    Some {retry_uuid;progress_id;parent_id;subagent_type;note}
;;

let project_agent_retry registry ~expected_session_id fields =
  match parse_agent_retry ~expected_session_id fields with
  | None -> Retry_ignored
  | Some frame ->
      (* Like heartbeat, valid but unowned UUIDs stay observed so later call
         starts cannot adopt their replay. Malformed/foreign frames claim none. *)
      if Hashtbl.mem registry.progress_uuids frame.retry_uuid then Retry_ignored
      else begin
        Hashtbl.add registry.progress_uuids frame.retry_uuid (Agent_retry_frame frame);
        match registry.native_posture, Hashtbl.find_opt registry.calls frame.parent_id with
        | Runtime_native_tools.Native_full, Some (Native_open
            {scope=Runtime_claude_frame.Root_response;observation={origin=Built_in;tool_name=Some "Agent";_};_}) ->
            let binding = Hashtbl.find_opt registry.retry_bindings frame.parent_id in
            let matches (binding : retry_binding) = binding.progress_id=frame.progress_id
              && binding.agent.subagent_type=frame.subagent_type in
            let report observation = Retry_observed (Runtime_native_tools.Call_id frame.parent_id, observation) in
            (match frame.note, binding with
             | Some note, None ->
                 Hashtbl.add registry.retry_bindings frame.parent_id
                   {progress_id=frame.progress_id;agent=note.agent;pending=true};
                 report (Runtime_native_tools.Retry_reported note)
             | Some note, Some binding when binding.agent=note.agent ->
                 Hashtbl.replace registry.retry_bindings frame.parent_id
                   {progress_id=frame.progress_id;agent=note.agent;pending=true};
                 report (Runtime_native_tools.Retry_reported note)
             | None, Some binding when matches binding && binding.pending ->
                 binding.pending <- false; report (Runtime_native_tools.Retry_cleared binding.agent)
             | Some _, Some _ | None, (Some _ | None) -> Retry_ignored)
        | (Native_full | Native_read | Native_none),
          ( Some
              ( Native_open
                  { observation = { identity = Some _ | None
                                  ; tool_name = Some _ | None
                                  ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
                  ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
                  ; envelope_uuid = _; ordinal = _ }
              | Native_closed
                  { observation = { identity = Some _ | None
                                  ; tool_name = Some _ | None
                                  ; origin = Runtime_native_tools.Built_in | Runtime_native_tools.Mcp_wrapper }
                  ; scope = Runtime_claude_frame.Root_response | Runtime_claude_frame.Child_response _
                  ; envelope_uuid = _; ordinal = _ }
              | Native_ambiguous )
          | None ) -> Retry_ignored
      end
;;

let parse_task_frame ~expected_session_id fields =
  let open Option.Syntax in
  (* The narrowly admitted observation still receives the shared recursive
     duplicate-key check. Malformed telemetry is dropped, not a turn error. *)
  let* () = Result.to_option (validate_unique_object_keys
      ~stage:"task observation" ~path:"$" (`Assoc fields)) in
  let string = function `String value -> Some value | _ -> None in
  let identity = function
    | `String value when String.trim value <> "" -> Some value
    | _ -> None in
  let bool = function `Bool value -> Some value | _ -> None in
  let int value = Result.to_option (Shared_types.Json_safe_integer.of_json value) in
  let nonnegative_int value =
    Option.bind (int value) (fun value -> if value >= 0 then Some value else None) in
  let required parse key fields = Option.bind (List.assoc_opt key fields) parse in
  let optional parse key fields = match List.assoc_opt key fields with
    | None -> Some None | Some value -> Option.map Option.some (parse value) in
  let string_field key = required string key fields in
  let* subtype = string_field "subtype" in
  let* kind = Runtime_claude_frame.task_kind subtype in
  let* () = if List.for_all (fun (key,_) -> List.mem key (Runtime_claude_frame.task_fields kind)) fields
    then Some () else None in
  let* session_id = required identity "session_id" fields in
  let* () = if session_id=expected_session_id then Some () else None in
  let* task_uuid = required identity "uuid" fields in
  let* task_id = required identity "task_id" fields in
  let* run_id = optional identity "run_id" fields in
  let* tool_use_id = optional identity "tool_use_id" fields in
  let usage = function
    | `Assoc counts when List.for_all (fun (key,_) ->
        List.mem key ["total_tokens";"tool_uses";"duration_ms"]) counts ->
        let* total_tokens = required nonnegative_int "total_tokens" counts in
        let* tool_uses = required nonnegative_int "tool_uses" counts in
        let* duration_ms = required int "duration_ms" counts in
        Some {total_tokens;tool_uses;duration_ms}
    | _ -> None in
  let status = function
    | `String "pending" -> Some Task_pending | `String "running" -> Some Task_running
    | `String "completed" -> Some Task_completed | `String "failed" -> Some Task_failed
    | `String "killed" -> Some Task_killed | `String "paused" -> Some Task_paused
    | _ -> None in
  let* task_event, root_registration = match kind with
    | Runtime_claude_frame.Task_start ->
        let* _description = string_field "description" in
        let* _prompt = optional string "prompt" fields in
        let* _workflow = optional string "workflow_name" fields in
        let* subagent_type = optional string "subagent_type" fields in
        let* is_backgrounded = optional bool "is_backgrounded" fields in
        (* Claude 2.1.294 marks resumed tasks awaited by their caller.
           This scheduling observation does not prove spawning ownership. *)
        let* _awaited = optional bool "awaited" fields in
        let* skip_transcript = optional bool "skip_transcript" fields in
        let* ambient = optional bool "ambient" fields in
        let* task_type = optional string "task_type" fields in
        let* spawn_depth = optional int "spawn_depth" fields in
        let* parent_task_id = optional identity "parent_task_id" fields in
        let* owned_by_subagent = optional bool "owned_by_subagent" fields in
        (* SDK 2.1.292 defines depth 1 as top-level. An absent parent alone
           cannot prove root origin: untracked/workflow launchers lack it too. *)
        let root = task_type=Some "local_agent" && spawn_depth=Some 1
          && parent_task_id=None && owned_by_subagent<>Some true in
        Some (Task_registered {subagent_type;is_backgrounded;skip_transcript;ambient}, root)
    | Runtime_claude_frame.Task_update ->
        let* patch = match List.assoc_opt "patch" fields with
          | Some (`Assoc patch) when List.for_all (fun (key,_) -> List.mem key
              ["status";"description";"end_time";"total_paused_ms";"error";"is_backgrounded"]) patch -> Some patch
          | _ -> None in
        let* _description = optional string "description" patch in
        let* _error = optional string "error" patch in
        let* status = optional status "status" patch in
        let* is_backgrounded = optional bool "is_backgrounded" patch in
        let* end_time = optional nonnegative_int "end_time" patch in
        let* total_paused_ms = optional int "total_paused_ms" patch in
        Some (Task_patched {status;is_backgrounded;end_time;total_paused_ms}, false)
    | Runtime_claude_frame.Task_progress ->
        let* _description = string_field "description" in
        let* _summary = optional string "summary" fields in
        let* _subagent_type = optional string "subagent_type" fields in
        let* usage = required usage "usage" fields in
        let* last_tool_name = optional string "last_tool_name" fields in
        Some (Task_progress_reported {usage;last_tool_name}, false)
    | Runtime_claude_frame.Task_notification ->
        let* _summary = string_field "summary" in
        let* _output_file = string_field "output_file" in
        let* outcome = match List.assoc_opt "status" fields with
          | Some (`String "completed") -> Some Task_completed_notice
          | Some (`String "failed") -> Some Task_failed_notice
          | Some (`String "stopped") -> Some Task_stopped_notice
          | _ -> None in
        let* reason = optional (function `String "worker_restart" -> Some Worker_restart
          | _ -> None) "reason" fields in
        let* () = match reason,outcome with
          | Some Worker_restart,(Task_completed_notice|Task_failed_notice) -> None
          | None,_ | Some Worker_restart,Task_stopped_notice -> Some () in
        let* usage = optional usage "usage" fields in
        let* skip_transcript = optional bool "skip_transcript" fields in
        let* ambient = optional bool "ambient" fields in
        Some (Task_terminal_reported {outcome;reason;usage;skip_transcript;ambient}, false) in
  Some {task_uuid;task_id;run_id;tool_use_id;root_registration;task_event}
;;

let project_native_task registry ~expected_session_id fields =
  let open Option.Syntax in
  let* frame = parse_task_frame ~expected_session_id fields in
  if Hashtbl.mem registry.progress_uuids frame.task_uuid then None else begin
    (* Valid unowned identities stay seen across all metadata kinds. A replay
       cannot acquire a native owner that happened to appear later. *)
    Hashtbl.add registry.progress_uuids frame.task_uuid (Task_frame frame);
    let* run_id = frame.run_id in
    let emit owner boundary = Some {owner;uuid=frame.task_uuid;event=frame.task_event;boundary} in
    let register () =
      let binding =
        match frame.root_registration, frame.tool_use_id with
        | true, Some call_id ->
            (match root_native_agent_parent registry ~call_id with
             | Some parent ->
                 Task_owned {owner={invocation=parent.invocation;task_id=frame.task_id;
                     run_id;call_id=parent.call_id;call_envelope_uuid=parent.call_envelope_uuid;
                     call_ordinal=parent.call_ordinal};
                   registration=frame.task_event;boundary=Task_terminal_unobserved}
             | None -> Task_unowned)
        | false, (Some _ | None) | true, None -> Task_unowned in
      Hashtbl.replace registry.task_runs frame.task_id {run_id;binding};
      match binding with Task_owned {owner;boundary;_} -> emit owner boundary | Task_unowned -> None in
    match frame.task_event, Hashtbl.find_opt registry.task_runs frame.task_id with
    | Task_registered _, None -> register ()
    | Task_registered _, Some previous when String.compare run_id previous.run_id > 0 ->
        (* This ordering is the provider's declared per-task run contract.
           The opaque run string is never parsed as a timestamp or prefix. *)
        register ()
    | Task_registered _, Some previous when run_id=previous.run_id ->
        (match previous.binding with
         | Task_owned held when frame.root_registration
             && frame.tool_use_id=Some held.owner.call_id
             && frame.task_event=held.registration -> ()
         | Task_owned _ -> previous.binding <- Task_unowned
         | Task_unowned -> ());
        None
    | Task_registered _, Some _ -> None
    | (Task_patched _ | Task_progress_reported _ | Task_terminal_reported _), Some current
        when run_id=current.run_id ->
        (match current.binding with
         | Task_unowned -> None
         | Task_owned held ->
             if Option.exists (fun call_id -> call_id<>held.owner.call_id) frame.tool_use_id
             then None else
             match frame.task_event, held.boundary with
             | Task_patched {status;_}, Task_terminal_unobserved ->
                 (match status with
                  | Some (Task_completed | Task_failed | Task_killed) -> held.boundary <- Task_terminal_observed
                  | Some (Task_pending | Task_running | Task_paused) | None -> ());
                 emit held.owner held.boundary
             | Task_patched {status=(None | Some (Task_completed | Task_failed | Task_killed));_},
                 Task_terminal_observed ->
                 (* End-time/background metadata can change after a terminal
                    observation. Retain the patch without reopening the run. *)
                 emit held.owner held.boundary
             | Task_progress_reported _, Task_terminal_unobserved -> emit held.owner held.boundary
             | Task_terminal_reported _, (Task_terminal_unobserved | Task_terminal_observed) ->
                 (* The SDK allows a later notification to replace the task's
                    report. Its fresh UUID is another observation, not a reopen. *)
                 held.boundary <- Task_terminal_observed; emit held.owner held.boundary
             | (Task_patched {status=Some (Task_pending | Task_running | Task_paused);_}
                 | Task_progress_reported _), Task_terminal_observed
             | Task_registered _, (Task_terminal_unobserved | Task_terminal_observed) -> None)
    | (Task_patched _ | Task_progress_reported _ | Task_terminal_reported _), previous ->
        (* Losing a registration cannot make a later call with the same ID
           own the preceding task edge. Retain its exact run as unowned. *)
        (match previous with
         | None -> Hashtbl.add registry.task_runs frame.task_id {run_id;binding=Task_unowned}
         | Some old when String.compare run_id old.run_id > 0 ->
             Hashtbl.replace registry.task_runs frame.task_id {run_id;binding=Task_unowned}
         | Some _ -> ());
        None
  end
;;
