(* Dashboard_http_keeper_snapshot — per-keeper snapshot and config rendering.
   Extracted from dashboard_http_keeper.ml during godfile decomposition.
   Contains: full config JSON rendering and K2 feed delegations. *)

open Dashboard_http_keeper_types
open Keeper_status_bridge

let remote_ssh_endpoints_json ~base_path =
  match Keeper_sandbox_ssh.configured_endpoints ~base_path with
  | Error detail ->
    `Assoc [ "state", `String "unavailable"; "detail", `String detail ]
  | Ok endpoints ->
    let endpoint_json (endpoint : Exec_ssh_endpoint.t) =
      `Assoc
        [ "name", `String endpoint.name
        ; "host", `String endpoint.host
        ; "user", `String endpoint.user
        ; "port", `Int endpoint.port
        ; "remote_root", `String endpoint.remote_root
        ; "observation",
          Keeper_sandbox_ssh.openssh_configuration ~base_path ~endpoint ()
          |> Keeper_sandbox_remote.report_openssh
               ~scope:Keeper_sandbox_remote.Endpoint_dispatch ~base_path
          |> Keeper_tool_lane_status.json_of_report
        ]
    in
    `Assoc
      [ "state", `String "available"
      ; "endpoints", `List (List.map endpoint_json endpoints)
      ]

let keeper_config_field_presence_json config_json =
  let rec collect prefix json acc =
    match json with
    | `Assoc fields ->
      List.fold_left
        (fun acc (key, value) ->
          let path = if prefix = "" then key else prefix ^ "." ^ key in
          collect path value (path :: acc))
        acc
        fields
    | _ -> acc
  in
  let present_paths =
    collect "" config_json [] |> List.sort_uniq String.compare
  in
  `Assoc
    [ ("schema", `String "keeper.config.field_presence.v1")
    ; ("producer", `String "dashboard_http_keeper_snapshot")
    ; ("present_paths", Json_util.json_string_list present_paths)
    ]
;;

let with_keeper_config_field_presence = function
  | `Assoc fields as config_json ->
    `Assoc
      (fields @ [ ("field_presence", keeper_config_field_presence_json config_json) ])
  | other -> other
;;

let keeper_config_revision_json = function
  | Ok revision -> Keeper_turn_up_config_persistence.config_revision_to_yojson revision
  | Error detail ->
    `Assoc
      [ "state", `String "unavailable"
      ; "detail", `String detail
      ]
;;

(* Why the config preview has no prompt text. A turn in either state is
   refused rather than built without its material (#38354, #39401), so
   there is no text to preview, only the typed reason. *)
type system_prompt_preview_error =
  | Constitution_unreadable of { path : string; detail : string }
  | Workspace_unavailable of string
  | Prompt_unrenderable of string

(* Ledger lines the prompt left out. A turn renders only the lines that
   decode and whose subject the roster holds, and goes on without the rest,
   so the preview is where an operator sees which line is missing and why:
   [rejected_lines] did not decode, [isolated_lines] decoded but name a
   subject outside the roster and withhold the article ids they touch.
   Read separately from the prompt build: an unreadable
   answer here is this read's, not the prompt's. *)
let constitution_ledger_json = function
  | Ok (ledger : World_constitution_store.diagnostics) ->
    `Assoc
      [ "state", `String "read"
      ; ( "rejected_lines"
        , `List
            (List.map
               (fun (line : World_constitution_store.rejected_line) ->
                 `Assoc
                   [ "line", `Int line.World_constitution_store.line_number
                   ; ( "line_end"
                     , `String
                         (World_constitution_store.line_end_to_string
                            line.World_constitution_store.line_end) )
                   ; "detail", `String line.World_constitution_store.detail
                   ])
               ledger.World_constitution_store.rejected) )
      ; ( "isolated_lines"
        , `List
            (List.map
               (fun (line : World_constitution_store.isolated_line) ->
                 `Assoc
                   [ "line", `Int line.World_constitution_store.line_number
                   ; "subject", `String line.World_constitution_store.subject
                   ; ( "article_ids"
                     , `List
                         (List.map
                            (fun id ->
                              `String (World_constitution_types.Article_id.to_string id))
                            line.World_constitution_store.article_ids) )
                   ])
               ledger.World_constitution_store.isolated) )
      ]
  | Error (World_constitution_store.Unreadable { path; detail }) ->
    `Assoc
      [ "state", `String "unreadable"
      ; "path", `String path
      ; "detail", `String detail
      ]
;;

