(** Audit Log Writer for MASC

    Writes audit events to .masc/audit/YYYY-MM/DD.jsonl for security monitoring.
    JSONL format for grep-ability and stream processing.

    Security basis:
    - Open Challenges in MAS Security (arxiv:2505.02077v1)
    - Immutable audit trails for post-incident analysis

    @since 0.6.0 - MASC Social v4 Tier 1
*)

module StringMap = Set_util.StringMap

(** {1 Types} *)

type outcome =
  | Success
  | Failure of string

let outcome_status_string = function
  | Success -> "success"
  | Failure _ -> "failure"

type gate_audit_decision =
  | Gate_deny
  | Gate_confirm
  | Gate_expired
  | Gate_unauthorized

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
  | Custom name -> "custom:" ^ name

let outcome_to_json = function
  | Success -> `Assoc [("status", `String (outcome_status_string Success))]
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

(** Date-split store: [.masc/audit/YYYY-MM/DD.jsonl].
    Cached per base_dir so all callers share the same Eio.Mutex.

    The cache itself is protected by [audit_store_cache_mu] so that
    two concurrent [get_audit_store] calls for the same base dir
    cannot install two [Dated_jsonl.t] records with different inner
    [Eio.Mutex] instances — otherwise file I/O to the same
    [YYYY-MM/DD.jsonl] path would serialise through two different
    mutexes and racing appends could interleave on disk.  Under the
    current single-domain Eio with a non-yielding [Dated_jsonl.open_store]
    this race does not fire today, but the fix is cheap and removes a
    fragile implicit invariant. *)
let audit_store_cache : Dated_jsonl.t StringMap.t ref = ref StringMap.empty
let audit_store_cache_mu = Eio.Mutex.create ()

