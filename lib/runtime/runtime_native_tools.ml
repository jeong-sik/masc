type posture =
  | Native_none
  | Native_read
  | Native_full
[@@deriving enumerate]

type posture_source =
  | Declared_on_disk
  | Program_defined of posture

let posture_source_of_required = function
  | None -> Declared_on_disk
  | Some posture -> Program_defined posture
;;

type action_identity =
  | Call_id of string
  | Provider_step of
      { conversation_id : string
      ; step_index : int
      }

type origin =
  | Built_in
  | Mcp_wrapper

type observation =
  { identity : action_identity option
  ; tool_name : string option
  ; origin : origin
  }

type exact_action = action_identity * string

type completion_outcome =
  | End_observed
  | Completion_unrecorded
  | Completion_reported
  | Error_reported
  | Decline_reported
  | Result_received of { is_error : bool option }
  | Unrecognized_status of string

type completion = { outcome : completion_outcome; exit_code : int option }
type finished = { observation : observation; completion : completion }

type retry_agent = { agent_id : string; subagent_type : string }
type retry_note =
  { agent : retry_agent; attempt : int; max_retries : int; retry_delay_ms : int
  ; error_status : int option; error_category : string }
type retry_observation = Retry_reported of retry_note | Retry_cleared of retry_agent

type progress =
  | Output_observed of { byte_count : int }
  | Message_reported of { message : string }
  | Heartbeat_reported of { elapsed_seconds : int }
  | Retry_observed of retry_observation

let retry_agent_fields agent =
  ["agent_id", `String agent.agent_id; "subagent_type", `String agent.subagent_type]

let progress_to_json = function
  | Retry_observed (Retry_cleared agent) ->
      `Assoc (("kind", `String "retry_cleared") :: retry_agent_fields agent)
  | Retry_observed (Retry_reported note) ->
      `Assoc (["kind", `String "retry_reported"; "attempt", `Int note.attempt;
        "max_retries", `Int note.max_retries; "retry_delay_ms", `Int note.retry_delay_ms;
        "error_status", Option.fold ~none:`Null ~some:(fun value -> `Int value) note.error_status;
        "error_category", `String note.error_category] @ retry_agent_fields note.agent)
  | Heartbeat_reported {elapsed_seconds} -> `Assoc ["kind", `String "heartbeat_reported"; "elapsed_seconds", `Int elapsed_seconds]
  | Output_observed {byte_count} -> `Assoc ["kind", `String "output_observed"; "byte_count", `Int byte_count]
  | Message_reported {message} -> `Assoc ["kind", `String "message_reported"; "message", `String message]

let progress_of_json = function
  | `Assoc fields ->
      let open Result.Syntax in
      let exact required =
        Json_decode_fields.object_members ~context:"native progress" ~required fields in
      let string key = match List.assoc key fields with
        | `String value when String.trim value <> "" -> Ok value
        | _ -> Error ("native retry " ^ key ^ " must be a nonblank string") in
      let integer key = Shared_types.Json_safe_integer.of_json (List.assoc key fields) in
      let agent () = let* agent_id = string "agent_id" in
        let* subagent_type = string "subagent_type" in Ok {agent_id;subagent_type} in
      (match List.assoc_opt "kind" fields with
      | Some (`String "retry_cleared") ->
          let* () = exact ["kind";"agent_id";"subagent_type"] in
          let* agent = agent () in Ok (Retry_observed (Retry_cleared agent))
      | Some (`String "retry_reported") ->
          let* () = exact ["kind";"attempt";"max_retries";"retry_delay_ms";"error_status";
            "error_category";"agent_id";"subagent_type"] in
          let* agent = agent () in
          let* attempt = integer "attempt" in
          let* max_retries = integer "max_retries" in
          let* retry_delay_ms = integer "retry_delay_ms" in
          let* error_status = match List.assoc "error_status" fields with
            | `Null -> Ok None
            | _ -> Result.map Option.some (integer "error_status") in
          let* error_category = string "error_category" in
          Ok (Retry_observed (Retry_reported {agent;attempt;max_retries;retry_delay_ms;error_status;error_category}))
      | Some (`String "output_observed") ->
          let* () = exact ["kind";"byte_count"] in
          (match integer "byte_count" with
           | Ok byte_count when byte_count > 0 -> Ok (Output_observed {byte_count})
           | Ok _ | Error _ -> Error "native output byte_count must be a positive safe integer")
      | Some (`String "heartbeat_reported") ->
          let* () = exact ["kind";"elapsed_seconds"] in
          (match integer "elapsed_seconds" with
           | Ok elapsed_seconds when elapsed_seconds >= 0 -> Ok (Heartbeat_reported {elapsed_seconds})
           | Ok _ | Error _ -> Error "native heartbeat elapsed_seconds must be a nonnegative safe integer")
      | Some (`String "message_reported") ->
          let* () = exact ["kind";"message"] in
          (match List.assoc "message" fields with
           | `String message -> Ok (Message_reported {message})
           | _ -> Error "native progress message must be a string")
      | _ -> Error "native progress kind is missing or unknown")
  | _ -> Error "native progress must be an object"