(* The system prompt a turn would send, as one closed union on the wire.
   [assembled] matches what a turn actually sends: the base prompt with
   the observation frame riding the per-turn dynamic context. *)
let system_prompt_json ~world_state ~constitution_ledger
    : (string, system_prompt_preview_error) result -> Yojson.Safe.t = function
  | Ok effective ->
    `Assoc
      [ "state", `String "available"
      ; "effective", `String effective
      ; "assembled", `String (effective ^ "\n\n" ^ world_state)
      ; "constitution_ledger", constitution_ledger_json (Lazy.force constitution_ledger)
      ]
  | Error (Constitution_unreadable { path; detail }) ->
    `Assoc
      [ "state", `String "unavailable"
      ; "reason", `String "constitution_unreadable"
      ; "path", `String path
      ; "detail", `String detail
      ]
  | Error (Workspace_unavailable detail) ->
    `Assoc [ "state", `String "unavailable"
           ; "reason", `String "workspace_unavailable"; "detail", `String detail ]
  | Error (Prompt_unrenderable detail) ->
    `Assoc
      [ "state", `String "unavailable"
      ; "reason", `String "prompt_unrenderable"
      ; "detail", `String detail
      ]
;;

(** Build a structured config JSON for a single keeper, grouped by category.
    Returns (http_status, json). *)
let keeper_config_json_once ~config_revision (config : Workspace.config) (name : string)
    : [ `OK | `Not_found ] * Yojson.Safe.t =
  match Keeper_meta_store.read_meta config name with
  | Error msg ->
      (`Not_found, `Assoc [ ("error", `String msg) ])
  | Ok None ->
      (`Not_found,
       `Assoc [ ("error", `String (Printf.sprintf "keeper %S not found" name)) ])
  | Ok (Some (m : Keeper_meta_contract.keeper_meta)) ->
      let raw_meta = m in
      (* bootstrap_runtime is called at server startup — skip here to
         avoid blocking the HTTP handler with Eio.Mutex + file I/O (#3335). *)
      let effective_meta =
        match
          Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
            ~base_path:config.base_path
            m.name
        with
        | Ok defaults ->
          (match Keeper_meta_contract.effective_meta_of_profile_defaults defaults m with
           | Ok meta -> Ok (defaults, meta)
           | Error detail ->
             let keeper_path =
               Option.value
                 ~default:(Keeper_types_profile.keeper_meta_path config m.name)
                 defaults.manifest_path
             in
             Error
               { Keeper_types_profile.keeper_name = m.name
               ; keeper_path
               ; failing_path = keeper_path
               ; kind = Keeper_types_profile.Profile_error
               ; detail
               })
        | Error error ->
          Error
            (Keeper_types_profile.keeper_toml_config_error_of_load_error
               ~keeper_name:m.name
               error)
      in
      (match effective_meta with
       | Error config_error ->
         let body =
           `Assoc
             [ "name", `String raw_meta.name
             ; "config_revision", keeper_config_revision_json config_revision
             ; "effective_config", `Null
             ; ( "config_error"
               , Keeper_types_profile.keeper_toml_config_error_to_json
                   config_error )
             ; "sources", source_provenance_json config raw_meta
             ]
         in
         `OK, with_keeper_config_field_presence body
       | Ok (defaults, m) ->
      let workspace = workspace_surface_json m in
      let runtime_trust =
        Keeper_runtime_trust_snapshot.snapshot_json ~config ~meta:m
      in
      let effective_system_prompt =
        (* Prompt rendering raises [Invalid_argument] when a slot is missing
           or fails to render; the config preview renders that as an
           unavailable prompt instead of aborting the request (#39401). *)
        try
          Keeper_run_context.build_base_system_prompt
            ~config
            ~profile_defaults:defaults
            ~meta:m
          |> Result.map snd
          |> Result.map_error
               (function
                | Keeper_run_context.Constitution_unreadable
                    (World_constitution_store.Unreadable { path; detail }) ->
                  Constitution_unreadable { path; detail }
                | Keeper_run_context.Workspace_unavailable detail -> Workspace_unavailable detail)
        with Invalid_argument detail -> Error (Prompt_unrenderable detail)
      in
      (* Preview the unified prompt shape a keeper turn uses.
         We build the observation from the current workspace state so the
         effective per-turn system side (identity + "Current World State"
         dynamic context) and the persisted user message match current state.
         No turn fired, so the typed preview entrypoint omits scheduler wake
         reasons instead of fabricating a cycle decision.

         Board events are collected WITHOUT advancing the keeper's board
         cursor: passing [~pending_board_events:None] would route through
         [collect_board_events ~advance_cursor:true], so merely opening a
         keeper's detail page would consume the live cursor and the next
         real turn would miss those events. Only a turn owns cursor
         advancement. *)
      let world_state_preview, unified_user_message_preview =
        let observation =
          let pending_board_events, _new_count, _mention_count =
            Keeper_world_observation
            .collect_board_events_without_advancing_cursor
              ~base_path:config.base_path
              ~meta:m
          in
          Keeper_world_observation.observe
            ~pending_board_events:(Some pending_board_events) ~config ~meta:m
        in
        let parts =
          let current_task =
            Keeper_world_observation_inputs.read_current_task ~config ~meta:m
          in
          let active_goal_summaries =
            Keeper_unified_prompt.active_goal_summaries ~config ~keeper_name:m.name
          in
          (* The preview must advertise the same per-task Skill surfaces the
             real turn computes; omitting them renders every Task Skill as
             unavailable, the exact false signal the comment below promises
             not to send. Same resolve + same projection as the turn — a
             resolution failure previews as no surfaces, which is also what
             the failing turn would advertise. *)
          let task_skill_surfaces =
            let skill_snapshot =
              Keeper_agent_run.capture_skill_snapshot
                ~base_path:config.base_path
            in
            match
              Keeper_task_skill_turn.resolve_live_observations
                ~config ~keeper_name:m.name
                ~snapshot:skill_snapshot ~current_task
                ~held_task_skills:observation.held_task_skills
            with
            | Error _ -> []
            | Ok selection ->
              Keeper_task_skill_turn.exact_task_surfaces
                ~snapshot:skill_snapshot ~tool_deny:defaults.tool_deny
                ~sandbox_profile:m.sandbox_profile
                ~skill_names:defaults.skill_names
                ~selection ~current_task
                ~held_task_skills:observation.held_task_skills
          in
          let workspace_memory = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Workspace_memory_ledger.observe ~base_path:config.base_path) in
          let wiki_contents = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Keeper_wiki_contents.observe ~base_path:config.base_path) in
          let recent_work = Keeper_recent_work.collect ~config ~meta:m
            |> Keeper_recent_work.preview ~base_path:config.base_path in
          Keeper_unified_prompt.build_prompt_preview ~current_task ~active_goal_summaries
            ~task_skill_surfaces ~workspace_memory ~wiki_contents ~recent_work
            ~observation ()
        in
        ( parts.Keeper_unified_prompt.world_state,
          parts.Keeper_unified_prompt.user_message )
      in
      let prompt =
        `Assoc [
          ( "instructions",
            `String
              (Keeper_unified_prompt.effective_instructions
                 ~meta:m
                 ~profile_defaults:defaults
                 ()) );
          ( "system_prompt_blocks",
            `Assoc
              [
                ("system", prompt_block_json Prompt_names.keeper);
              ] );
          ( "system_prompt",
            system_prompt_json ~world_state:world_state_preview
              ~constitution_ledger:
                (lazy
                  (Result.bind (Keeper_constitution_roster.read ~config)
                     (fun resolve_subject ->
                       World_constitution_store.load_diagnostics ~base_path:config.base_path
                         ~resolve_subject)))
              effective_system_prompt );
          ("unified_user_message_preview", `String unified_user_message_preview);
        ]
      in
      let runtime_id = Keeper_meta_contract.runtime_id_of_meta m in
      (* An assignment names a declared [runtime.lanes.<id>] lane or
         a runtime, and [Runtime.resolve_assignment] tries the lanes first.
         They are two different things to pick, so they travel as two lists:
         a route that is a declared lane is never carried as a runtime. *)
      let lane_options = List.map Runtime_lane.id (Runtime.lanes ()) in
      let runtime_options =
        let catalog =
          Runtime.get_runtime_ids ()
          |> List.map String.trim
          |> List.filter (fun id -> id <> "")
        in
        let with_current =
          if List.mem runtime_id catalog || List.mem runtime_id lane_options
          then catalog
          else runtime_id :: catalog
        in
        List.sort_uniq String.compare with_current
      in
      (* Result-returning resolver: on [Error] the
         canonical field surfaces as JSON [null] (parse-don't-validate
         honest signal) instead of the silent [Keeper_turn] rewrite the
         legacy live runtime-id facade would produce. *)
      let selected_runtime_canonical_json =
        match live_keeper_runtime_id_result runtime_id with
        | Ok runtime ->
          `String (runtime)
        | Error (`Unresolved _) -> `Null
      in
      let execution =
        `Assoc [
          ("selected_runtime_id", `String runtime_id);
          ( "selected_runtime_canonical",
            selected_runtime_canonical_json );
          ( "runtime_options",
            `List (List.map (fun id -> `String id) runtime_options) );
          ( "lane_options",
            `List (List.map (fun id -> `String id) lane_options) );
          ("models", `List []);
          ("active_model", `Null);
          ("active_model_label", `Null);
          ("verify", `Bool false);
        ]
      in
      let approval_mode =
        Keeper_tool_approval_mode.resolve
          (Keeper_tool_approval_mode.shared ())
          ~keeper_name:m.name
      in
      let tools =
        `Assoc
          [ ( "native"
            , match defaults.native_tool_posture with
              | None -> `Null
              | Some posture ->
                `String (Runtime_native_tools.to_string posture) )
          ; ( "approval_mode"
            , `String (Keeper_tool_approval_mode.mode_to_string approval_mode) )
          ; ( "full_native_admission"
            , match approval_mode with
              | Keeper_tool_approval_mode.Yolo ->
                `Assoc [ "status", `String "allowed" ]
              | Keeper_tool_approval_mode.Auto ->
                `Assoc
                  [ "status", `String "rejected"
                  ; "reason", `String "approval_mode_requires_yolo"
                  ] )
          ]
      in
      let skills =
        `Assoc
          [ ( "names"
            , match defaults.skill_names with
              | None -> `Null
              | Some names -> Json_util.json_string_list names )
          ]
      in
      let last_delta =
        Option.bind
          m.runtime.last_usage_resolution
          (fun resolution -> resolution.Keeper_usage_resolution.delta)
      in
      let delta_int field =
        Option.fold ~none:`Null ~some:(fun usage -> `Int (field usage)) last_delta
      in
      let delta_rate field =
        match last_delta with
        | Some usage ->
          tokens_per_sec_json
            ~tokens:(field usage)
            ~latency_ms:m.runtime.usage.last_latency_ms
        | None -> `Null
      in
      let usage = m.runtime.usage in
      let token_totals cost_usd =
        `Assoc [ "input_tokens", `Int usage.total_input_tokens
               ; "output_tokens", `Int usage.total_output_tokens
               ; "cost_usd", cost_usd ]
      in
      let accounted_usage =
        match Keeper_cost_coverage.knowledge usage.total_cost_usd with
        | Fully_priced -> token_totals (`Float usage.total_cost_usd.known_cost_usd)
        | No_reported_prices | Partly_priced -> token_totals `Null
        | No_observations | Unresolved -> `Null
      in
      let metrics =
        `Assoc [
          ("total_turns", `Int m.runtime.usage.total_turns);
          ("accounted_usage", accounted_usage);
          ("total_input_tokens", `Int m.runtime.usage.total_input_tokens);
          ("total_output_tokens", `Int m.runtime.usage.total_output_tokens);
          ("total_tokens", `Int m.runtime.usage.total_tokens);
          ("total_cost_usd", Keeper_cost_coverage.to_json m.runtime.usage.total_cost_usd);
          ("last_model_used", `Null);
          ("last_input_tokens", delta_int (fun usage -> usage.Keeper_usage_resolution.input_tokens));
          ("last_output_tokens", delta_int (fun usage -> usage.Keeper_usage_resolution.output_tokens));
          ( "last_total_tokens"
          , delta_int (fun usage -> usage.input_tokens + usage.output_tokens) );
          ( "last_usage_resolution"
          , Option.fold
              ~none:`Null
              ~some:Keeper_usage_resolution.to_json
              m.runtime.last_usage_resolution );
          ("last_latency_ms", last_latency_ms_json m.runtime.usage.last_latency_ms);
          ( "last_total_tokens_per_sec"
          , delta_rate (fun usage -> usage.input_tokens + usage.output_tokens) );
          ( "last_output_tokens_per_sec"
          , delta_rate (fun usage -> usage.output_tokens) );
          ( "last_usage_reported_at"
          , Json_util.float_opt_to_json m.runtime.usage.last_usage_reported_at );
        ]
      in
      let current_phase =
        Keeper_registry.get_phase ~base_path:config.base_path m.name
      in
      let pipeline_stage =
        match current_phase with
        | Some phase -> Keeper_status_runtime.pipeline_stage_of_phase phase
        | None -> "offline"
      in
      let lifecycle_phase =
        Option.map Keeper_state_machine.phase_to_string current_phase
      in
      let pipeline_stage_detail =
        match current_phase with
        | Some phase -> Keeper_status_runtime.pipeline_stage_detail_of_phase phase
        | None -> "registry_absent"
      in
      let state_diagram =
        Keeper_state_machine_mermaid.phase_to_mermaid
          ~current:(Option.value ~default:Keeper_state_machine.Offline current_phase)
      in
      let keeper_last_error =
        match Keeper_registry.get ~base_path:config.base_path m.name with
        | Some entry -> entry.last_error
        | None -> None
      in
      let body =
       `Assoc [
         ("name", `String m.name);
         ("config_revision", keeper_config_revision_json config_revision);
         ("activation_mode", Keeper_activation_mode.to_yojson m.activation_mode);
         ("max_context_override", Json_util.int_opt_to_json m.max_context_override);
         ( "sandbox_profile"
         , `String
             (Keeper_types_profile_sandbox.sandbox_profile_to_string
                m.sandbox_profile) );
         ("sandbox_image", Json_util.string_opt_to_json m.sandbox_image);
         ( "network_mode"
         , `String
             (Keeper_types_profile_sandbox.network_mode_to_string
                m.network_mode) );
         (* Not on [keeper_meta]: the endpoint name lives in the profile
            defaults, so it is read from [defaults] rather than [m]. The
            dashboard needs it to initialise the remote_ssh row and to tell an
            edit from a clear. *)
         ( "remote_endpoint"
         , Json_util.string_opt_to_json
             defaults.Keeper_types_profile.remote_endpoint );
         (* Same: [group] is a profile-defaults value, never on [keeper_meta]. *)
         ("group", Json_util.string_opt_to_json defaults.Keeper_types_profile.group);
         ( "remote_ssh_endpoints"
         , remote_ssh_endpoints_json ~base_path:config.base_path );
         ("keeper_last_error", Json_util.string_opt_to_json keeper_last_error);
         ( "sandbox_roots"
         , `List
             (List.map
                (fun s -> `String s)
                (Keeper_alerting_path.sandbox_roots ~meta:m)) );
         ("pipeline_stage", `String pipeline_stage);
         ("lifecycle_phase", Json_util.string_opt_to_json lifecycle_phase);
         ("pipeline_stage_detail", `String pipeline_stage_detail);
	         ("state_diagram", `String state_diagram);
         ( "config_error",
           `Null );
         ("prompt", prompt);
         ("execution", execution);
         ("tools", tools);
         ("skills", skills);
         ("hooks", Keeper_hooks_agent_core.hook_introspection_json ());
         ("runtime", runtime_surface_json config m);
         ("runtime_trust", runtime_trust);
         ("workspace", workspace);
         ("sources", source_provenance_json config raw_meta);
         ("metrics", metrics);
       ]
      in
      (`OK, with_keeper_config_field_presence body))

let keeper_config_json (config : Workspace.config) (name : string)
    : [ `OK | `Not_found ] * Yojson.Safe.t =
  match
    Keeper_turn_up_config_persistence.with_current_config_revision
      ~config
      ~keeper_name:name
      (fun revision ->
        keeper_config_json_once ~config_revision:(Ok revision) config name)
  with
  | Ok { value = status, `Assoc fields; warnings } ->
    ( status
    , `Assoc
        (( "config_transaction_warnings"
         , `List
             (List.map
                Keeper_turn_up_config_persistence.warning_to_yojson
                warnings) )
         :: fields) )
  | Ok { value; warnings = _ } -> value
  | Error detail ->
    keeper_config_json_once ~config_revision:(Error detail) config name
;;

(** Per-keeper cost/latency aggregates for the O4 cost dashboard.

    Reads each keeper's metrics JSONL, extracts cost_usd / latency_ms /
    token fields, and returns per-keeper totals plus p50/p95 latency
    percentiles and a redacted runtime cost breakdown.

    This closes the Phase-2 gap between runtime metrics (already in
    /api/v1/models/metrics) and per-agent spend (required by preview). *)
let keeper_cost_aggregates_json =
  Dashboard_http_keeper_feeds.keeper_cost_aggregates_json
;;

(** Read per-keeper [.decisions.jsonl] files and return a unified,
    time-sorted stream of recent events (turn telemetry, tool_exec,
    memory_search, etc.).  Each event is normalized to a flat record so
    the dashboard can render a single chronology without knowing the
    original schema variants. *)
let keeper_decisions_json = Dashboard_http_keeper_feeds.keeper_decisions_json
;;