let get_audit_store (config : config) : Dated_jsonl.t =
  let location =
    Dated_jsonl.Store.at
      (Workspace_utils.dated_store_root config)
      Dated_jsonl.Store.Root.Audit
  in
  let base = Dated_jsonl.Store.dir location in
  Eio_guard.with_mutex audit_store_cache_mu (fun () ->
    match StringMap.find_opt base !audit_store_cache with
    | Some store -> store
    | None ->
      let store = Dated_jsonl.open_store location in
      audit_store_cache := StringMap.add base store !audit_store_cache;
      store)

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
  | Success ->
    (match action with
     | GateDecision (Gate_deny | Gate_unauthorized) -> "warn"
     | GateDecision (Gate_confirm | Gate_expired) -> "info"
     (* A successful runtime.toml write rewrites global keeper routing
        (the highest-risk surface). Surface it above
        routine info events so a severity-filtered audit scan catches it. *)
     | RuntimeConfigWrite -> "warn"
     (* Enumerated rather than swept into a default: severity is the key a
        filtered audit scan reads, and RuntimeConfigWrite above is the record
        of what a default costs -- it sat at "info" until someone noticed the
        highest-risk surface was hidden among routine events. A new action now
        has to be placed here. *)
     | ClaimTask | StartTask | DoneTask | CancelTask | ReleaseTask | Broadcast
     | ToolCall _ | Custom _ ->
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
  let extract_bool key =
    match details with
    | `Assoc fields -> (match List.assoc_opt key fields with
      | Some (`Bool v) -> Some v
      | _ -> None)
    | _ -> None
  in
  let extract_string_list key =
    match details with
    | `Assoc fields ->
      (match List.assoc_opt key fields with
       | Some (`List values) ->
         let rec loop acc = function
           | [] -> Some (List.rev acc)
           | `String v :: rest ->
             loop (audit_summary_field v :: acc) rest
           | _ :: _ -> None
         in
         loop [] values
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
     | Some "assignment" ->
       (match extract_str "keeper_name", extract_str "runtime_id", extract_bool "cleared" with
        | Some keeper, _, Some true ->
          Printf.sprintf "runtime.toml assignment cleared: %s" keeper
        | Some keeper, Some runtime_id, _ ->
          Printf.sprintf "runtime.toml assignment updated: %s -> %s" keeper runtime_id
        | Some keeper, None, _ ->
          Printf.sprintf "runtime.toml assignment updated: %s" keeper
        | None, _, _ -> "runtime.toml assignment updated")
     | Some "routing" ->
       (match
          ( extract_str "lane"
          , extract_str "runtime_id"
          , extract_string_list "runtime_ids"
          , extract_bool "cleared" )
        with
        | Some lane, _, _, Some true ->
          Printf.sprintf "runtime.toml routing cleared: %s" lane
        | Some lane, Some runtime_id, _, _ ->
          Printf.sprintf "runtime.toml routing updated: %s -> %s" lane runtime_id
        | Some lane, None, Some runtime_ids, _ ->
          Printf.sprintf
            "runtime.toml routing updated: %s -> [%s]"
            lane
            (String.concat ", " runtime_ids)
        | Some lane, None, None, _ ->
          Printf.sprintf "runtime.toml routing updated: %s" lane
        | None, _, _, _ -> "runtime.toml routing updated")
     | Some "raw_save" ->
       (match extract_str "path" with
        | Some p -> Printf.sprintf "runtime.toml raw save: %s" p
        | None -> "runtime.toml raw save")
     | Some "reload" ->
       (match extract_str "path" with
        | Some p -> Printf.sprintf "runtime.toml reloaded: %s" p
        | None -> "runtime.toml reloaded")
     | _ ->
       (match extract_str "path" with
        | Some p -> Printf.sprintf "runtime.toml updated: %s" p
        | None -> "runtime.toml updated"))
  | Custom custom_name ->
    (match custom_name with
     | "shared_storage_register" ->
       (match extract_str "backend", extract_str "storage", extract_str "result" with
        | Some backend, Some storage, Some result ->
          Printf.sprintf "shared storage register (%s): %s [%s]" backend storage result
        | None, Some storage, Some result ->
          Printf.sprintf "shared storage register: %s [%s]" storage result
        | (Some _ | None), None, (Some _ | None)
        | (Some _ | None), Some _, None -> kind)
     | "shared_storage_probe" ->
       (match extract_str "storage", extract_str "result" with
        | Some storage, Some result ->
          Printf.sprintf "shared storage probe: %s [%s]" storage result
        | None, (Some _ | None) | Some _, None -> kind)
     | "shared_storage_remove" ->
       (match extract_str "storage", extract_str "result" with
        | Some storage, Some result ->
          Printf.sprintf "shared storage remove: %s [%s]" storage result
        | None, (Some _ | None) | Some _, None -> kind)
     | "shared_storage_grant" ->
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
     | "shared_storage_transfer" ->
       (match extract_str "direction", extract_str "storage", extract_str "name" with
        | Some direction, Some storage, Some name ->
          Printf.sprintf "shared storage %s: %s/%s" direction storage name
        | Some direction, Some storage, None ->
          Printf.sprintf "shared storage %s: %s" direction storage
        | None, (Some _ | None), (Some _ | None)
        | Some _, None, (Some _ | None) -> kind)
     | _ -> kind)
  | ClaimTask | StartTask | DoneTask | ReleaseTask -> kind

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
  | Custom _ ->
    (match extract_str "tool_name" with
     | Some _ as t -> t
     | None ->
       (match extract_str "storage" with
        | Some v when String.trim v <> "" -> Some (audit_summary_field v)
        | Some _ | None -> None))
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

let outcome_of ~success ~error_msg =
  if success then Success else Failure (Option.value error_msg ~default:"unknown")

let log_tool_call config ~agent_id ~tool_name ~success ~error_msg ?trace_id () =
  log_action config ~agent_id ~action:(ToolCall tool_name) ?trace_id
    ~outcome:(outcome_of ~success ~error_msg) ()

let remove_assoc_keys keys fields =
  List.filter (fun (key, _) -> not (List.mem key keys)) fields

let log_non_public_tool_call config ~agent_id ~tool_name ~success ~error_msg
    ?(details : Yojson.Safe.t = `Null) ?trace_id () =
  let outcome = outcome_of ~success ~error_msg in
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
