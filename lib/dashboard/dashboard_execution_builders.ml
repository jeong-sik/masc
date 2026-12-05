include Dashboard_execution_helpers

(** Keeper lifecycle phase — deterministic from pause, health and activity
    timestamps. Serialized to string at JSON boundary only. *)
type keeper_lifecycle =
  | Lc_offline
  | Lc_active
  | Lc_idle

let keeper_lifecycle_to_string = function
  | Lc_offline -> "offline"
  | Lc_active -> "active"
  | Lc_idle -> "idle"

(** What the published keeper status says about progress. Kept separate from
    {!keeper_lifecycle} because a paused keeper is an operator decision, not a
    liveness reading, and reporting it as either offline or running is wrong.
    A failing keeper has its own value for a similar reason: its keepalive
    runs, so it is not offline, and its turns fail, so the live branch's
    "정상 동작 중" would be false. *)
type continuity_liveness =
  | Cl_offline
  | Cl_paused
  | Cl_failing
  | Cl_live

(** Keeper execution state — derived from lifecycle and turn metrics.
    Maps 1:1 with [tone] but serialized separately for dashboard consumers. *)
type keeper_execution_state = Exec_critical | Exec_warning | Exec_healthy

let keeper_execution_state_to_string = function
  | Exec_critical -> "critical"
  | Exec_warning -> "warning"
  | Exec_healthy -> "healthy"

(** Keeper action-age threshold (seconds).
    SSOT: [Env_config.Dashboard] module. *)
let keeper_action_stale_sec = Env_config.Dashboard.keeper_action_stale_sec

(* "who did or is doing it", which includes Done — that is
   [task_performer_of_status], not the ownership helper. The goal tree reads
   the same function, so both views name the same assignee for a completed
   Task. *)
let task_assignee (task : Masc_domain.task) =
  Masc_domain.task_performer_of_status task.task_status

