(** Keeper_status_detail — single-keeper detailed status handler. *)

open Keeper_types
open Keeper_meta_contract
open Keeper_meta_store
open Keeper_types_profile
open Keeper_memory_recall
open Keeper_tool_dispatch_runtime
open Keeper_status_runtime
open Keeper_status_metrics
open Keeper_status_bridge

type tool_result = Keeper_types_profile.tool_result

let read_tail_lines_or_empty ~site path ~max_bytes ~max_lines =
  match read_file_tail_lines_result path ~max_bytes ~max_lines with
  | Ok lines -> lines
  | Error exn_class ->
      record_memory_recall_read_error ~site path exn_class;
      []

(* Status request contract. *)

type tail_order = Keeper_status_options_defaults.tail_order =
  | Oldest_first
  | Newest_first

type status_options =
  { tail_turns : int
  ; tail_messages : int
  ; tail_bytes : int
  ; tail_order : tail_order
  ; fast : bool
  ; include_context : bool
  ; include_metrics_overview : bool
  ; include_history_tail : bool
  ; include_repository_checkouts : bool
  ; include_kata_name_observation : bool
  }

let normalize_status_name = String.trim

let status_name_lookup_candidates raw_name =
  let trimmed = normalize_status_name raw_name in
  if String.equal trimmed "" then [] else [ trimmed ]

let status_argument_fields = function
  | `Assoc fields ->
      let rec collect seen = function
        | [] -> Ok (List.rev seen)
        | (key, value) :: rest ->
            if
              not
                (List.exists
                   (String.equal key)
                   Keeper_status_options_defaults.Argument.all)
            then
              Error
                (Printf.sprintf
                   "unknown keeper_status argument %S"
                   key)
            else if
              List.exists
                (fun (seen_key, _) -> String.equal key seen_key)
                seen
            then
              Error
                (Printf.sprintf
                   "keeper_status argument %S must occur at most once"
                   key)
            else collect ((key, value) :: seen) rest
      in
      collect [] fields
  | _ -> Error "keeper_status arguments must be a JSON object"

let status_argument fields key =
  List.find_map
    (fun (candidate, value) ->
      if String.equal key candidate then Some value else None)
    fields

let optional_bool_argument fields key ~default =
  match status_argument fields key with
  | None -> Ok default
  | Some (`Bool value) -> Ok value
  | Some _ ->
      Error
        (Printf.sprintf "keeper_status argument %S must be a boolean" key)

let optional_int_argument fields key ~default ~minimum ~maximum =
  let validate value =
    if value < minimum
    then
      Error
        (Printf.sprintf
           "keeper_status argument %S must be at least %d (received %d)"
           key
           minimum
           value)
    else if value > maximum
    then
      Error
        (Printf.sprintf
           "keeper_status argument %S must be at most %d (received %d)"
           key
           maximum
           value)
    else Ok value
  in
  match status_argument fields key with
  | None -> Ok default
  | Some (`Int value) -> validate value
  | Some (`Intlit literal) ->
      (match int_of_string_opt literal with
       | Some value -> validate value
       | None ->
           Error
             (Printf.sprintf
                "keeper_status argument %S is outside the supported integer range"
                key))
  | Some _ ->
      Error
        (Printf.sprintf "keeper_status argument %S must be an integer" key)

(* ctx-free body for keeper_dispatch_ref path. *)
let effective_status_name_config ~(agent_name : string) fields =
  match
    status_argument fields Keeper_status_options_defaults.Argument.name
  with
  | None -> Ok (normalize_status_name agent_name)
  | Some (`String raw_name) ->
      (match normalize_status_name raw_name with
       | "" ->
           Error "keeper_status argument \"name\" must not be blank"
       | value -> Ok value)
  | Some _ ->
      Error "keeper_status argument \"name\" must be a string"

let tail_order_of_fields fields =
  match
    status_argument fields Keeper_status_options_defaults.Argument.tail_order
  with
  | None -> Ok Oldest_first
  | Some (`String raw_value) ->
      (match Keeper_status_options_defaults.tail_order_of_string raw_value with
       | Some order -> Ok order
       | None ->
           Error
             (Printf.sprintf
                "invalid tail_order %S (allowed: %s)"
                raw_value
                (String.concat
                   ", "
                   Keeper_status_options_defaults.valid_tail_order_strings)))
  | Some _ ->
      Error "keeper_status argument \"tail_order\" must be a string"

