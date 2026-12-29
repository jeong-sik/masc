(** Tool_agent_timeline - Unified agent activity timeline.

    Collects events from multiple data sources and merges them into
    a single chronological timeline for a given agent.

    Data sources:
    - Agent session status
    - Task state transitions
    - Broadcast messages
    - Tool calls and completed turns, from the activity events
    - A Keeper's chat, read by the caller
*)

open Tool_args

type tool_result = Tool_result.result

type context = {
  config : Workspace.config;
  agent_name : string;
}

let parse_iso_timestamp value = Time_codec.parse_rfc3339_opt value

module Usage = Agent_timeline_usage

(* What a timeline row records. Every kind is produced in this module and the
   summary counts by kind, so the set is closed here; a turn carries the
   numbers the summary adds up. *)
type event_kind =
  | Session_bound
  | Task_claimed
  | Task_started
  | Task_completed
  | Task_cancelled
  | Broadcast
  | Tool_call
  | Turn_completed of Usage.turn
  | Chat

let event_kind_to_string = function
  | Session_bound -> "session_bound"
  | Task_claimed -> "task_claimed"
  | Task_started -> "task_started"
  | Task_completed -> "task_completed"
  | Task_cancelled -> "task_cancelled"
  | Broadcast -> "broadcast"
  | Tool_call -> "tool_call"
  | Turn_completed _ -> "turn_completed"
  | Chat -> "chat"
;;

(* Event type for the unified timeline *)
type timeline_event = {
  ts : float;
  ts_iso : string;
  kind : event_kind;
  detail : Yojson.Safe.t;
}

let dashboard_surface = "masc_agent_timeline"
let dashboard_source = "agent_timeline_read_model"
let turn_completed_tag = Activity_event_kind.to_string (Keeper_turn Completed)

let dashboard_retention_json =
  `Assoc
    [
      ("scope", `String "multi_source_tail");
      ("session_scope", `String "current_agent_record");
      ("roster_sources", `List [`String "agent_record"; `String "workspace_state"; `String "keeper_registry"]);
      ( "durable_store",
        `String
          ".masc/agents/*.json + .masc/tasks/*.json + \
           .masc/messages/*.json + \
           .masc/activity-events/YYYY-MM/YYYY-MM-DD.jsonl + \
           .masc/keeper_chat/*.jsonl" );
      ( "durable_stores",
        `List
          [
            `String ".masc/agents/*.json";
            `String ".masc/tasks/*.json";
            `String ".masc/messages/*.json";
            `String ".masc/activity-events/YYYY-MM/YYYY-MM-DD.jsonl";
            `String ".masc/keeper_chat/*.jsonl";
          ] );
      ( "activity_event_kinds",
        `List
          (List.map (fun kind -> `String kind)
             (Activity_event_kind.tool_execution_tags @ [ turn_completed_tag ])) );
    ]