let continuity_liveness_of_keeper keeper =
  let open Result.Syntax in
  (* Validate health even for a paused row; unknown wire state stays unread. *)
  let* health =
    let raw = string_field "health_state" (member_assoc "diagnostic" keeper) in
    match Keeper_status_runtime.keeper_health_of_string_opt raw with
    | Some value -> Ok value
    | None -> Error (Printf.sprintf "unknown health %S" raw)
  in
  let* paused =
    match Json_util.assoc_member_opt "paused" keeper with
    | None -> Ok false
    | Some (`Bool value) -> Ok value
    | Some other -> Error (Printf.sprintf "paused is not a boolean: %s" (Yojson.Safe.to_string other))
  in
  Ok (if paused then Cl_paused else match health with
    | Keeper_types.KH_offline -> Cl_offline
    | KH_failing -> Cl_failing
    | KH_healthy | KH_idle -> Cl_live)
;;

let continuity_row_of_keeper ~(now_ts : float) keeper
  : (continuity_context, string) result =
  let open Result.Syntax in
  let name = string_field "name" keeper in
  let status = string_field "status" keeper in
  let context_ratio =
    match member_assoc "context_ratio" keeper with
    | `Float value -> Some value
    | `Int value -> Some (float_of_int value)
    | _ -> None
  in
  let context_metrics_unavailable =
    member_assoc "context_metrics_unavailable" keeper
  in
  let context_provenance =
    match member_assoc "context_provenance" keeper with
    | `String _ as s -> s
    | _ ->
      if Option.is_some context_ratio
      then `String "measured"
      else `String "unavailable"
  in
  let context_metrics_unavailable_reason =
    match member_assoc "context_metrics_unavailable_reason" keeper with
    | `String _ as s -> s
    | _ ->
      (match member_assoc "reason" context_metrics_unavailable with
       | `String _ as s -> s
       | _ -> `Null)
  in
  let estimated_context_ratio =
    member_assoc "estimated_context_ratio" keeper
  in
  (* The last action is dated by the tool call log through [tool_audit_at],
     not by a keeper-meta mirror of it. The meta field this used to read was a
     lifetime string stamped on autonomous tool turns only, so a keeper acting
     on a reactive turn read as having never acted. *)
  let last_action_at =
    String_util.trim_nonempty (string_field "tool_audit_at" keeper)
  in
  let last_heartbeat_at =
    String_util.trim_nonempty (string_field "updated_at" keeper)
  in
  let last_signal_at = latest_iso_timestamp [ last_action_at; last_heartbeat_at ] in
  let last_action_ts = Dashboard_utils.parse_iso_opt last_action_at |> Option.value ~default:0.0 in
  let last_signal_ts = Dashboard_utils.parse_iso_opt last_signal_at |> Option.value ~default:0.0 in
  let last_action_age_s =
    if last_action_ts > 0.0 then max 0.0 (now_ts -. last_action_ts)
    else infinity
  in
  let effective_activity_age_s =
    if last_action_ts > 0.0 then last_action_age_s
    else if last_signal_ts > 0.0 then max 0.0 (now_ts -. last_signal_ts)
    else infinity
  in
  let int_field_default key json = Option.value ~default:0 (Json_util.assoc_int_opt key json) in
  let turn_count = int_field_default "turn_count" keeper in
  let* liveness = continuity_liveness_of_keeper keeper in
  let continuity_offline =
    match liveness with
    | Cl_offline -> true
    | Cl_paused | Cl_failing | Cl_live -> false
  in
  let lifecycle =
    if liveness = Cl_paused then Lc_idle
    else if continuity_offline then Lc_offline
    else if last_action_ts > 0.0 then Lc_active
    else Lc_idle
  in
  let (state, tone, note) =
    match liveness with
    | Cl_offline -> (Exec_critical, Tone_bad, "keeper 오프라인")
    | Cl_paused -> (Exec_warning, Tone_warn, "운영자 일시정지")
    (* The word and tone the dashboard already gives failing health
       (dashboard/src/lib/fleet-tone.ts), so this row and that chip say the
       same thing. *)
    | Cl_failing -> (Exec_critical, Tone_bad, "오류 발생")
    | Cl_live ->
      if effective_activity_age_s >= keeper_action_stale_sec then
        (Exec_warning, Tone_warn,
         Printf.sprintf "마지막 활동 %.0f시간 전" (effective_activity_age_s /. Masc_time_constants.hour))
      else
        (Exec_healthy, Tone_ok, "정상 동작 중")
  in
  let continuity = Printf.sprintf "Turns %d" turn_count in
  let focus =
    match String_util.trim_nonempty (string_field "current_task_id" keeper) with
    | Some task_id -> task_id
    | None -> "현재 작업 없음"
  in
  let latest_action_source =
    String_util.trim_nonempty (string_field "latest_action_source" keeper)
  in
  (* The row carries no private field of the Keeper: no tool name and no
     preview of what it said (RFC keeper-events-reach-their-readers D5). A
     Member reads this route ([Ready_read_signed_in]), and only an Admin session reads
     an Operator Keeper's private fields. *)
  Ok {
    tone_rank = Dashboard_utils.tone_rank tone;
    last_signal_ts;
    json =
      `Assoc
        ([
           ("name", `String name);
           ("portrait", member_assoc "portrait" keeper);
           ("candle_balance_milli", member_assoc "candle_balance_milli" keeper);
           ("keeper_id", member_assoc "keeper_id" keeper);
           ("status", `String status);
           ("tone", `String (Dashboard_utils.string_of_tone tone));
           ("state", `String (keeper_execution_state_to_string state));
           ("note", `String note);
           ("focus", `String focus);
           ("last_signal_at", Json_util.string_opt_to_json last_signal_at);
           ("turn_count", member_assoc "turn_count" keeper);
           ("context_ratio", Json_util.option_to_yojson (fun value -> `Float value) context_ratio);
           ("context_provenance", context_provenance);
           ("estimated_context_ratio", estimated_context_ratio);
           ("context_metrics_unavailable", context_metrics_unavailable);
           ("context_metrics_unavailable_reason", context_metrics_unavailable_reason);
           ("continuity", `String continuity);
           ("lifecycle", `String (keeper_lifecycle_to_string lifecycle));
           ("latest_tool_call_count", member_assoc "latest_tool_call_count" keeper);
           ("latest_action_source", Json_util.string_opt_to_json latest_action_source);
           ("tool_audit_source", member_assoc "tool_audit_source" keeper);
           ("tool_audit_at", member_assoc "tool_audit_at" keeper);
           ("last_heartbeat_at", Json_util.string_opt_to_json last_heartbeat_at);
           ("activation_mode", member_assoc "activation_mode" keeper);
           ( "model",
             Json_util.string_opt_to_json (String_util.trim_nonempty (string_field "active_model" (member_assoc "runtime_trust" keeper))) );
           ("emoji", `String agent_emoji);
           ("koreanName", `String name);
         ]);
  }

(* A runtime row this build cannot read still gets its place in the list:
   the operator sees which Keeper and why, and the rows of the Keepers that
   can be read are unaffected. Nothing in the row is a guess about the
   Keeper's state, so it carries no lifecycle, context or tool fields. *)
let unreadable_continuity_row ~name ~reason : continuity_context =
  let tone = Tone_bad in
  { tone_rank = Dashboard_utils.tone_rank tone
  ; last_signal_ts = 0.0
  ; json =
      `Assoc
        [ "name", `String name
        ; "tone", `String (Dashboard_utils.string_of_tone tone)
        ; "state", `String (keeper_execution_state_to_string Exec_critical)
        ; "note", `String (Printf.sprintf "Keeper 행을 읽을 수 없음: %s" reason)
        ; "focus", `String "읽을 수 없는 행"
        ]
  }

(* Issue #8645: removed dead [operation_severity ~status ~blocker_summary]
   helper — zero callers in lib/test, not exposed via .mli. The body
   also carried the #8605 anti-pattern (catch-all to [Tone_ok]). If
   future code needs status-based severity, re-introduce with a Variant
   input + exhaustive match instead of a string. *)

let task_operation_status (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.Todo | Masc_domain.Claimed _ | Masc_domain.InProgress _ -> Some "active"
  (* Awaiting verification is the normal completion lane,
     not a pause — it is waiting for an out-of-band authority verdict. *)
  | Masc_domain.AwaitingVerification _ -> Some "active"
  | Masc_domain.Done _ | Masc_domain.Cancelled _ -> None

let task_operation_severity (task : Masc_domain.task) =
  match task.task_status with
  (* Verification pending is not a warning tone. *)
  | Masc_domain.AwaitingVerification _ -> Tone_ok
  | Masc_domain.Todo | Masc_domain.Claimed _ | Masc_domain.InProgress _ -> Tone_ok
  | Masc_domain.Done _ | Masc_domain.Cancelled _ -> Tone_ok

let task_operation_updated_at (task : Masc_domain.task) =
  match task.task_status with
  | Masc_domain.Done { completed_at; _ } -> completed_at
  | Masc_domain.Cancelled { cancelled_at; _ } -> cancelled_at
  | Masc_domain.InProgress { started_at; _ } -> started_at
  | Masc_domain.AwaitingVerification { submitted_at; _ } -> submitted_at
  | Masc_domain.Claimed { claimed_at; _ } -> claimed_at
  | Masc_domain.Todo -> task.created_at

let task_operation_id (task : Masc_domain.task) =
  match task.execution_links.operation_id with
  | Some operation_id -> (
      match String_util.trim_nonempty operation_id with
      | Some operation_id -> operation_id
      | None -> task.id)
  | None -> task.id

let build_operation_contexts ~(tasks : Masc_domain.task list) =
  tasks
  |> List.filter_map (fun (task : Masc_domain.task) ->
         match task_operation_status task with
         | None -> None
         | Some status ->
           let operation_id = task_operation_id task in
           let updated_at = task_operation_updated_at task in
           let severity = task_operation_severity task in
           let last_seen_ts =
             Dashboard_utils.parse_iso_opt (Some updated_at) |> Option.value ~default:0.0
           in
           Some
             {
               operation_id;
               severity;
               last_seen_ts;
               json =
                 `Assoc
                   [
                     ("operation_id", `String operation_id);
                     ("status", `String status);
                     ("task_status", `String (Masc_domain.task_status_to_string task.task_status));
                     ("objective", `String task.title);
                     ("updated_at", `String updated_at);
                     ("source", `String "task_execution_links");
                     ("task_id", `String task.id);
                     ("severity", `String (Dashboard_utils.string_of_tone severity));
                     ( "handoff",
                       handoff_json ~surface:"dashboard_execution"
                         ?operation_id:(Some operation_id)
                         ~label:"Open task"
                         ~target_type:"task"
                         ~target_id:task.id
                         ~focus_kind:"task"
                         () );
                   ];
             })
  |> List.sort (fun left right ->
         let by_tone = Int.compare (Dashboard_utils.tone_rank right.severity) (Dashboard_utils.tone_rank left.severity) in
         if by_tone <> 0 then by_tone
         else Float.compare right.last_seen_ts left.last_seen_ts)

(* A declaration row is a Keeper that has never booted: it has no runtime
   health for [continuity_row_of_keeper] to read, so it has no continuity. The
   health guard there stays strict for every runtime row: a row it cannot read
   is listed as unreadable with the reason, never read as a default. *)
let build_continuity_briefs ~(now_ts : float) keepers : continuity_context list =
  keepers
  |> List.filter_map (fun keeper ->
         let name = string_field "name" keeper in
         if name = "" then None
         else
           match Keeper_declared_roster.row_kind_of_json keeper with
           | Ok Keeper_declared_roster.Declaration_row -> None
           | Ok Keeper_declared_roster.Runtime_row ->
             Some
               (match continuity_row_of_keeper ~now_ts keeper with
                | Ok row -> row
                | Error reason -> unreadable_continuity_row ~name ~reason)
           | Error reason -> Some (unreadable_continuity_row ~name ~reason))
  |> List.sort (fun (left : continuity_context) (right : continuity_context) ->
         let by_tone = Int.compare right.tone_rank left.tone_rank in
         if by_tone <> 0 then by_tone
         else Float.compare right.last_signal_ts left.last_signal_ts)

let earlier_deadline left right =
  match left, right with
  | None, deadline | deadline, None -> deadline
  | Some left, Some right -> Some (Float.min left right)
;;

let next_policy_change_unix ~now_ts ~keepers =
  let age_deadline ~since ~threshold =
    if since <= 0.0 || not (Float.is_finite since && Float.is_finite threshold)
    then None
    else
      let age = Float.max 0.0 (now_ts -. since) in
      if age >= threshold then None
      else
        let at = since +. threshold in
        if Float.is_finite at then Some at else None
  in
  let next_keeper next keeper =
    let last_action = Dashboard_utils.parse_iso_opt
        (String_util.trim_nonempty (string_field "tool_audit_at" keeper)) in
    let since = match last_action with
      | Some at when at > 0.0 -> at
      | Some _ | None ->
          latest_iso_timestamp
            [String_util.trim_nonempty (string_field "tool_audit_at" keeper);
             String_util.trim_nonempty (string_field "updated_at" keeper)]
          |> Dashboard_utils.parse_iso_opt |> Option.value ~default:0.0 in
    let next = match continuity_liveness_of_keeper keeper with
      | Ok Cl_live -> earlier_deadline next
          (age_deadline ~since ~threshold:keeper_action_stale_sec)
      | Ok (Cl_offline | Cl_paused | Cl_failing) | Error _ -> next in
    match Keeper_status_runtime.keeper_quiet_reason_of_string_opt
        (string_field "quiet_reason" (member_assoc "diagnostic" keeper)) with
    | Some Starting_up ->
      (match Dashboard_utils.parse_iso_opt (String_util.trim_nonempty (string_field "created_at" keeper)) with
       | Some at when at > 0.0 ->
           (* This row may have been rendered before the other rows. Its
              published startup state still owes this transition if assembly
              has already crossed the deadline. *)
           let at = Float.next_after
               (at +. Keeper_status_runtime.agent_staleness_threshold_s) infinity in
           if Float.is_finite at then earlier_deadline next (Some at) else next
       | Some _ | None -> next)
    | Some (Proactive_disabled | Keepalive_not_running | Never_started) | None -> next
  in
  List.fold_left next_keeper None keepers
;;