let tail_order_to_string = Keeper_status_options_defaults.tail_order_to_string

let status_options_of_fields fields =
  let open Result.Syntax in
  let* fast =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.fast
      ~default:Keeper_status_options_defaults.fast
  in
  let* tail_order = tail_order_of_fields fields in
  let* tail_turns =
    optional_int_argument
      fields
      Keeper_status_options_defaults.Argument.tail_turns
      ~default:Keeper_status_options_defaults.tail_turns
      ~minimum:Keeper_status_options_defaults.min_tail_turns
      ~maximum:Keeper_status_options_defaults.max_tail_turns
  in
  let* tail_messages =
    optional_int_argument
      fields
      Keeper_status_options_defaults.Argument.tail_messages
      ~default:Keeper_status_options_defaults.tail_messages
      ~minimum:Keeper_status_options_defaults.min_tail_messages
      ~maximum:Keeper_status_options_defaults.max_tail_messages
  in
  let* tail_bytes =
    optional_int_argument
      fields
      Keeper_status_options_defaults.Argument.tail_bytes
      ~default:Keeper_status_options_defaults.tail_bytes
      ~minimum:Keeper_status_options_defaults.min_tail_bytes
      ~maximum:Keeper_status_options_defaults.max_tail_bytes
  in
  let* include_context =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.include_context
      ~default:(not fast)
  in
  let* include_metrics_overview =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.include_metrics_overview
      ~default:(not fast)
  in
  let* include_history_tail =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.include_history_tail
      ~default:(not fast)
  in
  let* include_repository_checkouts =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.include_repository_checkouts
      ~default:(not fast)
  in
  let* include_kata_name_observation =
    optional_bool_argument
      fields
      Keeper_status_options_defaults.Argument.include_kata_name_observation
      ~default:false
  in
  Ok
    { tail_turns
    ; tail_messages
    ; tail_bytes
    ; tail_order
    ; fast
    ; include_context
    ; include_metrics_overview
    ; include_history_tail
    ; include_repository_checkouts
    ; include_kata_name_observation
    }

let apply_tail_order order items =
  match order with
  | Oldest_first -> items
  | Newest_first -> List.rev items

(* ctx-free body for keeper_dispatch_ref path. *)
(* Existence, answered by the same candidate spellings and the same
   effective-meta read the status resolver uses — but as a typed bool, so
   callers stop deriving it by substring-matching "keeper not found" in a
   rendered status error. *)
let keeper_exists_config ~(config : Workspace.config) raw_name =
  let candidates =
    status_name_lookup_candidates raw_name |> List.filter validate_name
  in
  let rec loop = function
    | [] -> Ok false
    | candidate :: rest ->
        (match read_effective_meta_resolved config candidate with
         | Error e -> Error e
         | Ok (Some _) -> Ok true
         | Ok None -> loop rest)
  in
  loop candidates