let redact_progress redact = function
  | (Output_observed _ | Heartbeat_reported _) as progress -> progress
  | Message_reported {message} -> Message_reported {message=redact message}
  | Retry_observed retry ->
      let agent value = {value with subagent_type=redact value.subagent_type} in
      Retry_observed (match retry with
        | Retry_cleared value -> Retry_cleared (agent value)
        | Retry_reported note -> Retry_reported
            {note with agent=agent note.agent; error_category=redact note.error_category})

let end_observed = {outcome=End_observed; exit_code=None}
let completion_unrecorded = {outcome=Completion_unrecorded; exit_code=None}

let completion_to_json {outcome; exit_code} =
  let kind, fields = match outcome with
    | End_observed -> "end_observed", []
    | Completion_unrecorded -> "completion_unrecorded", []
    | Completion_reported -> "completion_reported", []
    | Error_reported -> "error_reported", []
    | Decline_reported -> "decline_reported", []
    | Result_received {is_error} -> "result_received",
        ["is_error", Option.fold ~none:`Null ~some:(fun value -> `Bool value) is_error]
    | Unrecognized_status value -> "unrecognized_status", ["status", `String value]
  in
  `Assoc (["kind", `String kind;
    "exit_code", Option.fold ~none:`Null ~some:(fun value -> `Int value) exit_code] @ fields)

let completion_of_json = function
  | `Assoc fields ->
      let open Result.Syntax in
      let exact more =
        Json_decode_fields.object_members ~context:"native completion"
          ~required:("kind" :: "exit_code" :: more) fields in
      let plain outcome = let+ () = exact [] in outcome in
      let* outcome = match List.assoc_opt "kind" fields with
        | Some (`String "end_observed") -> plain End_observed
        | Some (`String "completion_unrecorded") -> plain Completion_unrecorded
        | Some (`String "completion_reported") -> plain Completion_reported
        | Some (`String "error_reported") -> plain Error_reported
        | Some (`String "decline_reported") -> plain Decline_reported
        | Some (`String "result_received") ->
            let* () = exact ["is_error"] in
            (match List.assoc "is_error" fields with
             | `Null -> Ok (Result_received {is_error=None})
             | `Bool value -> Ok (Result_received {is_error=Some value})
             | _ -> Error "native result is_error must be a boolean or null")
        | Some (`String "unrecognized_status") ->
            let* () = exact ["status"] in
            (match List.assoc "status" fields with
             | `String value -> Ok (Unrecognized_status value)
             | _ -> Error "unrecognized native status must retain its string")
        | Some _ | None -> Error "native completion kind is missing or unknown"
      in
      (match outcome, List.assoc "exit_code" fields with
       | _, `Null -> Ok {outcome; exit_code=None}
       | Completion_unrecorded, _ -> Error "an unrecorded native completion has no exit_code"
       | ( End_observed | Completion_reported | Error_reported | Decline_reported
         | Result_received _ | Unrecognized_status _ ), json ->
           (match Shared_types.Json_safe_integer.of_json json with
            | Ok value -> Ok {outcome; exit_code=Some value}
            | Error _ -> Error "native exit_code must be a safe integer or null"))
  | _ -> Error "native completion must be an object"

let redact_completion redact completion =
  match completion.outcome with
  | Unrecognized_status status -> {completion with outcome=Unrecognized_status (redact status)}
  | End_observed | Completion_unrecorded | Completion_reported | Error_reported | Decline_reported
  | Result_received _ -> completion

let valid_identity = function
  | Call_id call_id -> String.trim call_id <> ""
  | Provider_step { conversation_id; step_index } ->
    String.trim conversation_id <> "" && step_index >= 0
;;

let exact_action (observation : observation) =
  match observation with
  | { identity = Some identity; tool_name = Some tool_name; origin = Built_in }
    when valid_identity identity && String.trim tool_name <> "" ->
    Some (identity, tool_name)
  | { identity = Some _ | None; tool_name = Some _ | None; origin = Built_in | Mcp_wrapper } -> None
;;

let observe_exact_action ~official_turn ~observe observation =
  Option.iter
    (fun (identity, tool_name) -> observe ~official_turn ~identity ~tool_name)
    (exact_action observation)
;;

let opens_native_block (observation : observation) =
  match observation.origin with
  | Built_in -> true
  | Mcp_wrapper -> false
;;

let call_id observation =
  match observation.identity with
  | Some (Call_id call_id) -> Some call_id
  | Some (Provider_step _) | None -> None
;;

let stream_content_type = "native_tool_use"

let to_string = function
  | Native_none -> "none"
  | Native_read -> "read"
  | Native_full -> "full"
;;

let of_string s = List.find_opt (fun v -> String.equal (to_string v) s) all_of_posture
;;

let valid_posture_strings = List.map to_string all_of_posture
let claude_code_default = Native_none
let codex_default = Native_read

(* WebFetch/WebSearch observe no local state but do reach the network, so
   they stay out of the read set until the RFC widens it deliberately. *)
let claude_code_read_tool_names = [ "Read"; "Glob"; "Grep" ]

(* A declared posture that admission cannot
   honor resolves to the posture the client actually runs, instead of
   failing the whole runtime call. [full] under a non-yolo approval mode
   becomes [read] (effects stay behind the gate) — a true downgrade,
   reported per turn because the approval mode is turn state. [none] on
   a client without a disable switch becomes [read] (the client's own
   floor: its built-ins keep running no matter what we pass) — this is
   NOT a downgrade but a static contradiction (profile says [none],
   runtime.toml assigned a runtime that cannot honor it), so the event
   is reported once per process, not per turn (#30408 review). *)
let degrade_on_admission ~posture ~none_supported () =
  match (posture, none_supported) with
  | Native_full, _ -> Native_read
  | Native_none, false -> Native_read
  | Native_none, true -> Native_none
  | Native_read, (true | false) -> Native_read
;;

(* Claude Code's own schema lookup, and the reason every posture names it.
   [--tools] narrows the CLI's built-in set to exactly the names it lists, and
   [ToolSearch] is one of those built-ins. A list without it therefore also
   turns off the CLI's deferred loading of MCP tools — [isToolSearchEnabled]
   refuses when the tool is absent — so every masc tool schema is sent inline
   on every request instead of by name.

   It carries no posture cost: it observes no local state, reaches no network,
   and returns only the schemas of tools masc itself declared and already
   named in [--allowedTools]. So [none] keeps its meaning (no built-in touches
   the machine) while the CLI can still defer.

   Measured 2026-09-16 in the fleet's own argv shape (empty [--tools],
   [--strict-mcp-config], [--permission-mode dontAsk]) against a probe MCP
   server carrying 203 tools: 176,928 input tokens for the first request
   without this name, 8,926 with it. *)
let claude_code_schema_lookup_tool_name = "ToolSearch"

(* A declared MCP server can publish its usage guide as a resource rather than
   a tool (Figma's [skill://] documents). Reading one changes nothing. *)
let claude_code_resource_read_tool_name = "ReadMcpResourceTool"

type claude_code_built_ins =
  | Granted of string list
  | Client_default

let claude_code_built_ins ~mcp_resources posture =
  let resources =
    if mcp_resources then [ claude_code_resource_read_tool_name ] else []
  in
  match posture with
  | Native_none -> Granted (claude_code_schema_lookup_tool_name :: resources)
  | Native_read ->
    Granted
      (claude_code_read_tool_names
       @ (claude_code_schema_lookup_tool_name :: resources))
  | Native_full -> Client_default
;;

let claude_code_tools_arg ~mcp_resources posture =
  match claude_code_built_ins ~mcp_resources posture with
  | Granted names -> String.concat "," names
  (* [default] is the whole built-in set, which already carries the lookup. *)
  | Client_default -> "default"
;;

let claude_setting_sources_arg = "--setting-sources="

(* [--setting-sources=] loads no settings file, so the one setting a Keeper
   launch needs comes inline. With it Claude Code refuses a file-tool read
   outside its working directory in every permission mode, a read through a
   symbolic link whose target lies outside included, and a [Glob] or [Grep]
   aimed outside. Measured 2026-12-19 on 2.1.353 against a loopback stand-in
   model, the inline value applying with no settings source loaded
   (RFC-a-keeper-built-in-tool-reads-only-its-own-folder §1.1). It holds even
   if a later change pre-approves a read tool by its bare name, which reads
   any path. *)
let claude_code_read_boundary_settings_args =
  [ "--settings"
  ; Yojson.Safe.to_string
      (`Assoc [ "permissions", `Assoc [ "blockReadsOutsideWorkingDirectories", `Bool true ] ])
  ]
;;
