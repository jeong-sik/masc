(** Server_dashboard_http — Dashboard HTTP handlers (facade). *)

include Server_dashboard_http_core
include Server_dashboard_http_runtime_info
include Server_dashboard_http_execution_surfaces
include Server_dashboard_http_namespace_truth
open Masc_domain
open Server_utils

let dashboard_projection_cache_ttl_s =
  Server_dashboard_http_core_cache.dashboard_projection_cache_ttl_s
;;

let dashboard_namespace_truth_http_json =
  Server_dashboard_http_namespace_truth.dashboard_namespace_truth_http_json
;;

(* The cache key of one Board list read, made here and nowhere else. Each
   part that comes from the request or the workspace is written with its
   length, as [board:list:] writes its own: such a part may hold the [;]
   between the parts, and two reads that differ in any part must not share a
   cached payload. An absent part is [-], which no written part is. *)
let board_memory_cache_key
      ~reader
      ~base_path
      ~hearth
      ~author_filter
      ~text_query
      ~sort_by
      ~exclude_system
      ~exclude_automation
      ~signal_only
      ~limit
      ~offset
      ~voter
  =
  let key_part = function
    | Some value -> Printf.sprintf "%d:%s" (String.length value) value
    | None -> "-"
  in
  Printf.sprintf
    "board:memory:%s;%s;%s;%s;%b;%b;%b;%d;%d;%s;%s;%s"
    (Masc_board_handlers.Board_access.cache_key reader)
    (key_part hearth)
    (key_part author_filter)
    (board_sort_label sort_by)
    exclude_system
    exclude_automation
    signal_only
    limit
    offset
    (key_part base_path)
    (key_part voter)
    (key_part text_query)
;;

