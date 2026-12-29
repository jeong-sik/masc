(** Audit Log Writer for MASC

    Writes audit events to .masc/audit/YYYY-MM/DD.jsonl for security monitoring.
    JSONL format for grep-ability and stream processing.

    Security basis:
    - Open Challenges in MAS Security (arxiv:2505.02077v1)
    - Immutable audit trails for post-incident analysis

    @since 0.6.0 - MASC Social v4 Tier 1
*)

(** {1 Types} *)

type outcome =
  | Success
  | Deferred
  | Failure of string

let outcome_status_string = function
  | Success -> "success"
  | Deferred -> "deferred"
  | Failure _ -> "failure"

type gate_audit_decision =
  | Gate_deny
  | Gate_confirm
  | Gate_expired
  | Gate_unauthorized

type shared_storage_action =
  | Register
  | Probe
  | Remove
  | Grant
  | Transfer

type patch_action =
  | Save_patch
  | Delete_patch

type action =
  | ClaimTask
  | StartTask
  | DoneTask
  | CancelTask
  | ReleaseTask
  | Broadcast
  | ToolCall of string
  | GateDecision of gate_audit_decision
  | RuntimeConfigWrite
  | Shared_storage of shared_storage_action
  | Patch of patch_action
  | Custom of string

type audit_entry = {
  timestamp: float;
  agent_id: string;
  action: action;
  details: Yojson.Safe.t;
  outcome: outcome;
  trace_id: string option;
}