(* The class travels with the error: a record or a declaration that does not
   read is not the caller's mistake. *)
let resolve_status_target_config ~(config : Workspace.config) ~(agent_name : string) fields =
  let open Result.Syntax in
  let by_caller detail = Tool_result.Workflow_rejection, detail in
  let* requested_name =
    effective_status_name_config ~agent_name fields |> Result.map_error by_caller
  in
  let candidates =
    status_name_lookup_candidates requested_name |> List.filter validate_name
  in
  if candidates = []
  then Error (by_caller (invalid_name_error requested_name))
  else
    let rec loop = function
      | [] -> Error (by_caller (Printf.sprintf "keeper not found: %s" requested_name))
      | candidate :: rest ->
          (match read_effective_meta_resolved config candidate with
           | Error detail -> Error (Tool_result.Runtime_failure, detail)
           | Ok (Some (resolved_name, meta)) -> Ok (resolved_name, meta)
           | Ok None -> loop rest)
    in
    loop candidates

let chat_operation_status_to_json ~base_path ~keeper_name =
  match Keeper_owner_registry.operation_projection ~base_path ~keeper_name with
  | Error error ->
    `Assoc
      [ "snapshot_available", `Bool false
      ; "read_error",
        `String (Keeper_owner_registry.lookup_error_to_string error)
      ]
  | Ok projection ->
    `Assoc
      [ "queued_count", `Int projection.queued_count
      ; ( "running_operation_id"
        , match projection.running_operation_id with
          | None -> `Null
          | Some operation_id ->
            `String
              (Keeper_chat_operation.Operation_id.to_string operation_id) )
      ; "terminal_count", `Int projection.terminal_count
      ; "snapshot_available", `Bool true
      ; "read_error", `Null
      ]
;;

let json_string_opt_member = Json_util.get_string_nonempty

let next_request_projection ~fast ~include_context ~forecast =
  if fast || not include_context then
    `Assoc [ ("skipped", `Bool true); ("reason", `String "fast_or_disabled") ]
  else
    match forecast () with
    | Error detail -> `Assoc [ ("error", `String detail) ]
    | Ok (`Assoc fields) ->
      let field name = Option.value ~default:`Null (List.assoc_opt name fields) in
      let candidate = function
        | `Assoc candidate_fields ->
          `Assoc
            (List.filter
               (fun (name, _) ->
                  List.mem name [ "runtime_id"; "lane"; "history_atoms"; "carried" ])
               candidate_fields)
        | json -> json
      in
      `Assoc
        [ ("schema", field "schema")
        ; ("checkpoint_messages", field "checkpoint_messages")
        ; ("walk", field "walk")
        ; ( "candidates"
          , match field "candidates" with
            | `List candidates -> `List (List.map candidate candidates)
            | json -> json )
        ]
    | Ok json -> json

module For_testing = struct
  let next_request = next_request_projection
end

(* What every caller of the tool reads of any Keeper: whether it runs, when it
   last did, and how it is set. The answer also carries instructions,
   conversation and tool names, and new parts of it land beside them, so a
   caller without [Private_read] is given these names and not the rest less a
   list. *)
let open_to_every_caller = function
  | "name"
  | "paused"
  | "keepalive_running"
  | "keeper_age_s"
  | "last_turn_ago_s"
  | "last_proactive_ago_s"
  | "last_visible_proactive_ago_s"
  | "disposition"
  | "disposition_reason"
  | "sandbox_profile"
  | "network_mode"
  | "lifecycle"
  | "activation_mode"
  | "proactive"
  | "policy"
  | "status_options" -> true
  | _ -> false
;;

(* Where the Keeper runs on this host. *)
let of_the_host = function
  | "sandbox_live" | "execution_context" -> true
  | _ -> false
;;

(* The part of a given object a caller may not read: the object without it, and
   its names as the answer writes them. *)
let without part names = function
  | `Assoc fields ->
    let left_out, given = List.partition (fun (name, _) -> List.mem name names) fields in
    `Assoc given, List.map (fun (name, _) -> part ^ "." ^ name) left_out
  | json -> json, []
;;

(* The Keeper stays in the answer, and [withheld] names what was left out of
   it (RFC keeper-events-reach-their-readers D7). *)
let for_caller ~caller ~keeper fields =
  let may scope = Keeper_access.check_in_process ~caller ~scope ~keeper in
  let reads = may Keeper_access_scope.Private_read in
  let hosts = may Keeper_access_scope.Sandbox_or_stop in
  let given, withheld =
    List.partition
      (fun (name, _) ->
        if of_the_host name then hosts else reads || open_to_every_caller name)
      fields
  in
  let given, inside =
    List.map
      (fun (name, json) ->
        let json, left_out =
          match name with
          | "proactive" when not reads -> without name [ "last_reason"; "last_preview" ] json
          | "execution_context" when not reads -> without name [ "keeper_last_error" ] json
          | "storage_paths" when not hosts ->
            without name [ "history_internal"; "evidence_dir" ] json
          | _ -> json, []
        in
        (name, json), left_out)
      given
    |> List.split
  in
  `Assoc
    (match List.map fst withheld @ List.concat inside with
     | [] -> given
     | _ :: _ as names ->
       given @ [ "withheld", `List (List.map (fun name -> `String name) names) ])
;;

(* TEL-OK: status handler — telemetry surfaces through Otel_metric_store
   counters in the downstream runtime and bridge calls. *)
let handle_keeper_status_config ~keeper_caller ~(config : Workspace.config) ~(agent_name : string) args : tool_result =
  match status_argument_fields args with
  | Error err -> tool_result_error ~class_:Tool_result.Policy_rejection err
  | Ok fields ->
      (match status_options_of_fields fields with
       | Error err -> tool_result_error ~class_:Tool_result.Policy_rejection err
       | Ok options ->
      (match resolve_status_target_config ~config ~agent_name fields with
       | Error (class_, detail) -> tool_result_error ~class_ detail
       | Ok (name, m) ->
      let chat_operation_status =
        chat_operation_status_to_json
          ~base_path:config.base_path
          ~keeper_name:m.name
      in
      let
        { tail_turns
        ; tail_messages
        ; tail_bytes
        ; tail_order
        ; fast
        ; include_context
        ; include_metrics_overview
        ; include_history_tail
        ; include_repository_checkouts
        ; include_kata_name_observation
        }
        = options
      in
      let route = runtime_route ~keeper_name:m.name in
      let context_budget =
        match route with
        | Error missing ->
            `Assoc
              [ ("runtime_id", `Null)
              ; ("capacity_error", `String (missing_runtime_route_to_string missing))
              ]
        | Ok route ->
        match
          Keeper_context_runtime.context_budget_for_keeper_route
            ~keeper_name:m.name
            ~requested_override:m.max_context_override
            ~route
        with
        | Ok budget -> budget
        | Error error ->
            `Assoc
              [ ( "runtime_id", `String route )
              ; ( "capacity_error"
                , `String
                    (Keeper_context_runtime.max_context_resolution_error_to_string
                       error) )
              ]
      in
         (* The message count is the head's: no message is
            read for it. *)
         let ctx_stats =
           if not include_context then
             `Assoc [
               ("skipped", `Bool true);
               ("reason", `String "fast_or_disabled");
               ("has_checkpoint", `Null);
             ]
           else
             let trace_id = Keeper_id.Trace_id.to_string m.runtime.trace_id in
             match
               Keeper_checkpoint_store.canonical_message_count
                 ~session_dir:(Keeper_types_support.keeper_session_dir config trace_id)
                 ~session_id:trace_id
             with
             | Ok None -> `Assoc [("has_checkpoint", `Bool false)]
             | Error error ->
               `Assoc
                 [ ("has_checkpoint", `Bool false);
                   ( "checkpoint_error",
                     `String (Keeper_checkpoint_store.checkpoint_load_error_to_string error) );
                 ]
             | Ok (Some message_count) ->
               let checkpoint_bytes, byte_count_error =
                 match Keeper_post_turn.durable_checkpoint_bytes ~config ~meta:m with
                 | Ok bytes -> bytes, []
                 | Error detail -> None, [ ("checkpoint_bytes_error", `String detail) ]
               in
               `Assoc
                 ([ ("has_checkpoint", `Bool true);
                    ("checkpoint_bytes", Json_encode.int_opt checkpoint_bytes);
                    ("message_count", `Int message_count);
                  ]
                  @ byte_count_error)
         in
         (* What the next request would carry, read from the same forecast the
            dashboard serves. A Keeper whose request keeps failing at the
            provider shows only the provider's refusal above; this says how many
            atoms and bytes that request carries and where its range starts. *)
         let next_request =
           next_request_projection ~fast ~include_context ~forecast:(fun () ->
             Keeper_next_request_forecast.forecast ~config ~keeper_name:m.name
             |> Result.map Keeper_next_request_forecast.to_json)
         in
         let now_ts = Time_compat.now () in
         let created_ts =
           Workspace_resilience.Time.parse_iso8601_opt m.created_at |> Option.value ~default:0.0
         in
         let keeper_age_s = Keeper_status_metrics.age_seconds_opt ~now_ts created_ts in
         let last_turn_ago_s =
           Keeper_status_metrics.age_seconds_opt ~now_ts m.runtime.usage.last_turn_ts
         in
         let last_proactive_ago_s =
           Keeper_status_metrics.age_seconds_opt ~now_ts m.runtime.proactive_rt.last_ts
         in
         let last_visible_proactive_ago_s =
           Keeper_status_metrics.age_seconds_opt ~now_ts m.runtime.proactive_rt.last_visible_ts
         in
         let runtime_runtime_metrics = `Null in
         let metrics_store = Keeper_types_support.keeper_metrics_store config m.name in
         let session_dir =
           Keeper_types_support.keeper_session_dir
             config
             (Keeper_id.Trace_id.to_string m.runtime.trace_id)
         in
         let history_path =
           Keeper_types_support.keeper_history_path
             config
             (Keeper_id.Trace_id.to_string m.runtime.trace_id)
         in
         let internal_history_path =
           Keeper_types_support.keeper_internal_history_path config
             (Keeper_id.Trace_id.to_string m.runtime.trace_id)
         in
         let metrics_tail =
           let lines =
             Dated_jsonl.read_recent_lines metrics_store tail_turns
           in
           let (parsed, _) =
             Fs_compat.parse_jsonl_lines ~source:"keeper_metrics" lines
           in
           let current =
             List.filter
               (fun json ->
                 Option.is_some
                   (Keeper_metrics_record.kind_of_json json))
               parsed
           in
           `List (apply_tail_order tail_order current)
         in
         let metrics_window_lines =
           if include_metrics_overview then
             let n = max tail_turns 200 in
             Dated_jsonl.read_recent_lines metrics_store n
           else
             []
         in
         let metrics_overview =
           if include_metrics_overview then
             summarize_metrics_lines metrics_window_lines
           else
             empty_metrics_summary
         in
         (* A clear leaves the rows of the ended conversation in the history
            file. Without the record nobody can tell them from the running
            one's, and none is given. *)
         let (history_tail, history_raw_count, history_tail_error) =
           if not include_history_tail then
             (`List [], Some 0, None)
           else
             match
               Keeper_session_record.conversation ~trace_id:m.runtime.trace_id
                 (Keeper_session_record.place ~base_path:config.base_path ~keeper_name:m.name)
             with
             | Error detail -> (`Null, None, Some detail)
             | Ok conversation ->
             let lines =
               read_tail_lines_or_empty ~site:"keeper_status_detail_history"
                 history_path ~max_bytes:tail_bytes ~max_lines:tail_messages
             in
             let (items_rev, raw_count) =
               List.fold_left
                 (fun (acc, raw_count) line ->
                   try
                     let j = Yojson.Safe.from_string line in
                     if
                       not
                         (Keeper_session_record.holds_row conversation
                            ~turn:(Keeper_context_core_history.row_turn_ref j)
                            ~chat_at:None)
                     then (acc, raw_count)
                     else
                     let role = Safe_ops.json_string ~default:"unknown" "role" j in
                     (* History rows persist text as typed [content_blocks];
                        the flat "content" key is the pre-migration shape.
                        Reading only the flat key rendered every current
                        direct_user/direct_assistant row as "" in status
                        output. Same N-of-M reader class already fixed in
                        server_dashboard_http_keeper_api_types — use the same
                        SSOT extractor. *)
                     let content = Keeper_context_core.text_of_history_jsonl_json j in
                     let source = Safe_ops.json_string ~default:"unknown" "source" j in
                     let ts_unix = Safe_ops.json_float ~default:0.0 "ts_unix" j in
                     let age_s =
                       if ts_unix > 0.0 then Some (max 0.0 (now_ts -. ts_unix))
                       else None
                     in
                     let history_source =
                       Keeper_types_support.history_source_of_string source
                     in
                     let is_internal =
                       match history_source with
                       | Some history_source ->
                           Keeper_types_support.is_internal_history_source
                             history_source
                       | None -> false
                     in
                     let entry_kind =
                       match history_source with
                       | Some Keeper_types_support.Direct_user
                       | Some Keeper_types_support.Direct_assistant ->
                           "direct_conversation"
                       | Some Keeper_types_support.World_state_prompt -> "internal_prompt"
                       | Some Keeper_types_support.Internal_assistant -> "internal_reply"
                       | None ->
                           (match
                              Keeper_context_core_message_json.role_of_string_opt
                                (String.lowercase_ascii role)
                            with
                            | Some Agent_core.Types.Assistant -> "self_talk"
                            | Some Agent_core.Types.User -> "input"
                            | Some Agent_core.Types.Tool -> "tool_result"
                            | Some Agent_core.Types.System -> "system"
                            | None -> "other")
                     in
                     let preview =
                       if String.length content > 200 then
                         String_util.utf8_prefix ~max_bytes:200 content ^ "..."
                       else content
                     in
                     let item =
                       `Assoc [
                         ("role", `String role);
                         ("source", `String source);
                         ("kind", `String entry_kind);
                         ("ts_unix", `Float ts_unix);
                         ("age_s", Json_encode.float_opt age_s);
                         ("content", `String preview);
                       ]
                     in
                     let acc = if is_internal then acc else item :: acc in
                     (acc, raw_count + 1)
                   with Yojson.Json_error _ -> (acc, raw_count))
                 ([], 0) lines
             in
            ( `List (apply_tail_order tail_order (List.rev items_rev)),
              Some raw_count,
              None )
         in
        (* No tool call log for this keeper means no reading, not a reading of
           zero. The branch removed here answered "0 calls" whenever lifetime
           meta counters were non-zero, so a keeper that used a tool once and
           then had its log rotate away read as "0 calls" rather than as
           unmeasured. *)
        let tool_audit_fields =
          let read_state state =
            tool_audit_read_field, `String (tool_audit_read_state_to_wire state)
          in
          match latest_tool_audit_snapshot_from_files config ~keeper_name:m.name with
          | Ok latest ->
              let snapshot =
                match latest with
                | Some snapshot ->
                    {
                      snapshot with
                      tool_audit_at =
                        (match snapshot.tool_audit_source, snapshot.tool_audit_at with
                         | Some _, None -> Some m.updated_at
                         | (Some _ | None), Some _ | None, None -> snapshot.tool_audit_at);
                    }
                | None -> empty_tool_audit_snapshot
              in
              [
                ("latest_tool_names",
                  Json_encode.string_list snapshot.latest_tool_names);
                ("latest_tool_call_count",
                  Json_encode.int_opt snapshot.latest_tool_call_count);
                ("latest_action_source",
                  Json_encode.string_opt snapshot.latest_action_source);
                ("tool_audit_source",
                  Json_encode.string_opt snapshot.tool_audit_source);
                ("tool_audit_at",
                  Json_encode.string_opt snapshot.tool_audit_at);
                read_state Tool_audit_read;
                (tool_audit_read_error_field, `Null);
              ]
          (* An unread store says nothing about the Keeper's tool calls, so
             the audit values are null, not the empty audit of a store that
             holds no turn. *)
          | Error error ->
              [
                ("latest_tool_names", `Null);
                ("latest_tool_call_count", `Null);
                ("latest_action_source", `Null);
                ("tool_audit_source", `Null);
                ("tool_audit_at", `Null);
                read_state Tool_audit_unreadable;
                ( tool_audit_read_error_field,
                  `String (Dated_jsonl.read_error_to_string error) );
              ]
        in
         let sandbox_live =
           Keeper_sandbox_control.live_status_json
             ~include_preflight:false
             ~include_repository_checkouts:false
             ~include_kata_name_observation
             ~config:config ~meta:m
             ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ())
             ~verbose:false ()
         in
         let { Keeper_runtime_trust_snapshot.reading; attention_fields; runtime;
               trust = runtime_trust } =
           Keeper_runtime_trust_snapshot.observe_status ~config ~meta:m
         in
         let { registry_entry; blocker; _ } = reading in
         let keeper_last_error =
           match registry_entry with
           | Some entry -> entry.last_error
           | None -> None
         in
         (* [last_turn_ago_s] counts from the last finished turn, so a Keeper
            ninety minutes into one turn read as ninety minutes silent (#29000).
            This is the registry's observation of the turn running now, the
            one the dashboard composite serves; [Null] when none runs. *)
         let live_turn =
           match Option.bind registry_entry Keeper_composite_observer.live_turn_observation with
           | None -> `Null
           | Some (live : Keeper_registry.turn_observation) ->
             `Assoc
               [ ("turn_id", `Int live.turn_id);
                 ( "elapsed_s",
                   Json_encode.float_opt
                     (Keeper_status_metrics.age_seconds_opt ~now_ts live.started_at) );
                 ( "last_progress_ago_s",
                   Json_encode.float_opt
                     (Keeper_status_metrics.age_seconds_opt ~now_ts live.last_progress_at) );
                 ("last_progress_kind", Json_encode.string_opt live.last_progress_kind);
                 ("active_tool_count", `Int live.active_tool_count);
               ]
         in
         let runtime_blocker =
           Option.map (fun (observation : runtime_blocker_observation) -> observation.surface) blocker
         in
         (* [for_caller] leaves these out for a caller who may not read them. *)
         let runtime_blocker_fields =
           runtime_blocker_fields_json_of_surface ~words:true runtime_blocker
         in
         let model_observability =
           Keeper_status_detail_observability.model_observability_json
             ~current_runtime_id:(Result.to_option route)
             ~runtime_blocker_class:
               (Option.map
                  (fun (blocker : runtime_blocker_surface) -> blocker.blocker_class)
                  runtime_blocker)
             ~runtime_trust
             (Keeper_status_detail_observability.latest_runtime_sample ~metrics_store)
         in
         let disposition =
           json_string_opt_member runtime_trust "disposition"
         in
         let disposition_reason =
           json_string_opt_member runtime_trust "disposition_reason"
         in
         let model_observability =
           match model_observability with
           | `Assoc fields ->
               `Assoc
                 (fields
                 @ [
                     ("disposition", Json_encode.string_opt disposition);
                     ( "disposition_reason",
                       Json_encode.string_opt disposition_reason );
                   ])
           | other -> other
         in
         let fields = [
           ("name", `String name);
           ("meta", Keeper_meta_json.meta_to_json m);
           ("instructions",
            if String.trim m.instructions = "" then `Null else `String m.instructions);
           ("paused", `Bool m.paused);
           ("keepalive_running", Keeper_status_bridge.keepalive_json reading);
           ("keeper_age_s", Json_encode.float_opt keeper_age_s);
           ("last_turn_ago_s", Json_encode.float_opt last_turn_ago_s);
           ("live_turn", live_turn);
           ("last_proactive_ago_s", Json_encode.float_opt last_proactive_ago_s);
           ("last_visible_proactive_ago_s", Json_encode.float_opt last_visible_proactive_ago_s);
           ("active_model", `Null);
           ("disposition", Json_encode.string_opt disposition);
           ("disposition_reason", Json_encode.string_opt disposition_reason);
           ("next_model_hint", `Null);
           ("runtime_runtime_metrics", runtime_runtime_metrics);
           ("sandbox_profile",
             `String (sandbox_profile_to_string m.sandbox_profile));
           ("network_mode",
             `String (network_mode_to_string m.network_mode));
           ("keeper_last_error",
             Json_encode.string_opt keeper_last_error);
           ("sandbox_live", sandbox_live);
         ] @ tool_audit_fields @ [
           ("lifecycle", `Assoc [
             ("created_at", `String m.created_at);
             ("updated_at", `String m.updated_at);
             ( "uptime_hours"
             , Json_encode.option
                 (fun age_s -> `Float (age_s /. Masc_time_constants.hour))
                 keeper_age_s );
           ]);
           ("activation_mode", Keeper_activation_mode.to_yojson m.activation_mode);
           ("proactive", `Assoc [
             ( "enabled"
             , `Bool (Keeper_lifecycle_gate_env.enabled Keeper_lifecycle_gate.Proactive m) );
             ("count_total", `Int m.runtime.proactive_rt.count_total);
             ("visible_count_total", `Int m.runtime.proactive_rt.visible_count_total);
             ("last_ts", `Float m.runtime.proactive_rt.last_ts);
             ( "last_ago_s"
             , Json_encode.float_opt last_proactive_ago_s );
             ("last_visible_ts", `Float m.runtime.proactive_rt.last_visible_ts);
             ( "last_visible_ago_s"
             , Json_encode.float_opt last_visible_proactive_ago_s );
             ( "last_outcome"
             , `String
                 (proactive_cycle_outcome_to_string
                    m.runtime.proactive_rt.last_outcome) );
             ("last_reason",
               if String.trim m.runtime.proactive_rt.last_reason = ""
               then `Null
               else `String m.runtime.proactive_rt.last_reason);
             ("last_preview",
               if String.trim m.runtime.proactive_rt.last_preview = ""
               then `Null
               else `String m.runtime.proactive_rt.last_preview);
           ]);
           ("policy", `Assoc [
             ("sandbox_profile",
               `String (sandbox_profile_to_string m.sandbox_profile));
             ("network_mode",
               `String (network_mode_to_string m.network_mode));
           ]);
        ] @ runtime_blocker_fields @ attention_fields @ [
           ("status_options", `Assoc [
             ("tail_turns", `Int tail_turns);
             ("tail_messages", `Int tail_messages);
             ("tail_bytes", `Int tail_bytes);
             ("fast", `Bool fast);
             ("include_context", `Bool include_context);
             ("include_metrics_overview", `Bool include_metrics_overview);
             ("include_history_tail", `Bool include_history_tail);
             ("include_repository_checkouts", `Bool include_repository_checkouts);
             ("include_kata_name_observation", `Bool include_kata_name_observation);
             ("tail_order", `String (tail_order_to_string tail_order));
           ]);
           ("context_budget", context_budget);
           ("model_observability", model_observability);
           ("runtime_trust", runtime_trust);
           ("chat_operations", chat_operation_status);
           ("runtime", runtime);
           ("workspace", workspace_surface_json m);
           ("sources", source_provenance_json config m);
           ("context", ctx_stats);
           ("next_request", next_request);
           ("metrics_overview", metrics_summary_to_json metrics_overview);
           ("metrics_tail", metrics_tail);
           ("history_tail", history_tail);
           ("history_tail_count",
             match history_tail with
             | `List xs -> `Int (List.length xs)
             | _ -> `Null);
           ("history_raw_count", Json_encode.int_opt history_raw_count);
           ("history_tail_error", Json_encode.string_opt history_tail_error);
           ("storage_paths", `Assoc [
             ("meta", `String (keeper_meta_path config m.name));
             ("metrics", `String (Dated_jsonl.base_dir metrics_store));
           ( "decisions"
           , `String (Keeper_types_support.keeper_decision_log_path config m.name) );
           ("session_dir", `String session_dir);
             ("history", `String history_path);
             ("history_internal", `String internal_history_path);
             ("evidence_dir", `String
               (Filename.concat
                 (Common.masc_dir_from_base_path ~base_path:config.base_path)
                 (Printf.sprintf "evidence/%s/%s"
                   (Workspace_utils.safe_filename m.name)
                   (Workspace_utils.safe_filename (Keeper_id.Trace_id.to_string m.runtime.trace_id)))));
           ]);
           (let sandbox = Keeper_sandbox.of_meta ~config:config ~meta:m in
           let keeper_visible_abs =
             let open Result.Syntax in
             let* profile_defaults =
               Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
                 ~base_path:config.base_path m.name
               |> Result.map_error Keeper_types_profile.keeper_toml_load_error_to_string in
             Keeper_workspace_namespace.resolve ~config ~meta:m ~profile_defaults
           in
           "execution_context", `Assoc [
             ("sandbox_id", `String sandbox.sandbox_id);
             ("sandbox_backend", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string sandbox.backend));
             ("sandbox_root", `String sandbox.root_arg);
             ("sandbox_container_root", Json_encode.string_opt sandbox.container_root);
             ("default_cwd", match keeper_visible_abs with Ok root -> `String root | Error _ -> `Null);
             ("namespace_error", match keeper_visible_abs with Ok _ -> `Null | Error detail -> `String detail);
             ("sandbox_profile", `String (sandbox_profile_to_string m.sandbox_profile));
             ("network_mode", `String (network_mode_to_string m.network_mode));
             ("keeper_last_error",
               Json_encode.string_opt keeper_last_error);
             ("sandbox_live", sandbox_live);
             ("repository_checkouts",
               Keeper_sandbox_control.repository_checkouts_json
                 ~include_repository_checkouts
                 ~config:config ~meta:m);
           ]);
         ] in
         tool_result_ok_data
           (for_caller
              ~caller:keeper_caller
              ~keeper:m.name
              fields)))
(* TEL-OK: 1-line delegate to ctx-free body. *)