let dashboard_board_payload
      ~reader
      ?config
      ?hearth
      ?author_filter
      ?text_query
      ?(sort_by = Board_dispatch.Hot)
      ?(exclude_system = false)
      ?(exclude_automation = false)
      ?(signal_only = false)
      ?(limit = 100)
      ?(offset = 0)
      ?voter
      ()
  : Dashboard_cache.cached_payload
  =
  let limit = clamp ~min_v:1 ~max_v:500 limit in
  let offset = clamp ~min_v:0 ~max_v:5000 offset in
  let author_filter = Option.map String.trim author_filter in
  let cache_key =
    board_memory_cache_key
      ~reader
      ~base_path:(Option.map (fun (config : Workspace.config) -> config.base_path) config)
      ~hearth
      ~author_filter
      ~text_query
      ~sort_by
      ~exclude_system
      ~exclude_automation
      ~signal_only
      ~limit
      ~offset
      ~voter
  in
  (* /api/v1/dashboard/board was measured at 30-44s on hot keeper
     fleets.  The compute below scans the post store, fetches the
     karma map, and per-post enriches with vote + contributor
     quality.  Running this on the Eio main domain blocked every
     other HTTP fiber for the duration.  [Dashboard_cache] submits
     the work to a worker domain and keeps user requests on the
     cache fast-path so they never wait for this refresh. *)
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    cache_key ~ttl:dashboard_projection_cache_ttl_s
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      let fetch ~exclude_system ~exclude_automation fetch_limit =
        Board_dispatch.list_posts
          ~reader
          ?hearth
          ~sort_by
          ~exclude_system
          ~exclude_automation
          ?author_filter
          ?text_query
          ~limit:fetch_limit
          ()
      in
      let paged, has_more, total_json, filtered_out_count, signal_scan_truncated =
        if signal_only
        then (
          let page =
            Server_board_list_http.scan_signal_page
              ~exclude_automation
              ~offset
              ~limit
              (fetch ~exclude_system:false ~exclude_automation:false)
          in
          page.paged, page.has_more, `Null, page.filtered_out_count, page.signal_scan_truncated)
        else (
          let base_fetch =
            board_fetch_limit ~exclude_system ~exclude_automation ~limit ~offset
          in
          (* One extra post establishes whether another page exists. *)
          let posts = fetch ~exclude_system ~exclude_automation (base_fetch + 1) in
          let fetched_len = List.length posts in
          let has_more = fetched_len > offset + limit in
          ( posts |> drop offset |> take limit
          , has_more
          , (if has_more then `Null else `Int fetched_len)
          , 0
          , false ))
      in
      let karma_map = Board_dispatch.get_all_karma ~reader () in
      let get_karma author = Option.value ~default:0 (List.assoc_opt author karma_map) in
      let posts_json =
        List.map
          (fun (post : Board.post) ->
             let author = Board.Agent_id.to_string post.author in
             let post_id = Board.Post_id.to_string post.id in
             let current_vote = board_current_vote_for_post ~reader ~voter ~post_id in
             board_post_dashboard_json
               ?current_vote
               ~author_karma:(get_karma author)
               post)
          paged
      in
      `Assoc
        [ "generated_at", `String (Masc_domain.now_iso ())
        ; ( "summary"
          , `Assoc
              [ "visible_posts", `Int (List.length posts_json)
              ; "sort_by", `String (board_sort_label sort_by)
              ; "exclude_system", `Bool exclude_system
              ; "exclude_automation", `Bool exclude_automation
              ] )
        ; "posts", `List posts_json
        ; "count", `Int (List.length posts_json)
        ; "limit", `Int limit
        ; "offset", `Int offset
        ; "has_more", `Bool has_more
        ; "total", total_json
        ; "sort_by", `String (board_sort_label sort_by)
        ; "signal_only", `Bool signal_only
        ; "filtered_out_count", `Int filtered_out_count
        ; "signal_scan_truncated", `Bool signal_scan_truncated
        ]))
;;


let dashboard_memory_http_payload ?config ~reader ~actor request : Dashboard_cache.cached_payload =
  let hearth = query_param request "hearth" in
  let author_filter =
    query_param request "author"
    |> Option.map String.trim
    |> Fun.flip Option.bind (fun s ->
      if s = "" then None else Some s)
  in
  (* The Board search box. A blank one is no query, so it shares the
     unfiltered payload. *)
  let text_query = String_util.option_trim (query_param request "q") in
  let sort_by = board_sort_order_of_request request in
  let exclude_system = bool_query_param request "exclude_system" ~default:false in
  let exclude_automation = bool_query_param request "exclude_automation" ~default:false in
  let signal_only = bool_query_param request "signal_only" ~default:false in
  let limit = int_query_param request "limit" ~default:100 |> clamp ~min_v:1 ~max_v:500 in
  let offset =
    int_query_param request "offset" ~default:0 |> clamp ~min_v:0 ~max_v:5000
  in
  let voter = match actor with
    | Some _ -> actor
    | None -> board_voter_query request
  in
  dashboard_board_payload
    ~reader
    ?config
    ?hearth
    ?author_filter
    ?text_query
    ~sort_by
    ~exclude_system
    ~exclude_automation
    ~signal_only
    ~limit
    ~offset
    ?voter
    ()
;;


(** Read the resolved-history page bounds. [?limit=<rows>] caps the returned
    decisions and [?window=<minutes>] caps how far back they may be dated,
    matching the [?window=] idiom of {!dashboard_gate_tool_events_http_json}.
    Both are clamped by the approval queue, which owns the bounds; the clamp
    here only keeps a hostile query from allocating before that. [offset] and
    [status_filter] used to be parsed and cache-keyed here while the projection
    discarded them, which fragmented the cache across keys that computed
    identical payloads — they are gone rather than silently ignored. *)
let gate_cache_prefix ~base_path = Printf.sprintf "gate:%s;" base_path

let invalidate_gate_snapshots ~base_path =
  Dashboard_cache.invalidate_prefix (gate_cache_prefix ~base_path)
;;

let dashboard_gate_http_payload request ~base_path : Dashboard_cache.cached_payload =
  let limit =
    int_query_param
      request
      "limit"
      ~default:Keeper_approval.Audit.recent_resolved_history_limit
    |> clamp ~min_v:1 ~max_v:Keeper_approval.Audit.recent_resolved_max_limit
  in
  let window_minutes =
    int_query_param
      request
      "window"
      ~default:Keeper_approval.Audit.recent_resolved_default_window_minutes
    |> clamp
         ~min_v:Keeper_approval.Audit.recent_resolved_min_window_minutes
         ~max_v:Keeper_approval.Audit.recent_resolved_max_window_minutes
  in
  let force = bool_query_param request "force" ~default:false in
  let approval_queue_revision =
    Keeper_approval_queue.store_revision_for_workspace ~base_path
  in
  let cache_key =
    Printf.sprintf
      "%s%d;%d;%d"
      (gate_cache_prefix ~base_path)
      limit
      window_minutes
      approval_queue_revision
  in
  let compute =
    Pool_work.cpu ~name:__FUNCTION__ (fun () ->
      Dashboard_gate.dashboard_json ~base_path ~limit ~window_minutes)
  in
  if force then Dashboard_cache.invalidate cache_key;
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    cache_key ~ttl:dashboard_projection_cache_ttl_s compute
;;

let dashboard_gate_http_json request ~base_path : Yojson.Safe.t =
  (dashboard_gate_http_payload request ~base_path).json
;;

(** Read the optional [?window=<minutes>] query param.
    Defaults to 60 minutes; clamped to [5..1440]. *)
let dashboard_gate_tool_events_http_json request ~base_path : Yojson.Safe.t =
  let window =
    int_query_param request "window" ~default:60 |> clamp ~min_v:5 ~max_v:1440
  in
  Dashboard_gate_metrics.gate_tool_events_json
    ~base_path
    ~window_minutes:window
    ()
;;

(* Both the HTTP/1 router and the H2 gateway serve this projection, and the H2
   registration carries a comment requiring the two to stay identical. Caching
   at each call site would have been two copies of the policy and the first
   chance for them to drift, so the cache lives with the projection and both
   routes call this.

   The route was offloaded but uncached, so every dashboard read re-ran the
   schedule scan every time: measured 272 ms cold and 204 ms warm for a 96 KB
   response, the second pass no cheaper than the first. Its sibling
   (tool-quality) already pairs the offload with the cache;
   this one only ever had half the pair.

   [live_cache_ttl_s] is the 30 s tier documented for "frequently-changing data
   such as active keeper state" — schedule state belongs there rather than in
   the 120 s projection tier. The key is base_path and [active_only]: the fleet
   list and the active-only list the Dashboard calendar reads are each one
   entry per workspace. Target-scoped pages, cursor pages and exact lookups
   bypass this cache below. [name] is the pool work's label: the two lists
   differ in rows built (20 against up to 200), so each keeps its own. *)
let scheduled_automation_cached_payload ~name ~active_only ~(config : Workspace.config) :
  Dashboard_cache.cached_payload
  =
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    (Server_dashboard_http_core_cache.scheduled_automation_cache_key
       ~base_path:config.base_path
       ~active_only)
    ~ttl:Server_dashboard_http_core_cache.live_cache_ttl_s
    (Pool_work.cpu ~name (fun () ->
      Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
        ~active_only
        config))
;;

let dashboard_scheduled_automation_http_json ~config =
  (scheduled_automation_cached_payload ~name:__FUNCTION__ ~active_only:false ~config).json
;;

type scheduled_automation_http_response =
  | Scheduled_automation_payload of Dashboard_cache.cached_payload
  | Scheduled_automation_json of Yojson.Safe.t

let dashboard_scheduled_automation_query_http_response
  ~(config : Workspace.config)
  (request : Httpun.Request.t)
  : scheduled_automation_http_response
  =
  match Server_utils.query_param request "schedule_id" with
  | None ->
    let active_only =
      Server_utils.bool_query_param request "active_only" ~default:false
    in
    (* A target selector and a cursor bypass the shared cache the same way the
       exact lookup does: a client-controlled value in a cache key is a key per
       caller. [active_only] has two values, so both of its lists are cached. *)
    (match Server_utils.query_param request "payload_target",
           Server_utils.query_param request "cursor" with
     | None, None ->
       Scheduled_automation_payload
         (scheduled_automation_cached_payload
            ~name:(if active_only then "dashboard_active_schedules_http_json" else "dashboard_scheduled_automation_http_json")
            ~active_only
            ~config)
     | payload_target, cursor ->
       Scheduled_automation_json
         (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
              ?payload_target ~active_only ?cursor
              config)))
  | Some schedule_id ->
    Scheduled_automation_json
      (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
         Server_dashboard_schedule_projection.scheduled_automation_exact_lookup_json
           config
           (* NDT-OK: the request boundary is where wall-clock enters, so the
              projection stays a pure function of (state, now). *)
           ~now:(Unix.gettimeofday ())
           ~schedule_id))
;;

let dashboard_scheduled_automation_query_http_json
  ~(config : Workspace.config)
  (request : Httpun.Request.t)
  : Yojson.Safe.t
  =
  match dashboard_scheduled_automation_query_http_response ~config request with
  | Scheduled_automation_payload payload -> payload.json
  | Scheduled_automation_json json -> json
;;

type approval_resolve_http_error =
  | Bad_request of string
  | Gone of Keeper_approval_queue.resolve_error
  | Unavailable of Keeper_approval_queue.resolve_error

let approval_resolve_decision_field = "decision"
let approval_resolve_reason_field = "reason"
let approval_resolve_approve_name = "approve"
let approval_resolve_reject_name = "reject"
let approval_resolve_decision_required_message = "decision is required"
let approval_resolve_decision_invalid_message = "decision must be 'approve' or 'reject'"
let approval_resolve_reject_reason_required_message =
  "reason is required when decision is 'reject'"

type approval_resolve_decision =
  | Approval_resolve_approve
  | Approval_resolve_reject of string

let approval_resolve_decision_name = function
  | Approval_resolve_approve -> approval_resolve_approve_name
  | Approval_resolve_reject _ -> approval_resolve_reject_name
;;

let approval_resolve_decision_to_queue_decision = function
  | Approval_resolve_approve -> Keeper_approval_queue_rules_types.Decision.Approve
  | Approval_resolve_reject reason -> Keeper_approval_queue_rules_types.Decision.Reject reason
;;

let approval_resolve_decision_of_json args =
  match Safe_ops.json_string_opt approval_resolve_decision_field args with
  | None -> Error (Bad_request approval_resolve_decision_required_message)
  | Some raw ->
    (match raw |> String.trim |> String.lowercase_ascii with
     | name when String.equal name approval_resolve_approve_name ->
       Ok Approval_resolve_approve
     | name when String.equal name approval_resolve_reject_name ->
       (* A refusal the keeper cannot read is a refusal it cannot answer:
          polisher spent 20+ turns re-sending echo ok against the constant
          "dashboard rejected approval" because nothing said what was
          missing. An absent reason is a bad request, not a default. *)
       (match
          Safe_ops.json_string_opt approval_resolve_reason_field args
          |> Option.map String.trim
        with
        | None | Some "" ->
          Error (Bad_request approval_resolve_reject_reason_required_message)
        | Some reason -> Ok (Approval_resolve_reject reason))
     | _ -> Error (Bad_request approval_resolve_decision_invalid_message))
;;

let approval_resolve_http_error_to_string = function
  | Bad_request msg -> msg
  | Gone err -> Keeper_approval_queue.resolve_error_to_string err
  | Unavailable err -> Keeper_approval_queue.resolve_error_to_string err
;;

let dashboard_gate_resolve_http_json ?workspace_config ~base_path ~created_by ~(args : Yojson.Safe.t) ()
  : (Yojson.Safe.t, approval_resolve_http_error) result
  =
  let admitted =
    match workspace_config with
    | None ->
      (match args with
       | `Assoc fields when List.mem_assoc "expected_workspace" fields ->
         Error (Bad_request "workspace precondition cannot be verified")
       | _ -> Ok args)
    | Some config ->
      (match Workspace.validate_expected_workspace ~config args with
       | Ok args -> Ok args
       | Error error ->
         Error (Bad_request (Workspace.expected_workspace_error_message error)))
  in
  match admitted with
  | Error _ as error -> error
  | Ok args ->
  match Safe_ops.json_string_opt "id" args with
  | None -> Error (Bad_request "id is required")
  | Some id ->
    let remember_rule =
      Safe_ops.json_bool_opt "remember_rule" args |> Option.value ~default:false
    in
    let rule_expires_at =
      if not remember_rule then Ok None
      else
        match Yojson.Safe.Util.member "rule_expires_at" args with
        | `Null -> Ok None
        | (`Int _ | `Float _) ->
          (match Safe_ops.json_float_opt "rule_expires_at" args with
           | Some value when Float.is_finite value -> Ok (Some value)
           | Some _ | None ->
             Error (Bad_request "rule_expires_at must be a finite number or null"))
        | `Intlit raw ->
          (match float_of_string_opt raw with
           | Some value when Float.is_finite value -> Ok (Some value)
           | Some _ | None ->
             Error (Bad_request "rule_expires_at must be a finite number or null"))
        | `Bool _ | `String _ | `Assoc _ | `List _ ->
          Error (Bad_request "rule_expires_at must be a finite number or null")
    in
    (* A missing [decision] field must not default to approve — this
       resolves a pending HITL approval, so an omitted/malformed decision is a
       bad request, not a silent grant. Mirrors the [id]-required check above. *)
    (* Carry the canonical name alongside the decision so the success response
       echoes what was applied without re-matching [approval_decision] (whose
       [Edit] arm is never produced here). *)
    match rule_expires_at with
    | Error _ as error -> error
    | Ok rule_expires_at ->
    (match approval_resolve_decision_of_json args with
     | Error _ as err -> err
     | Ok decision ->
       let decision_name = approval_resolve_decision_name decision in
       let decision = approval_resolve_decision_to_queue_decision decision in
       (match
          Keeper_approval_queue.resolve_with_policy
            ~base_path
            ~id
            ~decision
            ~source:Keeper_approval_queue_rules_types.Human_operator
            ~remember_rule
            ?rule_expires_at
            ~created_by
            ()
        with
        | Ok result ->
          Ok
            (`Assoc
                [ "ok", `Bool true
                ; "id", `String id
                ; "decision", `String decision_name
                ; ( "rule_id"
                  , match result.remembered_rule with
                    | Some rule -> `String rule.id
                    | None -> `Null )
                ; ( "rule_expires_at"
                  , match result.remembered_rule with
                    | Some { expires_at = Some expires_at; _ } -> `Float expires_at
                    | Some { expires_at = None; _ } | None -> `Null )
                ; ( "audit_receipts"
                  , `List
                      (List.map
                         Keeper_approval.Audit.receipt_to_yojson
                         result.audit_receipts) )
                ])
        | Error (Keeper_approval_queue.Delivery_failed _ as err) ->
          Error (Unavailable err)
        | Error (Keeper_approval_queue.Persistence_failed _ as err) ->
          Error (Unavailable err)
        | Error
            (( Keeper_approval_queue.Not_found _
             | Keeper_approval_queue.Already_resolved _ ) as err) ->
          Error (Gone err)))
;;

let dashboard_gate_retry_http_json ~workspace_config ~base_path ~requested_by ~(args : Yojson.Safe.t) =
  let open Result.Syntax in
  let* args =
    match Workspace.validate_expected_workspace ~config:workspace_config args with
    | Ok args -> Ok args
    | Error error -> Error (Workspace.expected_workspace_error_message error)
  in
  let* fields =
    match args with
    | `Assoc fields -> Ok fields
    | _ -> Error "retry request must be an object"
  in
  let allowed =
    [ "id"
    ; "input_hash"
    ; "sequence"
    ; "exact_attempt"
    ; "summary_attempt_disposition"
    ]
  in
  let rec duplicate seen = function
    | [] -> None
    | (key, _) :: rest ->
      if List.mem key seen then Some key else duplicate (key :: seen) rest
  in
  let* () =
    match duplicate [] fields with
    | Some field -> Error ("retry request contains duplicate field " ^ field)
    | None ->
      (match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
       | Some (field, _) ->
         Error ("retry request contains unsupported field " ^ field)
       | None -> Ok ())
  in
  let required field =
    match List.assoc_opt field fields with
    | Some value -> Ok value
    | None -> Error ("retry request." ^ field ^ " is required")
  in
  let* id_json = required "id" in
  let* id =
    match id_json with
    | `String value when String.trim value <> "" -> Ok value
    | _ -> Error "retry request.id must be a non-blank string"
  in
  let* input_hash_json = required "input_hash" in
  let* expected_input_hash =
    match input_hash_json with
    | `String value when Keeper_approval_queue_rules_types.is_lowercase_sha256 value ->
      Ok value
    | _ -> Error "retry request.input_hash must be a lowercase SHA-256"
  in
  let* sequence_json = required "sequence" in
  let* expected_sequence =
    match sequence_json with
    | `Int value when value > 0 -> Ok value
    | _ -> Error "retry request.sequence must be a positive integer"
  in
  let* exact_attempt_json = required "exact_attempt" in
  let* expected_exact_attempt =
    Keeper_approval_queue_rules_types.exact_attempt_state_of_yojson_with_error
      exact_attempt_json
  in
  let* disposition_json = required "summary_attempt_disposition" in
  let* expected_disposition =
    Keeper_approval_queue_rules_types.summary_attempt_disposition_of_yojson_with_error
      disposition_json
  in
  let* () =
    match expected_disposition with
    | Keeper_approval_queue_rules_types.Summary_attempt_identity_unbound
    | Keeper_approval_queue_rules_types.Summary_attempt_persistence_uncertain ->
      Ok ()
    | Keeper_approval_queue_rules_types.Summary_attempt_pre_worker_unavailable _ ->
      Ok ()
    | Keeper_approval_queue_rules_types.Summary_attempt_ready
    | Keeper_approval_queue_rules_types.Summary_attempt_in_flight
    | Keeper_approval_queue_rules_types.Summary_attempt_settled -> Error "retry request disposition is not operator-rearmable"
  in
  match
    Keeper_gate.retry_blocked_auto_judge
      ~base_path
      ~requested_by
      ~expected_input_hash
      ~expected_sequence
      ~expected_exact_attempt
      ~expected_disposition
      id
  with
  | Error _ as error -> error
  | Ok () -> Ok (`Assoc [ "ok", `Bool true; "id", `String id ])
;;

let dashboard_gate_rule_delete_http_json
      ~base_path
      ~deleted_by
      ~(args : Yojson.Safe.t)
  : (Yojson.Safe.t, string) result
  =
  match Safe_ops.json_string_opt "id" args with
  | None -> Error "id is required"
  | Some id ->
    (match Keeper_approval_queue_rules.delete_rule ~base_path ~id () with
     | Ok deleted ->
         let audit_receipt =
           Keeper_approval.Audit.record_rule_deleted
             ~base_path
             ~deleted_by
             deleted
         in
         Ok
           (`Assoc
               [ "ok", `Bool true
               ; "id", `String deleted.id
               ; "audit", Keeper_approval.Audit.receipt_to_yojson audit_receipt
               ])
       | Error error ->
         Error (Keeper_approval_queue_rules_types.rule_store_error_to_string error))
;;

let dashboard_schedule_prune_http_json
      ~config
      ~operator_name
  : (Yojson.Safe.t, string) result
  =
  Server_dashboard_http_schedule_actions.prune_http_json
    ~config
    ~operator_name
;;

type planning_view = Full_planning | Work_planning

let full_planning_goal_fields config =
  (* The verification ledger joins each goal at the API boundary
     (goal_to_yojson is the persistence codec and stays untouched).
     The ledger is loaded ONCE per request and joined in memory; a store that
     does not decode renders the explicit [ledger_error] marker per goal —
     never the pre-verification default, which would disguise corruption as
     "not verified yet". *)
  let records_by_goal_id =
    Goal_verification.load_records_by_goal_id_authoritative config
  in
  let verifier_observations = Goal_verification_agent.capture_observations () in
  let criterion_review_for_goal = Goal_criterion_review.projector (Goal_criterion_review.load config) in
  fun (goal : Goal_store.goal) ->
    let record =
      match records_by_goal_id with
      | Error _ -> None
      | Ok records_by_goal_id ->
        Goal_store.Goal_id_map.find_opt goal.id records_by_goal_id
    in
    let verification =
      match records_by_goal_id with
      | Error detail -> Goal_verification.ledger_error_to_yojson detail
      | Ok _ ->
        (match record with
         | Some record -> record
         | None -> Goal_verification.default_record ~goal_id:goal.id)
        |> Goal_verification.record_to_yojson_for_goal ~with_confirmation_timing:true ~goal
    in
    [ "verification", verification
    ; "criterion_review", criterion_review_for_goal goal
    ; "verifier_unreconciled",
      Goal_verification_agent.unreconciled_from_snapshot_to_yojson
        verifier_observations ~config ~record goal ]
;;

let planning_json ~(config : Workspace.config) view : Yojson.Safe.t =
  match Goal_store.list_goals_result config () with
  | Error detail -> Goal_unavailable_envelope.to_yojson detail
  | Ok goals ->
  let rollup = Goal_store.compute_rollup goals in
  let goal_fields = match view with
    | Full_planning -> full_planning_goal_fields config
    | Work_planning ->
      let current_review = Goal_criterion_review.summary_projector (Goal_criterion_review.load config) in
      fun goal -> ["criterion_review", current_review goal] in
  let goal_json goal =
    match Goal_store.goal_to_yojson goal with
    | `Assoc fields -> `Assoc (fields @ goal_fields goal)
    | json -> json
  in
  (* A Task awaiting verification is finished work waiting on a verifier, and
     the same surface draws that queue's length on its own tab. Counting it as
     in_progress made one screen give the seven Tasks two numbers under two
     words, and the word that named the wait was the one the count hid. *)
  let task_rollup =
    dashboard_tasks_safe config
    |> List.fold_left
         (fun (todo, claimed, running, awaiting, done_count, cancelled)
              (task : Masc_domain.task) ->
            match task.task_status with
            | Todo -> todo + 1, claimed, running, awaiting, done_count, cancelled
            | Claimed _ -> todo, claimed + 1, running, awaiting, done_count, cancelled
            | InProgress _ ->
              todo, claimed, running + 1, awaiting, done_count, cancelled
            | AwaitingVerification _ ->
              todo, claimed, running, awaiting + 1, done_count, cancelled
            | Done _ ->
              todo, claimed, running, awaiting, done_count + 1, cancelled
            | Cancelled _ ->
              todo, claimed, running, awaiting, done_count, cancelled + 1)
         (0, 0, 0, 0, 0, 0)
  in
  let ( todo_count
      , claimed_count
      , running_count
      , awaiting_verification_count
      , done_count
      , cancelled_count )
    =
    task_rollup
  in
  let history = match view with
    | Full_planning -> ["goal_history", Dashboard_goals.unlisted_goal_history_json ~config ~goals]
    | Work_planning -> [] in
  `Assoc
    ([ "generated_at", `String (Masc_domain.now_iso ())
     ; "goals", `List (List.map goal_json goals) ] @ history @
    [ "rollup", Goal_store.rollup_to_yojson rollup
    ; ( "task_backlog"
      , `Assoc
          [ "todo", `Int todo_count
          ; "claimed", `Int claimed_count
          ; "in_progress", `Int running_count
          ; "awaiting_verification", `Int awaiting_verification_count
          ; "done", `Int done_count
          ; "cancelled", `Int cancelled_count
          ] )
    ])
;;

let planning_cache_key = Server_dashboard_http_core_cache.planning_cache_key
let work_planning_cache_key = Server_dashboard_http_core_cache.work_planning_cache_key

let dashboard_planning_http_json ~config = planning_json ~config Full_planning

let cached_planning ~(config : Workspace.config) view =
  let key = match view with Full_planning -> planning_cache_key | Work_planning -> work_planning_cache_key in
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    (key ~base_path:config.base_path)
    ~ttl:Server_dashboard_http_core_cache.standard_cache_ttl_s
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       planning_json ~config view))
;;

let cached_planning_payload ~config = cached_planning ~config Full_planning
let cached_work_planning_payload ~config = cached_planning ~config Work_planning

let install_goal_projection_observer () =
  Atomic.set Workspace_hooks.on_goal_projection_mutation_fn (fun ~base_path ->
    Server_dashboard_http_core_cache.invalidate_planning_projections ~base_path ();
    Goal_projection_broadcast.changed ())
;;

let dashboard_goals_tree_http_json ~(config : Workspace.config) : Yojson.Safe.t =
  Dashboard_goals.dashboard_goals_tree_json ~config
;;

let goals_view_scope scope = function
  | Dashboard_goals.Full_tree -> scope
  | Work_tree -> "work:" ^ scope
  | Pulse_summary -> "pulse:" ^ scope
;;

let direct_goals_tree_reads = Dashboard_fresh_read.create ()

let direct_goals_view_payload ~(scope : Mcp_server.workspace_scope) ~accept_encoding view =
  let encoding = match Http_response_payload.negotiate_encoding accept_encoding with
    | Http_response_payload.Prefer_zstd -> "zstd"
    | Http_response_payload.Prefer_gzip -> "gzip"
    | Http_response_payload.Identity_only -> "identity" in
  let key = "goals_tree_direct:" ^ goals_view_scope (Mcp_server.Workspace_scope_epoch.to_string scope.epoch) view ^ ":" ^ encoding in
  let work = Pool_work.cpu ~name:__FUNCTION__ (fun () ->
    let json = Dashboard_goals.dashboard_goals_tree_for_view ~config:scope.config view in
    let body, headers = Http_response_payload.compress_body ~accept_encoding (Yojson.Safe.to_string json) in
    json, body, headers) in
  match Dashboard_cache.within_default_compute_window ~key (fun () ->
    Dashboard_fresh_read.run direct_goals_tree_reads ~key work) with
  | Ok payload -> Ok payload
  | Error json -> Error json
;;

let direct_goals_tree_payload ~scope ~accept_encoding = direct_goals_view_payload ~scope ~accept_encoding Full_tree
let direct_work_goals_payload ~scope ~accept_encoding = direct_goals_view_payload ~scope ~accept_encoding Work_tree
let direct_pulse_goals_payload ~scope ~accept_encoding = direct_goals_view_payload ~scope ~accept_encoding Pulse_summary

let goal_tree_scope_current state (scope : Mcp_server.workspace_scope) =
  Mcp_server.Workspace_scope_epoch.equal scope.epoch (Mcp_server.workspace_scope state).epoch
;;

(* The tree's key names the goal projection generation, so the
   read after any goal or measurement write found no entry and computed the
   tree in the read. On 2026-10-28 one such read took 9.3 s, and
   [/api/v1/dashboard/goals] was the second read that timed out most often in
   the TUIs' logs (30 of 126 after 06:00 KST, against their 10 s budget).

   The read now carries the newest tree it filled into the new generation's key
   as a stale entry: it answers with that tree at once and the new one is
   computed in the background. The first read after boot still computes.

   What it carries from is the highest generation filled per workspace, not the
   last fill to finish: two computes that finish out of order (generation 2
   before 1) would otherwise make the next read answer with generation 1's
   tree after generation 2's had been served. *)
let goals_tree_filled = High_water_marks.create ()

let goal_cache_namespace = "goal_projection:"
let indirect_goal_cache_prefix = goal_cache_namespace ^ "indirect:"

(* Cache keys can reach HTTP timeout diagnostics. An aliased task directory
   can be outside the workspace whose path the reader already knows. *)
let goal_cache_prefix tasks_dir = goal_cache_namespace ^ Auth.sha256_hash tasks_dir ^ ":"

let invalidate_task_linked_goals ~base_path:_ ~committed_tasks_dir =
  match committed_tasks_dir with
  | None -> Dashboard_cache.invalidate_prefix goal_cache_namespace
  | Some dir ->
    Dashboard_cache.invalidate_prefix (goal_cache_prefix ("resolved:" ^ dir));
    Dashboard_cache.invalidate_prefix indirect_goal_cache_prefix

let goal_source_path path =
  try "resolved:" ^ Unix.realpath path
  with Unix.Unix_error _ -> "unresolved:" ^ path

let indirect_backlog_file path =
  match Unix.lstat path with
  | stats -> stats.st_kind <> Unix.S_REG
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
  | exception Unix.Unix_error _ -> true

let goal_cache_scope ~(config : Workspace.config) =
  (* A backlog can also be read through a symlink at the primary or recovery
     filename. Its writer can live outside this reader's task directory. *)
  let primary = Workspace_backlog.backlog_path config in
  let recovery = Workspace_backlog.backlog_recovery_path config in
  let tasks =
    if indirect_backlog_file primary || indirect_backlog_file recovery then
      let paths = Printf.sprintf "%S:%S" (goal_source_path primary) (goal_source_path recovery) in
      indirect_goal_cache_prefix ^ Auth.sha256_hash paths ^ ":"
    else goal_cache_prefix (goal_source_path (Workspace.tasks_dir config)) in
  Printf.sprintf "%s%S:%S" tasks config.base_path (goal_source_path (Workspace.masc_dir config))

let goal_detail_cache_key ~config ~goal_id =
  Printf.sprintf "%s:detail:%S:%d" (goal_cache_scope ~config) goal_id
    (Goal_projection_generation.current ())

let cached_goals_view_payload ~(config : Workspace.config) view =
  let scope = goal_cache_scope ~config ^ ":" ^ goals_view_scope "tree" view in
  let generation = Goal_projection_generation.current () in
  let key_for generation = Printf.sprintf "%s:%d" scope generation in
  let key = key_for generation in
  (match High_water_marks.find goals_tree_filled scope with
   | Some filled when filled <> generation ->
     Dashboard_cache.seed_stale_from_if_missing key
       ~from:(key_for filled)
       ~stale_for:Server_dashboard_http_core_cache.standard_cache_ttl_s
   | Some _ | None -> ());
  Dashboard_cache.get_or_compute_payload
    ~preparation:Dashboard_cache.Http_encodings
    key
    ~ttl:Server_dashboard_http_core_cache.standard_cache_ttl_s
    (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
       let json = Dashboard_goals.dashboard_goals_tree_for_view ~config view in
       High_water_marks.raise_to goals_tree_filled scope generation;
       json))
;;

let cached_goals_tree_payload ~config = cached_goals_view_payload ~config Full_tree
let cached_work_goals_payload ~config = cached_goals_view_payload ~config Work_tree
let cached_pulse_goals_payload ~config = cached_goals_view_payload ~config Pulse_summary

(* Composite keeper JSON, goal collect_* helpers, and error taxonomy are
   extracted to [Server_dashboard_http_composite_enrich] (godfile decomp). *)
include Server_dashboard_http_composite_enrich

let dashboard_goal_detail_http_json ~(config : Workspace.config) ~goal_id : Yojson.Safe.t =
  match Dashboard_goals.goal_detail_json ~config ~goal_id with
  | Ok json -> json
  | Error message ->
    `Assoc [ "ok", `Bool false; "error", `String message; "goal_id", `String goal_id ]
;;

let explicit_operator_actor ~authorized_actor request =
  match Server_auth_context.current () with
  | Some (_ : Server_auth_context.caller_context) -> Ok authorized_actor
  | None ->
    (match
       Server_auth.auth_token_from_request request,
       Server_auth.request_actor_hint request
     with
     | None, None -> Error "operator request actor is required"
     | None, Some _
     | Some _, None
     | Some _, Some _ -> Ok authorized_actor)
;;

let legacy_operator_keeper_caller () =
  match
    Runtime_account_access.keeper_access_environment (),
    Server_auth.request_credential_standing ()
  with
  | Runtime_account_access.Test_operator_access, Server_auth.Operator_credential ->
    Keeper_access.Operator_keeper_turn
  | ( ( Runtime_account_access.Test_operator_access
      | Runtime_account_access.Multi_account_zone _
      | Runtime_account_access.No_keeper_access )
    , ( Server_auth.Operator_credential
      | Server_auth.Agent_credential
      | Server_auth.Player_credential
      | Server_auth.No_credential ) ) ->
    Keeper_access.Unresolved_turn
;;

let operator_control_context ~keeper_caller ~state ~sw ~clock ~config ~agent_name
    : _ Operator_control.context
  =
  { config
  ; agent_name
  ; sw
  ; clock
  ; proc_mgr = state.Mcp_server.proc_mgr
  ; net = state.Mcp_server.net
  ; delegated_dispatch =
      Some
        (Keeper_tool_boundary.delegated_dispatch
           ~keeper_caller
           ~config
           ~agent_name
           ~sw
           ~clock
           ~proc_mgr:state.Mcp_server.proc_mgr
           ~net:state.Mcp_server.net
           ~publication_recovery_provider:
             (Mcp_server.publication_recovery_availability_provider state)
           ())
  ; mcp_session_id = None
  }
;;

let operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor =
  let agent_name =
    match actor with
    | Operator_control.Actor_name name | Operator_control.Browser_operator name -> name
  in
  let workspace_scope = Mcp_server.workspace_scope state in
  operator_control_context
    ~keeper_caller ~state ~sw ~clock ~config:workspace_scope.config ~agent_name
;;

let operator_actor_of_caller (caller : Auth_gate.authenticated) =
  match caller.principal with
  | Authz_types.Principal.Human id ->
    let name = Authz_types.User_id.to_string id in
    (match caller.binding with
     | Auth_gate.Session _ ->
       (match caller.role with
        | Masc_domain.Admin -> Operator_control.Browser_operator name
        | Masc_domain.Worker | Masc_domain.Player ->
          Operator_control.Actor_name name)
     | Auth_gate.Pat _ | Auth_gate.Service_credential _ | Auth_gate.Player_credential _ ->
       Operator_control.Actor_name name)
  | Authz_types.Principal.Service id ->
    Operator_control.Actor_name (Authz_types.Service_id.to_string id)
;;

let operator_action_for_caller_http_json ~state ~sw ~clock ~caller ~args =
  let actor = operator_actor_of_caller caller in
  let keeper_caller = Keeper_access.Caller caller in
  let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
  Operator_control.action_json ~actor ctx args
;;

let operator_action_http_json ?keeper_caller ~state ~sw ~clock ~authorized_actor request ~args =
  match explicit_operator_actor ~authorized_actor request with
  | Error _ as error -> error
  | Ok name ->
    let actor = Operator_control.Actor_name name in
    let keeper_caller =
      match keeper_caller with
      | Some c -> c
      | None -> legacy_operator_keeper_caller ()
    in
    let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
    Operator_control.action_json ~actor ctx args
;;

let operator_confirm_for_caller_http_json ~state ~sw ~clock ~caller ~args =
  let actor = operator_actor_of_caller caller in
  let keeper_caller = Keeper_access.Caller caller in
  let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
  Operator_control.confirm_json ~actor ~keeper_caller ctx args
;;

let operator_confirm_http_json ?keeper_caller ~state ~sw ~clock ~authorized_actor request ~args =
  match explicit_operator_actor ~authorized_actor request with
  | Error _ as error -> error
  | Ok name ->
    let actor = Operator_control.Actor_name name in
    let keeper_caller =
      match keeper_caller with
      | Some c -> c
      | None -> legacy_operator_keeper_caller ()
    in
    let ctx = operator_control_for_actor ~keeper_caller ~state ~sw ~clock ~actor in
    Operator_control.confirm_json ~actor ~keeper_caller ctx args
;;

let operator_error_json message =
  Tool_args.error_assoc [ "message", `String message ]
;;

(* Cold-start bootstrap aggregator.

   Bundles the snapshot of multiple dashboard slices into a single JSON
   payload so the frontend does not fan out into N parallel HTTP calls
   under Executor_pool contention.  Each slice is computed sequentially
   because every SSOT helper already chooses inline-shared vs
   offloaded-readonly internally; parallel fan-out via [Eio.Fiber.all]
   is a milestone-2 follow-up only if measurement shows latency
   dominates.

   Per-slice exceptions are captured here rather than 500-ing the whole
   bootstrap.  The client payload deliberately uses the stable shape
   {"error":"slice_unavailable","slice":"<name>"} so a public-read
   client never sees raw [Printexc.to_string] output (path leakage,
   stack-derived strings).  The full exception text still goes to the
   server warn log for ops debugging.

   The full goals tree is intentionally omitted from this startup payload:
   [/api/v1/dashboard/goals] owns that heavier route-specific read.  The
   overview already gets the flat planning goals here, and planning/work
   routes call [refreshGoals] when they need the tree.

   Both the HTTP/1.1 router (server_routes_http_routes_dashboard) and
   the HTTP/2 gateway (server_h2_gateway) call this single SSOT so the
   payload shape, slice list, and error contract cannot drift between
   transports. *)
let dashboard_bootstrap_http_json
      ?(include_request_auth = true)
      ~(state : Mcp_server.server_state)
      ~sw
      ~(clock : _ Eio.Time.clock_ty Eio.Resource.t)
      (request : Httpun.Request.t)
  : Yojson.Safe.t
  =
  let slice name f =
    try name, f () with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Log.Server.warn
        "[dashboard-bootstrap] slice %s failed: %s"
        name
        (Printexc.to_string exn);
      name, `Assoc [ "error", `String "slice_unavailable"; "slice", `String name ]
  in
  let shell =
    slice "shell" (fun () ->
      let shell_request = if include_request_auth then Some request else None in
      dashboard_shell_http_json
        ?clock:state.Mcp_server.clock
        ?request:shell_request
        ~light:true
        (Mcp_server.workspace_config state))
  in
  let execution =
    slice "execution" (fun () -> dashboard_execution_http_json ~state ~sw ~clock request)
  in
  let planning =
    (* Share the standalone /api/v1/dashboard/planning cache (same key + ttl) so
       a page that loads bootstrap and the planning panel computes the planning
       slice once. Previously bootstrap called the compute path directly,
       bypassing Dashboard_cache and re-reading goals/backlog on every load.
       The entry is filled as a payload, as the route fills it: a JSON-only
       fill would leave the route's read to serialize it on the executor. *)
    slice "planning" (fun () ->
      (cached_planning_payload ~config:(Mcp_server.workspace_config state)).json)
  in
  let namespace_truth =
    slice "namespace_truth" (fun () ->
      (* Route through the snapshot selector instead of calling the
         compute path directly so the lock-free read takes effect for
         /api/v1/dashboard/bootstrap as well as /project-snapshot.  Without
         this wire, the "fallback runs ≤1× per process" claim in #16738 is
         false for bootstrap-driven loads. *)
      Server_dashboard_snapshot_select.select_project_snapshot_json
        ~state ~sw ~clock request)
  in
  `Assoc
    [ "served_at", `String (Masc_domain.now_iso ())
    ; "milestone", `Int 1
    ; shell
    ; execution
    ; planning
    ; namespace_truth
    ]
;;

let warm_dashboard_surfaces (state : Mcp_server.server_state) =
  let t0 = Time_compat.now () in
  let config = Mcp_server.workspace_config state in
  let base_path = config.Workspace.base_path in
  let warm_board () =
    try
      let t_start = Time_compat.now () in
      (* fire-and-forget: pre-warm board cache *)
      ignore (dashboard_board_payload ~reader:Masc_board_handlers.Board_access.Operator ~config ~limit:100 ~offset:0 ());
      Log.Dashboard.info "board surface pre-warmed (%.1fms)" ((Time_compat.now () -. t_start) *. 1000.0)
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Log.Dashboard.warn "board pre-warm failed: %s" (Printexc.to_string exn)
  in
  let warm_planning () =
    try
      let t_start = Time_compat.now () in
      (* fire-and-forget: pre-warm planning cache *)
      ignore (cached_planning_payload ~config);
      Log.Dashboard.info "planning surface pre-warmed (%.1fms)" ((Time_compat.now () -. t_start) *. 1000.0)
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Log.Dashboard.warn "planning pre-warm failed: %s" (Printexc.to_string exn)
  in
  let warm_config () =
    try
      let t_start = Time_compat.now () in
      (* fire-and-forget: pre-warm config cache *)
      ignore
        (Dashboard_cache.get_or_compute_payload
           ~preparation:Dashboard_cache.Http_encodings
           "config_introspect"
           ~ttl:Server_dashboard_http_core_cache.config_cache_ttl_s
           (Pool_work.cpu ~name:__FUNCTION__ Env_config_introspect.to_json));
      Log.Dashboard.info "config surface pre-warmed (%.1fms)" ((Time_compat.now () -. t_start) *. 1000.0)
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Log.Dashboard.warn "config pre-warm failed: %s" (Printexc.to_string exn)
  in
  let warm_keeper_memory_health () =
    try
      let t_start = Time_compat.now () in
      let cache_key = Server_dashboard_http_keeper_memory_health.fleet_cache_key ~base_path in
      (* fire-and-forget: pre-warm keeper-memory-health cache *)
      ignore
        (Dashboard_cache.get_or_compute_payload
           ~preparation:Dashboard_cache.Http_encodings
           cache_key
           ~ttl:Server_dashboard_http_core_cache.standard_cache_ttl_s (Pool_work.cpu ~name:__FUNCTION__ (fun () ->
             Server_dashboard_http_keeper_memory_health.keeper_memory_health_http_json ~base_path)));
      Log.Dashboard.info "keeper-memory-health surface pre-warmed (%.1fms)" ((Time_compat.now () -. t_start) *. 1000.0)
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Log.Dashboard.warn "keeper-memory-health pre-warm failed: %s" (Printexc.to_string exn)
  in
  let warm_task_history () =
    try
      let t_start = Time_compat.now () in
      (* fire-and-forget: pre-warm task history page and events indices on the
         background pool so the first operator task inspection does not run a
         cold multi-hundred-MB journal scan on the 2-domain HTTP read pool. *)
      let history_result =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let result =
            Task.History_page.read ~config ~task_id:"__prewarm__" ~max_events:1 ()
          in
          ignore (Task.Tool.task_history_events_json config ~task_id:"__prewarm__" ~limit:1);
          result)
      in
      match history_result with
      | Ok _ ->
        Log.Dashboard.info "task-history surface pre-warmed (%.1fms)"
          ((Time_compat.now () -. t_start) *. 1000.0)
      | Error error ->
        let detail =
          match error with
          | Task.History_page.Invalid_request -> "invalid history request"
          | Invalid_cursor -> "invalid history cursor"
          | Source_changed -> "history source changed during pre-warm"
          | Invalid_event {file; offset} ->
            Printf.sprintf "invalid history event file=%S offset=%d" file offset
          | Invalid_layout {entry} ->
            Printf.sprintf "invalid history layout entry=%S" entry
          | Source_unavailable -> "history source unavailable"
        in
        Log.Dashboard.warn "task-history pre-warm failed: %s" detail
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn -> Log.Dashboard.warn "task-history pre-warm failed: %s" (Printexc.to_string exn)
  in
  Eio.Fiber.all
    [ (fun () -> warm_shell_cache state)
    ; warm_board
    ; warm_planning
    ; warm_config
    ; warm_keeper_memory_health
    ; warm_task_history
    ];
  Log.Dashboard.info "primary dashboard surface pre-warm attempts completed in parallel (%.1fms total)"
    ((Time_compat.now () -. t0) *. 1000.0)
;;