let event_to_json (e : timeline_event) : Yojson.Safe.t =
  `Assoc
    [
      ("ts", `String e.ts_iso);
      ("type", `String (event_kind_to_string e.kind));
      ("detail", e.detail);
    ]


(* A keeper is written everywhere under its keeper_name. The
   only second form is the Activity_graph entity key ("keeper:<name>"),
   which is a kind namespace, not a spelling of the identity. *)
let identity_matches ~(agent_name : string) (candidate : string) : bool =
  String.equal candidate agent_name
  || String.equal candidate ("keeper:" ^ agent_name)

let activity_event_matches_agent ~(agent_name : string) (e : Activity_graph.event) =
  let actor_matches =
    match e.actor with
    | Some a -> identity_matches ~agent_name a.id
    | None -> false
  in
  actor_matches
  || Safe_ops.json_string_opt "keeper_name" e.payload = Some agent_name
  || Safe_ops.json_string_opt "agent_name" e.payload = Some agent_name
  || Safe_ops.json_string_opt "name" e.payload = Some agent_name

(* Membership and registry rows have synthetic timestamps. Their presence is
   useful context, but contributes no event or active time. *)
let agent_events (config : Workspace.config) ~agent_name =
  let rows, failures = Workspace.get_active_agent_sources_observed config in
  let matches =
    List.filter (fun ((a : Masc_domain.agent), _) -> identity_matches ~agent_name a.name) rows
  in
  let sources =
    List.map
      (fun (_, source) ->
        match source with
        | Workspace.Agent_record -> `String "agent_record"
        | Workspace.Workspace_state -> `String "workspace_state"
        | Workspace.Keeper_registry -> `String "keeper_registry")
      matches
  in
  let records = List.filter_map Workspace.recorded_agent matches in
  let events =
    List.filter_map
      (fun (a : Masc_domain.agent) ->
         Option.map
           (fun ts ->
             { ts
             ; ts_iso = a.session_bound_at
             ; kind = Session_bound
             ; detail =
                 `Assoc
                   [ "source", `String "agent_record"
                   ; "workspace", `Null
                   ; "status", `String (Masc_domain.agent_status_to_string a.status)
                   ; "current_task", Json_encode.string_opt a.current_task
                   ]
             })
           (parse_iso_timestamp a.session_bound_at))
      records
  in
  let observation =
    `Assoc
      [ "sources", `List sources
      ; "invalid_session_timestamps", `Int (List.length records - List.length events)
      ; "read_failures", `List (List.map (fun detail -> `String detail) failures)
      ]
  in
  events, observation
;;

(* Collect task-related events for an agent *)
let task_events (config : Workspace.config) ~agent_name :
    timeline_event list =
  let tasks = Workspace.get_tasks_safe config in
  tasks
  |> List.filter_map (fun (task : Masc_domain.task) ->
         match task.task_status with
         | Masc_domain.Claimed { assignee; claimed_at }
           when identity_matches ~agent_name assignee -> (
             match parse_iso_timestamp claimed_at with
             | Some ts ->
                 Some
                   {
                     ts;
                     ts_iso = claimed_at;
                     kind = Task_claimed;
                     detail =
                       `Assoc
                         [
                           ("task_id", `String task.id);
                           ("title", `String task.title);
                           ("priority", `Int task.priority);
                         ];
                   }
             | None -> None)
         | Masc_domain.InProgress { assignee; started_at }
           when identity_matches ~agent_name assignee -> (
             match parse_iso_timestamp started_at with
             | Some ts ->
                 Some
                   {
                     ts;
                     ts_iso = started_at;
                     kind = Task_started;
                     detail =
                       `Assoc
                         [
                           ("task_id", `String task.id);
                           ("title", `String task.title);
                           ("priority", `Int task.priority);
                         ];
                   }
             | None -> None)
         | Masc_domain.Done { assignee; completed_at; notes }
           when identity_matches ~agent_name assignee -> (
             match parse_iso_timestamp completed_at with
             | Some ts ->
                 Some
                   {
                     ts;
                     ts_iso = completed_at;
                     kind = Task_completed;
                     detail =
                       `Assoc
                         [
                           ("task_id", `String task.id);
                           ("title", `String task.title);
                           ("priority", `Int task.priority);
                           ( "notes", Json_encode.string_opt notes );
                         ];
                   }
             | None -> None)
         | Masc_domain.Cancelled { cancelled_by; cancelled_at; reason }
           when identity_matches ~agent_name cancelled_by -> (
             match parse_iso_timestamp cancelled_at with
             | Some ts ->
                 Some
                   {
                     ts;
                     ts_iso = cancelled_at;
                     kind = Task_cancelled;
                     detail =
                       `Assoc
                         [
                           ("task_id", `String task.id);
                           ("title", `String task.title);
                           ( "reason", Json_encode.string_opt reason );
                         ];
                   }
             | None -> None)
         | Types_core.Todo | Types_core.AwaitingVerification _
         | (Claimed _|InProgress _|Done _|Cancelled _) -> None)

(* Collect broadcast messages from agent *)
let message_events (config : Workspace.config) ~agent_name ~limit :
    timeline_event list =
  (* [limit] counts THIS agent's messages. Reading a global window and
     filtering afterwards made it count everyone's, so a busy fleet crowded
     this agent out of its own timeline before the filter ran. *)
  let messages =
    Workspace.get_messages_matching config ~since_seq:0 ~limit
      ~keep:(fun (m : Masc_domain.message) ->
        identity_matches ~agent_name m.from_agent)
  in
  messages
  |> List.filter_map (fun (m : Masc_domain.message) ->
         match parse_iso_timestamp m.timestamp with
         | Some ts ->
             Some
               {
                 ts;
                 ts_iso = m.timestamp;
                 kind = Broadcast;
                 detail =
                   `Assoc
                     [
                       ("content", `String m.content);
                       ("type", `String m.msg_type);
                       ( "mention", Json_encode.string_opt m.mention );
                     ];
               }
         | None -> None)

(* A tool call. Two producers write one: the external MCP dispatch path and a
   Keeper's own turn. Both share the tool_name/success/duration_ms payload.
   A name that is no Keeper is answered without asking who reads it, so no event
   holds the words of its call. *)
let tool_call_event (e : Activity_graph.event) : timeline_event =
  let e = Tool_execution_row.without_words e in
  let ts = Float.of_int e.ts_ms /. 1000.0 in
  let tool_name =
    Safe_ops.json_string ~default:"unknown" "tool_name" e.payload
  in
  let disposition = Yojson.Safe.Util.member "disposition" e.payload in
  let success =
    match Tool_measurement.disposition_of_yojson disposition with
    | Ok value -> Tool_measurement.terminal_success value
    | Error _ ->
      (* A negative acknowledgement still identifies a failed call. A
         positive one alone cannot distinguish completion from deferral. *)
      (match Safe_ops.json_bool_opt "success" e.payload with
       | Some false -> Some false
       | Some true | None -> None)
  in
  let duration_ms =
    Safe_ops.json_int ~default:0 "duration_ms" e.payload
  in
  let source_str = Safe_ops.json_string_opt "source" e.payload in
  let keeper_turn_id = Safe_ops.json_int_opt "keeper_turn_id" e.payload in
  let agent_core_turn = Safe_ops.json_int_opt "agent_core_turn" e.payload in
  let task_id = Safe_ops.json_string_opt "task_id" e.payload in
  let provider = Safe_ops.json_string_opt "provider" e.payload in
  let typed_outcome = Yojson.Safe.Util.member "typed_outcome" e.payload in
  {
    ts;
    ts_iso = e.ts_iso;
    kind = Tool_call;
    detail =
      `Assoc
        [
          ("tool_name", `String tool_name);
          ("disposition", disposition);
          ("success", Json_encode.bool_opt success);
          ("duration_ms", `Int duration_ms);
          ("source", Json_encode.string_opt source_str);
          ("keeper_turn_id", Json_encode.int_opt keeper_turn_id);
          ("agent_core_turn", Json_encode.int_opt agent_core_turn);
          ("task_id", Json_encode.string_opt task_id);
          ("provider", Json_encode.string_opt provider);
          ("typed_outcome", typed_outcome);
        ];
  }
;;

let turn_completed_event (e : Activity_graph.event) : timeline_event =
  let ts = Float.of_int e.ts_ms /. 1000.0 in
  let keeper_name = Safe_ops.json_string ~default:"unknown" "keeper_name" e.payload in
  let usage = Usage.read e.payload in
  let cache_creation_tokens =
    Safe_ops.json_int_opt "cache_creation_tokens" e.payload
  in
  let cache_read_tokens = Safe_ops.json_int_opt "cache_read_tokens" e.payload in
  let cache_miss_input_tokens =
    Safe_ops.json_int_opt "cache_miss_input_tokens" e.payload
  in
  let latency_ms = Safe_ops.json_int_opt "latency_ms" e.payload in
  let model_used = Safe_ops.json_string ~default:"unknown" "model_used" e.payload in
  let work_kind =
    Turn_mode_codec.work_kind_of_json e.payload
    |> Option.value ~default:"unknown"
  in
  let context_ratio = Safe_ops.json_float_opt "context_ratio" e.payload in
  let tools_used = Safe_ops.json_string_list "tools_used" e.payload in
  let m key = Option.value ~default:`Null (Json_util.assoc_member_opt key e.payload) in
  let optional_fields =
    let reasoning =
      match m "reasoning_tokens" with
      | `Int n -> [("reasoning_tokens", `Int n)]
      | _ -> []
    in
   let tps =
     match m "tokens_per_second" with
     | `Float v -> [("tokens_per_second", `Float v)]
     | _ -> []
   in
   let prompt_tps =
     match m "prompt_per_second" with
     | `Float v -> [("prompt_per_second", `Float v)]
     | _ -> []
   in
   let hw_decode_tps =
     match m "hw_decode_tokens_per_second" with
     | `Float v -> [("hw_decode_tokens_per_second", `Float v)]
     | _ -> []
   in
    reasoning @ tps @ prompt_tps @ hw_decode_tps
  in
  {
    ts;
    ts_iso = e.ts_iso;
    kind = Turn_completed usage;
    detail =
      `Assoc
        ([
          ("keeper_name", `String keeper_name);
          ("cache_creation_tokens", Json_encode.int_opt cache_creation_tokens);
          ("cache_read_tokens", Json_encode.int_opt cache_read_tokens);
          ("cache_miss_input_tokens", Json_encode.int_opt cache_miss_input_tokens);
          ("latency_ms", Json_encode.int_opt latency_ms);
          ("model_used", `String model_used);
          ("work_kind", `String work_kind);
          ("context_ratio", Json_encode.float_opt context_ratio);
          ("tools_used", `List (List.map (fun s -> `String s) tools_used));
        ] @ Usage.fields usage @ optional_fields);
  }
;;

let timeline_event_of_activity ~include_tool_calls (e : Activity_graph.event) =
  match Activity_event_kind.of_string e.kind with
  | Keeper_turn Completed -> Some (turn_completed_event e)
  | Tool_execution (External_tool_called | Keeper_in_turn_tool_executed) ->
    if include_tool_calls then Some (tool_call_event e) else None
  | Keeper_turn (Input_required | Blocked | Cancelled | Skipped) | Other _ -> None
;;

(* This agent's newest [limit] tool calls and turns since [cutoff], and how
   many rows on the way were not an event. [limit] counts the agent's own
   events, so a busy workspace cannot crowd them out. The read runs on a
   worker: a quiet agent's answer can take whole day files. *)
let activity_events (config : Workspace.config) ~agent_name ~cutoff ~limit
    ~include_tool_calls =
  let shown e = Option.is_some (timeline_event_of_activity ~include_tool_calls e) in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Activity_graph.newest config ~since:cutoff ~limit
      ~keep:(fun e -> activity_event_matches_agent ~agent_name e && shown e)
      ())
  |> Result.map (fun (read : Activity_graph.newest) ->
    ( List.filter_map (timeline_event_of_activity ~include_tool_calls) read.events
    , read.unreadable_rows ))
;;

(* Neutral projection of one keeper chat line for the timeline. The chat
   store (.masc/keeper_chat/<keeper>.jsonl) lives in the keeper subsystem,
   and this tool module must not reference it. So a keeper-aware caller
   reads the store, drops tool rows, and passes the surviving user/assistant
   lines in as [chat_line] values via [build_timeline]'s [load_chat]. This
   module only maps that neutral data into timeline events. *)
type chat_role =
  | Chat_user
  | Chat_assistant
  | Chat_operator_reply

let chat_role_to_string = function
  | Chat_user -> "user"
  | Chat_assistant -> "assistant"
  | Chat_operator_reply -> "operator_reply"

type chat_line = {
  cl_role : chat_role;
  cl_content : string;
  cl_ts : float;
  cl_connector : string option;  (** dashboard | discord | slack | agent | ... *)
  cl_conversation_id : string option;
}

type chat_failure =
  | Invalid_cursor
  | Stale_cursor
  | Invalid_row
  | Row_exceeds_window
  | Io_error

type chat_stop = Exhausted | More_history | Read_failed of chat_failure

type chat_observation =
  | Out_of_scope
  | Read of { lines : chat_line list; pages : int; stop : chat_stop }

type chat_reader = since:float -> until:float -> limit:int -> chat_observation

let chat_failure_code = function
  | Invalid_cursor -> "invalid_cursor"
  | Stale_cursor -> "stale_cursor"
  | Invalid_row -> "invalid_row"
  | Row_exceeds_window -> "row_exceeds_window"
  | Io_error -> "io_error"
;;

let observed_chat = function
  | Out_of_scope -> [], `Assoc [ "status", `String "out_of_scope" ]
  | Read { lines; pages; stop } ->
    let status, failure =
      match stop with
      | Exhausted -> "complete", None
      | More_history -> "limited", None
      | Read_failed reason ->
        (if pages = 0 then "unreadable" else "partial"), Some (chat_failure_code reason)
    in
    lines,
    `Assoc
      [ "status", `String status
      ; "order", `String "append"
      ; "pages_read", `Int pages
      ; "matched_lines", `Int (List.length lines)
      ; "read_failure", Json_encode.string_opt failure
      ]
;;

(* Map keeper chat lines into timeline events. Granularity mirrors
   [message_events]: one event per user/assistant line. That store is the
   sole record of keeper<->operator conversation turns — the activity-event
   log the other sources read carries autonomous turns but no chat, so
   before this source a keeper's chat time and actions were absent from the
   timeline entirely (task-1647). Ordering within a turn (user before
   assistant, which share one ts) is preserved by the stable sort in
   [build_timeline]; no timestamp is fabricated. *)
let chat_events (lines : chat_line list) : timeline_event list =
  List.map
    (fun (l : chat_line) ->
      {
        ts = l.cl_ts;
        ts_iso = Masc_domain.iso8601_of_unix_seconds l.cl_ts;
        kind = Chat;
        detail =
          `Assoc
            [
              ("role", `String (chat_role_to_string l.cl_role));
              ("content", `String l.cl_content);
              ("source", Json_encode.string_opt l.cl_connector);
              ( "conversation_id",
                Json_encode.string_opt l.cl_conversation_id );
            ];
      })
    lines

type summary = {
  tasks_completed : int;
  tasks_claimed : int;
  messages_sent : int;
  tool_calls : int;
  chat_messages : int;
  turns_completed : int;
  usage : Usage.t;
}

let empty_summary =
  {
    tasks_completed = 0;
    tasks_claimed = 0;
    messages_sent = 0;
    tool_calls = 0;
    chat_messages = 0;
    turns_completed = 0;
    usage = Usage.empty;
  }

let add_to_summary summary event =
  match event.kind with
  | Task_completed -> { summary with tasks_completed = summary.tasks_completed + 1 }
  | Task_claimed -> { summary with tasks_claimed = summary.tasks_claimed + 1 }
  | Broadcast -> { summary with messages_sent = summary.messages_sent + 1 }
  | Tool_call -> { summary with tool_calls = summary.tool_calls + 1 }
  | Chat -> { summary with chat_messages = summary.chat_messages + 1 }
  | Turn_completed usage ->
    {
      summary with
      turns_completed = summary.turns_completed + 1;
      usage = Usage.add summary.usage usage;
    }
  | Session_bound | Task_started | Task_cancelled -> summary
;;

(* Build the full timeline. [load_chat] is the keeper-aware chat reader
   injected by the caller (see [chat_line]); it defaults to producing no
   chat events so this module never depends on the keeper subsystem. *)
let build_timeline ?load_chat
    (config : Workspace.config) ~agent_name ~since_hours ~limit
    ~include_tasks ~include_tool_calls =
  let open Result.Syntax in
  let now = Time_compat.now () in
  let cutoff = now -. (since_hours *. Masc_time_constants.hour) in
  let limit = max 0 limit in
  let lookahead = if limit = max_int then limit else limit + 1 in
  let+ activity_evts, unreadable_activity_rows =
    activity_events config ~agent_name ~cutoff ~limit:lookahead ~include_tool_calls
  in
  let chat =
    match load_chat with
    | None -> Out_of_scope
    | Some read -> read ~agent_name ~since:cutoff ~until:now ~limit:(max 1 limit)
  in
  let lines, chat_observation = observed_chat chat in
  let agent_evts, session_observation = agent_events config ~agent_name in
  let all_events =
    let task_evts =
      if include_tasks then task_events config ~agent_name
      else []
    in
    let msg_evts = message_events config ~agent_name ~limit:lookahead in
    let chat_evts = chat_events lines in
    agent_evts @ task_evts @ msg_evts @ activity_evts @ chat_evts
  in
  (* Filter by time cutoff and sort chronologically. [stable_sort] (not
     [sort]) so events sharing a timestamp keep their source order — a
     chat turn's user and assistant lines share one ts (Keeper_chat_store
     writes them together), and structural trace order must survive the
     merge rather than being scrambled by an unstable sort. No timestamp
     is rewritten to force order. *)
  let filtered =
    all_events
    |> List.filter (fun e -> Stdlib.Float.compare e.ts cutoff >= 0)
    |> List.stable_sort (fun a b -> Stdlib.Float.compare a.ts b.ts)
  in
  (* Truncate to limit — keep the most recent events (tail of sorted list) *)
  let events =
    let len = List.length filtered in
    if len > limit then
      let drop = len - limit in
      let rec skip n = function
        | [] -> []
        | _ :: rest when n > 0 -> skip (n - 1) rest
        | remaining -> remaining
      in
      skip drop filtered
    else filtered
  in
  let limit_exceeded =
    if List.length filtered > limit then `Bool true
    else
      match chat with
      | Read { stop = (More_history | Read_failed _); _ } -> `Null
      | Read { stop = Exhausted; _ } | Out_of_scope -> `Bool false
  in
  let summary = List.fold_left add_to_summary empty_summary events in
  (* Active duration: time between first and last event *)
  let active_duration_minutes =
    match (events, List.rev events) with
    | first :: _, last :: _ ->
        let diff = last.ts -. first.ts in
        Float.round (diff /. 60.0)
    | _ -> 0.0
  in
  let since_iso = Masc_domain.iso8601_of_unix_seconds cutoff in
  let now_iso = Masc_domain.now_iso () in
  `Assoc
    [
      ("dashboard_surface", `String dashboard_surface);
      ("source", `String dashboard_source);
      ("retention", dashboard_retention_json);
      ("generated_at_iso", `String now_iso);
      ("agent", `String agent_name);
      ( "period",
        `Assoc [ ("from", `String since_iso); ("to", `String now_iso) ] );
      ("events", `List (List.map event_to_json events));
      ("unreadable_activity_rows", `Int unreadable_activity_rows);
      ("session_observation", session_observation);
      ("chat_observation", chat_observation);
      ("limit_exceeded", limit_exceeded);
      ( "summary",
        `Assoc
          ([
            ("tasks_completed", `Int summary.tasks_completed);
            ("tasks_claimed", `Int summary.tasks_claimed);
            ("messages_sent", `Int summary.messages_sent);
            ("tool_calls", `Int summary.tool_calls);
            ("chat_messages", `Int summary.chat_messages);
            ("turns_completed", `Int summary.turns_completed);
            ("active_duration_minutes", `Float active_duration_minutes);
            ("total_events", `Int (List.length events));
          ] @ Usage.summary summary.usage) );
    ]

(* The declaration and the closed vocabulary live in
   [Tool_schemas_agent_timeline], beside every other surface's. *)
let schemas : Masc_domain.tool_schema list = Tool_schemas_agent_timeline.schemas

type target =
  | Keeper of
      { keeper_name : Keeper_id.Keeper_name.t
      ; load_chat : Keeper_id.Keeper_name.t -> chat_reader
      }
  | Agent of string

let handle_agent_timeline ?target ~tool_name ~start_time (ctx : context) args
  : Tool_result.result
  =
  let agent_name, load_chat =
    match target with
    | Some (Keeper { keeper_name; load_chat = load_keeper_chat }) ->
      ( Keeper_id.Keeper_name.to_string keeper_name
      , Some (fun ~agent_name:(_ : string) -> load_keeper_chat keeper_name) )
    | Some (Agent raw) -> raw, None
    | None -> get_string args "agent_name" "", None
  in
  if String.length agent_name = 0 then
    error_result_typed
      ~tool_name
      ~start_time
      ~code:Validation_error
      "agent_name is required"
  else
    let since_hours = get_float args "since_hours" 24.0 in
    let limit = get_int args "limit" 50 in
    let include_tasks = get_bool args "include_tasks" true in
    let include_tool_calls = get_bool args "include_tool_calls" true in
    match
      build_timeline ?load_chat ctx.config ~agent_name ~since_hours ~limit
        ~include_tasks ~include_tool_calls
    with
    | Ok json -> Tool_result.make_ok ~tool_name ~start_time ~data:json ()
    | Error error ->
      error_result_typed
        ~tool_name
        ~start_time
        ~code:Internal_error
        ("the activity events could not be read: "
         ^ Dated_jsonl.read_error_to_string error)

let dispatch ?target (ctx : context) ~name ~args : Tool_result.result option =
  let start = Tool_timing.start () in
  match Tool_schemas_agent_timeline.operation_of_tool_name name with
  | None -> None
  | Some Tool_schemas_agent_timeline.Agent_timeline ->
      Some
        (handle_agent_timeline ?target ~tool_name:name ~start_time:start ctx args)

(* ================================================================ *)
(* Tool_spec registration                                           *)
(* ================================================================ *)

(* Registration walks the same list the router resolves against. *)
let () =
  List.iter
    (fun (_operation, (s : Masc_domain.tool_schema)) ->
      Tool_spec.register
        (Tool_spec.of_catalog
           ~name:s.name
           ~description:s.description
           ~module_tag:Tool_dispatch.Mod_agent_timeline
           ~input_schema:s.input_schema
           ~handler_binding:Tag_dispatch))
    Tool_schemas_agent_timeline.definitions