let preview ~max_len (value : string) =
  (* UTF-8-safe truncation: byte-based String.sub split multi-byte chars in
     audit/*.jsonl. See Issue #7690. Use [max_bytes:(max_len + 3)] so that
     output length cap matches the original (prefix + suffix). *)
  String_util.utf8_safe ~max_bytes:(max_len + 3) ~suffix:"..." value
  |> String_util.to_string

(* [audit_summary] renders raw detail fields, so it cannot reuse [preview]'s
   "..." suffix, but it needs the same character-boundary cut. *)
let audit_summary_field_max_bytes = 80

let audit_summary_field value =
  String_util.utf8_prefix ~max_bytes:audit_summary_field_max_bytes value

(** {1 Serialization} *)

let gate_audit_decision_to_string = function
  | Gate_deny -> "deny"
  | Gate_confirm -> "confirm"
  | Gate_expired -> "expired"
  | Gate_unauthorized -> "unauthorized"

let shared_storage_action_to_string = function
  | Register -> "register"
  | Probe -> "probe"
  | Remove -> "remove"
  | Grant -> "grant"
  | Transfer -> "transfer"

let patch_action_to_string = function
  | Save_patch -> "patch_save"
  | Delete_patch -> "patch_delete"

let action_to_string = function
  | ClaimTask -> "claim_task"
  | StartTask -> "start_task"
  | DoneTask -> "done_task"
  | CancelTask -> "cancel_task"
  | ReleaseTask -> "release_task"
  | Broadcast -> "broadcast"
  | ToolCall name -> "tool_call:" ^ name
  | GateDecision decision -> "gate_decision:" ^ gate_audit_decision_to_string decision
  | RuntimeConfigWrite -> "runtime_config_write"
  | Shared_storage action ->
    "custom:shared_storage_" ^ shared_storage_action_to_string action
  | Patch action -> patch_action_to_string action
  | Custom name -> "custom:" ^ name

let outcome_to_json = function
  | (Success | Deferred) as outcome -> `Assoc [("status", `String (outcome_status_string outcome))]
  | Failure reason -> `Assoc [
      ("status", `String (outcome_status_string (Failure reason)));
      ("reason", `String reason);
    ]

let entry_to_json (e : audit_entry) : Yojson.Safe.t =
  let base = [
    ("timestamp", `Float e.timestamp);
    ("agent_id", `String e.agent_id);
    ("action", `String (action_to_string e.action));
    ("details", e.details);
    ("outcome", outcome_to_json e.outcome);
  ] in
  let with_trace = match e.trace_id with
    | Some tid -> base @ [("trace_id", `String tid)]
    | None -> base
  in
  `Assoc with_trace

(** {1 File Operations} *)

type config = Workspace_utils.config

(** Date-split store: [.masc/audit/YYYY-MM/DD.jsonl]. *)
let get_audit_store (config : config) =
  Dated_jsonl.open_store
    (Dated_jsonl.Store.at
       (Workspace_utils.dated_store_root config)
       Dated_jsonl.Store.Root.Audit)

let task_transition_action : Masc_domain.task_action -> action = function
  | Claim -> ClaimTask | Start -> StartTask | Done_action -> DoneTask | Cancel -> CancelTask
  | Release -> ReleaseTask
  | Submit_for_verification as action -> Custom ("task_" ^ Masc_domain.task_action_to_string action)

(** Append a single entry to the audit log (thread-safe via Dated_jsonl). *)
let append_entry (config : config) (entry : audit_entry) =
  let store = get_audit_store config in
  Dated_jsonl.append_with_file_lock store (entry_to_json entry)

(** {1 Logging API} *)

(* ── Audit-event helpers ─────────────────────────────────────────── *)

(** Derive a stable lexicographic ID from timestamp and entry content.
    Format: [aud-<16-hex-ms>-<8-hex-content-hash>] *)
let audit_entry_id ~timestamp ~agent_id ~action =
  let ms = Int64.of_float (timestamp *. 1000.0) in
  (* SHA-256, not Stdlib.Digest (MD5): this suffix is the collision boundary
     for an audit key, and it is truncated to 32 bits on top (#26720). *)
  let hash =
    Agent_core_sha256.(
      digest_string
        (agent_id ^ action_to_string action ^ Printf.sprintf "%.6f" timestamp)
      |> to_hex)
  in
  Printf.sprintf "aud-%016Lx-%s" ms (String.sub hash 0 8)

(** Map outcome + action to O2 severity string. *)
let audit_severity ~action ~outcome =
  match outcome with
  | Failure _ -> "warn"
  | Deferred -> "info"
  | Success ->
    (match action with
     | GateDecision (Gate_deny | Gate_unauthorized) -> "warn"
     | GateDecision (Gate_confirm | Gate_expired) -> "info"
     (* A successful runtime.toml write rewrites global keeper routing
        (the highest-risk surface). Surface it above
        routine info events so a severity-filtered audit scan catches it. *)
     | RuntimeConfigWrite -> "warn"
     (* A deleted patch takes its cables with it, and nothing on disk says that
        it was there. *)
     | Patch Delete_patch -> "warn"
     (* Enumerated rather than swept into a default: severity is the key a
        filtered audit scan reads, and RuntimeConfigWrite above is the record
        of what a default costs -- it sat at "info" until someone noticed the
        highest-risk surface was hidden among routine events. A new action now
        has to be placed here. *)
     | ClaimTask | StartTask | DoneTask | CancelTask | ReleaseTask | Broadcast
     | ToolCall _ | Shared_storage _ | Patch Save_patch | Custom _ ->
       "info")

(** Build a human-readable one-line summary from action + details. *)
let audit_summary ~action ~details =
  let kind = action_to_string action in
  let extract_str key =
    match details with
    | `Assoc fields -> (match List.assoc_opt key fields with
      | Some (`String v) -> Some (audit_summary_field v)
      | _ -> None)
    | _ -> None
  in
  match action with
  | ToolCall name ->
    (match extract_str "error_msg" with
     | Some msg -> Printf.sprintf "tool_call:%s failed: %s" name msg
     | None -> Printf.sprintf "tool_call:%s" name)
  | GateDecision d ->
    let decision = gate_audit_decision_to_string d in
    (match extract_str "action_type" with
     | Some at -> Printf.sprintf "gate %s: %s" decision at
     | None -> Printf.sprintf "gate %s" decision)
  | Broadcast ->
    (match extract_str "preview" with
     | Some p -> Printf.sprintf "broadcast: %s" p
     | None -> "broadcast")
  | CancelTask ->
    (match extract_str "task_id" with
     | Some id -> Printf.sprintf "cancel_task %s" id
     | None -> "cancel_task")
  | RuntimeConfigWrite ->
    (match extract_str "operation" with
     | Some "raw_save" ->
       (match extract_str "path" with
        | Some p -> Printf.sprintf "runtime.toml raw save: %s" p
        | None -> "runtime.toml raw save")
     | _ ->
       (match extract_str "path" with
        | Some p -> Printf.sprintf "runtime.toml updated: %s" p
        | None -> "runtime.toml updated"))
  | Shared_storage storage_action ->
    (match storage_action with
     | Register ->
       (match extract_str "backend", extract_str "storage", extract_str "result" with
        | Some backend, Some storage, Some result ->
          Printf.sprintf "shared storage register (%s): %s [%s]" backend storage result
        | None, Some storage, Some result ->
          Printf.sprintf "shared storage register: %s [%s]" storage result
        | (Some _ | None), None, (Some _ | None)
        | (Some _ | None), Some _, None -> kind)
     | Probe ->
       (match extract_str "storage", extract_str "result" with
        | Some storage, Some result ->
          Printf.sprintf "shared storage probe: %s [%s]" storage result
        | None, (Some _ | None) | Some _, None -> kind)
     | Remove ->
       (match extract_str "storage", extract_str "result" with
        | Some storage, Some result ->
          Printf.sprintf "shared storage remove: %s [%s]" storage result
        | None, (Some _ | None) | Some _, None -> kind)
     | Grant ->
       let subject =
         match extract_str "keeper_name", extract_str "installation_id" with
         | Some keeper, (Some _ | None) -> "keeper=" ^ keeper
         | None, Some inst -> "addon=" ^ inst
         | None, None -> "unknown"
       in
       (match extract_str "storage", extract_str "grant_action", extract_str "result" with
        | Some storage, Some grant_action, Some result ->
          Printf.sprintf "shared storage grant: %s %s %s [%s]"
            storage subject grant_action result
        | None, (Some _ | None), (Some _ | None)
        | Some _, None, (Some _ | None)
        | Some _, Some _, None -> kind)
     | Transfer ->
       (match extract_str "direction", extract_str "storage", extract_str "name" with
        | Some direction, Some storage, Some name ->
          Printf.sprintf "shared storage %s: %s/%s" direction storage name
        | Some direction, Some storage, None ->
          Printf.sprintf "shared storage %s: %s" direction storage
        | None, (Some _ | None), (Some _ | None)
        | Some _, None, (Some _ | None) -> kind))
  | Patch (Save_patch | Delete_patch) ->
    (match extract_str "patch_id" with
     | Some id -> Printf.sprintf "%s %s" kind id
     | None -> kind)
  | ClaimTask | StartTask | DoneTask | ReleaseTask | Custom _ -> kind

(** Extract primary target from action + details, if any. *)
let audit_target ~action ~details =
  let extract_str key =
    match details with
    | `Assoc fields -> (match List.assoc_opt key fields with
      | Some (`String v) -> Some v
      | _ -> None)
    | _ -> None
  in
  match action with
  | ToolCall name -> Some name
  | GateDecision _ -> extract_str "action_type"
  | ClaimTask | StartTask | DoneTask | CancelTask | ReleaseTask ->
    extract_str "task_id"
  | RuntimeConfigWrite -> extract_str "path"
  | Shared_storage _ ->
    (match extract_str "storage" with
     | Some v when String.trim v <> "" -> Some (audit_summary_field v)
     | Some _ | None -> None)
  | Patch (Save_patch | Delete_patch) -> extract_str "patch_id"
  | Custom _ -> extract_str "tool_name"
  (* A broadcast carries no single subject worth putting in the one-line
     summary. *)
  | Broadcast -> None

let log_action
    (config : config)
    ~agent_id
    ~action
    ?(details : Yojson.Safe.t = `Null)
    ?(trace_id : string option)
    ~outcome
    () =
  let entry = {
    timestamp = Time_compat.now ();
    agent_id;
    action;
    details;
    outcome;
    trace_id;
  } in
  append_entry config entry;
  (* Publish to the MASC event bus for real-time SSE streaming. *)
  let id = audit_entry_id ~timestamp:entry.timestamp ~agent_id ~action in
  let ts = Masc_domain.iso8601_of_unix_seconds entry.timestamp in
  let kind = action_to_string action in
  let severity = audit_severity ~action ~outcome in
  let summary = audit_summary ~action ~details in
  let target = audit_target ~action ~details in
  let payload_opt = if details = `Null then None else Some details in
  Keeper_event_publisher.publish_audit_event ~id ~ts ~actor:agent_id ~kind ?target
    ~summary ~severity ?payload:payload_opt ()

(** Convenience functions for common events *)

let log_broadcast config ~agent_id ~message_preview () =
  (* Truncate message for privacy/size *)
  let preview = preview ~max_len:100 message_preview in
  log_action config ~agent_id ~action:Broadcast
    ~details:(`Assoc [("preview", `String preview)])
    ~outcome:Success ()

let outcome_of ~disposition ~error_msg =
  match disposition with
  | Tool_measurement.Completed -> Success
  | Tool_measurement.Deferred -> Deferred
  | Tool_measurement.Failed -> Failure (Option.value error_msg ~default:"unknown")

let log_tool_call config ~agent_id ~tool_name ~disposition ~error_msg ?trace_id () =
  log_action config ~agent_id ~action:(ToolCall tool_name) ?trace_id
    ~outcome:(outcome_of ~disposition ~error_msg) ()

let remove_assoc_keys keys fields =
  List.filter (fun (key, _) -> not (List.mem key keys)) fields

let log_non_public_tool_call config ~agent_id ~tool_name ~disposition ~error_msg
    ?(details : Yojson.Safe.t = `Null) ?trace_id () =
  let outcome = outcome_of ~disposition ~error_msg in
  let details =
    match details with
    | `Assoc fields ->
        let caller_fields = remove_assoc_keys [ "surface"; "tool_name" ] fields in
        `Assoc
          (("surface", `String "non_public")
          :: ("tool_name", `String tool_name)
          :: caller_fields)
    | other ->
        `Assoc
          [
            ("surface", `String "non_public");
            ("tool_name", `String tool_name);
            ("context", other);
          ]
  in
  log_action config ~agent_id ~action:(Custom "non_public_tool_call")
    ~details ?trace_id ~outcome ()

let log_gate_decision config ~agent_id ~trace_id ~decision ~action_type ~confirmation_state () =
  log_action config ~agent_id
    ~action:(GateDecision decision)
    ~trace_id
    ~details:(`Assoc [
      ("action_type", `String action_type);
      ("confirmation_state", `String confirmation_state);
    ])
    ~outcome:Success ()

(** Render the result of an audit write as a two-field JSON receipt.
    [Ok ()] becomes [{"recorded": true}]; [Error detail] becomes
    [{"recorded": false, "error": <detail>}] with the detail passed through
    {!Observability_redact.redact_text}. *)
let write_result_to_json = function
  | Ok () -> `Assoc [("recorded", `Bool true)]
  | Error detail ->
    `Assoc [
      ("recorded", `Bool false);
      ("error", `String (Observability_redact.redact_text detail));
    ]
