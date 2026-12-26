open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let dashboard_keepers_path =
  Keepers_roster_graphql_query.get_path ~fresh:(Some true) ~name:None

let dashboard_keeper_row_path ~keeper =
  Keepers_roster_graphql_query.get_path ~fresh:(Some true) ~name:(Some keeper)

type activation_mode =
  | Activation_manual
  | Activation_on_demand
  | Activation_autonomous

type keeper_health =
  | Keeper_healthy
  | Keeper_working
  | Keeper_idle
  | Keeper_degraded
  | Keeper_recovering
  | Keeper_failing
  | Keeper_paused
  | Keeper_offline
  | Keeper_booting

type context_unavailable_reason =
  | Context_measurement_missing
  | Context_record_undecodable
  | Context_record_read_failed
  | Context_record_without_usage
  | Context_trace_mismatch
  | Context_cumulative_usage
  | Context_turn_total_usage
  | Context_usage_scope_unavailable
  | Context_tokens_exceed_window
  | Context_input_estimate
  | Context_input_provenance_unavailable

type context_reading =
  | Context_measured of {
      ratio : float option;
      tokens : int;
      window : int option;
      absolute_turn : int option;
      measured_at_unix : float option;
    }
  | Context_not_measured of {
      reason : context_unavailable_reason;
      estimated_ratio : float option;
    }

type keeper_runtime =
  | Runs_on of string
  | Runtime_unassigned
  | Runtime_not_loaded

type keeper_summary = {
  name : string;
  group : string option;
  company : string;
  health : keeper_health;
  paused : bool;
  keepalive_running : bool;
  activation_mode : activation_mode;
  runtime : keeper_runtime;
  model_id : string option;
  current_task_id : string option;
  context : context_reading Observed.t;
  total_turns : int Observed.t;
  last_turn_at_unix : float option;
  active_turn : Wire_keeper_turns.active_turn option;
}

let keeper_runtime_id keeper =
  match keeper.runtime with
  | Runs_on runtime_id -> Some runtime_id
  | Runtime_unassigned | Runtime_not_loaded -> None

type unreadable_keeper = {
  name : string;
  reason : string;
}

type preparation_requirement =
  | Runtime_check_required
  | Sandbox_check_required
  | Declaration_invalid

type declared_keeper = {
  name : string;
  requirements : preparation_requirement list;
  boot_refusal : string option;
}

type keepers_roster = {
  keepers : keeper_summary list;
  unreadable : unreadable_keeper list;
  declared : declared_keeper list;
}

type keeper_sandbox_profile =
  | Profile_microvm
  | Profile_remote_ssh
  | Profile_docker
  | Profile_other of string

let sandbox_profile_label = function
  | Profile_microvm -> "microvm"
  | Profile_remote_ssh -> "remote_ssh"
  | Profile_docker -> "docker"
  | Profile_other label -> label

type candle_supply = {
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
}

type candle_observation =
  | Candle_off
  | Candle_disabled of { reason : string }
  | Candle_ready of candle_supply

type keeper_roster_extras = {
  sandbox_profiles : (string * keeper_sandbox_profile) list;
  candle_balances_milli : (string * int) list;
  candle_summary : candle_observation option;
  turn_pulses : (string * Wire_turn_pulse.turn_pulse) list;
  diagnostics : (string * Wire_keeper_diagnostics.keeper_diagnostics) list;
  roster_total : int option;
  roster_truncated : bool;
}

type keeper_row_extras = {
  sandbox_profile : keeper_sandbox_profile option;
  balance_milli : int option;
  pulse : Wire_turn_pulse.turn_pulse option;
  diagnostics : Wire_keeper_diagnostics.keeper_diagnostics option;
}

type named_roster_row =
  | Listed of keeper_summary * keeper_row_extras
  | Unreadable of unreadable_keeper
  | Declared_only of declared_keeper
  | Not_listed

let keeper_health_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "healthy" | "ok" | "active" | "running" -> Some Keeper_healthy
  | "working" | "in_turn" | "busy" -> Some Keeper_working
  | "idle" | "ready" | "standby" -> Some Keeper_idle
  | "degraded" | "warning" -> Some Keeper_degraded
  | "recovering" -> Some Keeper_recovering
  | "failing" | "failed" | "error" | "unhealthy" | "crashed" ->
      Some Keeper_failing
  | "paused" -> Some Keeper_paused
  | "offline" | "stopped" | "inactive" | "down" -> Some Keeper_offline
  | "booting" | "starting" -> Some Keeper_booting
  | _ -> None

let activation_mode_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "manual" -> Some Activation_manual
  | "on_demand" -> Some Activation_on_demand
  | "autonomous" -> Some Activation_autonomous
  | _ -> None

let classify_company_single ~group _name =
  match group with
  | Some g when not (String.equal (String.trim g) "") -> Some (String.trim g)
  | Some _ | None -> None

let context_unavailable_reason_of_string = function
  | "context_measurement_missing" -> Some Context_measurement_missing
  | "turn_record_undecodable" -> Some Context_record_undecodable
  | "turn_record_read_failed" -> Some Context_record_read_failed
  | "turn_record_without_usage" -> Some Context_record_without_usage
  | "turn_record_trace_mismatch" -> Some Context_trace_mismatch
  | "conversation_cumulative_usage" -> Some Context_cumulative_usage
  | "turn_total_usage" -> Some Context_turn_total_usage
  | "usage_scope_unavailable" -> Some Context_usage_scope_unavailable
  | "context_tokens_exceed_window" -> Some Context_tokens_exceed_window
  | "context_input_estimate" -> Some Context_input_estimate
  | "input_provenance_unavailable" -> Some Context_input_provenance_unavailable
  | _ -> None

let decode_gql_optional_finite_float ~field = function
  | None -> Ok None
  | Some f ->
      let* v = gql_require_finite_float ~field f in
      Ok (Some v)

let decode_gql_context_reading ~observed_at
    (ctx : Keepers_roster_graphql_t.keeper_context_observation) =
  match ctx.provenance with
  | Keepers_roster_graphql_t.Provenance_measured ->
      let* tokens =
        match ctx.context_tokens with
        | Some n -> Ok n
        | None -> Error "measured context requires contextTokens"
      in
      let* ratio =
        decode_gql_optional_finite_float ~field:"contextRatio" ctx.context_ratio
      in
      let* measured_at_unix =
        match Option.bind ctx.observed_at gql_nonblank_opt with
        | None -> Ok None
        | Some ts_raw ->
            let* ts = parse_rfc3339_unix ts_raw in
            Ok (Some ts)
      in
      Ok
        (Observed.known ~observed_at
           (Context_measured
              {
                ratio;
                tokens;
                window = ctx.context_max;
                absolute_turn = ctx.absolute_turn;
                measured_at_unix;
              }))
  | Keepers_roster_graphql_t.Provenance_estimated
  | Keepers_roster_graphql_t.Provenance_unavailable ->
      let* reason =
        match
          Option.bind ctx.metrics_unavailable_reason (fun s ->
              context_unavailable_reason_of_string (String.trim s))
        with
        | Some r -> Ok r
        | None ->
            Error
              "estimated/unavailable context requires a known metricsUnavailableReason"
      in
      let* estimated_ratio =
        decode_gql_optional_finite_float ~field:"estimatedContextRatio"
          ctx.estimated_context_ratio
      in
      Ok
        (Observed.known ~observed_at
           (Context_not_measured { reason; estimated_ratio }))

let keeper_runtime_of_gql (row : Keepers_roster_graphql_t.keeper_roster_ready) =
  match
    ( Option.bind row.runtime_id gql_nonblank_opt
    , row.runtime_path_rest.path_rest_status )
  with
  | Some runtime_id, _ -> Runs_on runtime_id
  | None, Keepers_roster_graphql_t.Path_rest_not_loaded -> Runtime_not_loaded
  | None, Keepers_roster_graphql_t.(
      Path_rest_serving | Path_rest_resting | Path_rest_unassigned) ->
      Runtime_unassigned

let decode_gql_keeper_summary ~observed_at ~name
    (row : Keepers_roster_graphql_t.keeper_roster_ready) =
  let group = Option.bind row.group gql_nonblank_opt in
  let* base_health =
    match keeper_health_of_string row.health with
    | Some h -> Ok h
    | None -> Error (Printf.sprintf "unknown health value %S" row.health)
  in
  (* A fault the Keeper's next attempt clears is its provider's, said where
     the provider is shown, so the fleet reads such a Keeper as recovering
     rather than failing. *)
  let health =
    match (base_health, row.attention.attention_state) with
    | Keeper_failing, Keepers_roster_graphql_t.Attention_retrying ->
        Keeper_recovering
    | ( ( Keeper_healthy | Keeper_working | Keeper_idle | Keeper_degraded
        | Keeper_recovering | Keeper_failing | Keeper_paused | Keeper_offline
        | Keeper_booting ),
        Keepers_roster_graphql_t.(
          Attention_clear | Attention_retrying | Attention_blocked) ) ->
        base_health
  in
  let* activation_mode =
    match activation_mode_of_string row.activation_mode with
    | Some m -> Ok m
    | None ->
        Error
          (Printf.sprintf "unknown activationMode value %S" row.activation_mode)
  in
  let* context = decode_gql_context_reading ~observed_at row.context in
  let obs_opt = Wire_keeper_diagnostics.parse_lane_observation_opt row.runtime_lane_observation_json in
  let total_turns = Wire_keeper_diagnostics.decode_lane_turn_count_from_obs ~observed_at obs_opt in
  (* Validate recentTurns strictly so a malformed pulse fails roster decode;
     actual 24h sparklines and sums are projected from [turn_pulses] against
     current wall time at render/selector time (Issue #54536). *)
  let* _pulse = Wire_turn_pulse.decode_gql_turn_pulse row.recent_turns in
  let company =
    match classify_company_single ~group name with
    | Some c -> c
    | None -> "Other"
  in
  Ok
    {
      name;
      group;
      company;
      health;
      paused = row.paused;
      keepalive_running = row.keepalive_running;
      activation_mode;
      runtime = keeper_runtime_of_gql row;
      model_id = None;
      current_task_id = None;
      context;
      total_turns;
      last_turn_at_unix = None;
      active_turn = None;
    }

type roster_row =
  | Roster_keeper of keeper_summary
  | Roster_unreadable of unreadable_keeper
  | Roster_declared of declared_keeper

let preparation_requirement_of_gql = function
  | Keepers_roster_graphql_t.Req_runtime_check -> Runtime_check_required
  | Keepers_roster_graphql_t.Req_sandbox_check -> Sandbox_check_required
  | Keepers_roster_graphql_t.Req_declaration_invalid -> Declaration_invalid

let decode_gql_roster_member ~observed_at
    (member : Keepers_roster_graphql_t.keeper_roster_member) =
  let* name = gql_require_nonblank ~field:"name" member.member_name in
  match member.observation with
  | Keepers_roster_graphql_t.KeeperRosterDeclared d ->
      let requirements =
        List.map preparation_requirement_of_gql d.preparation_requirements
      in
      Ok
        (Roster_declared
           {
             name;
             requirements;
             boot_refusal = Option.bind d.declared_boot_refusal gql_nonblank_opt;
           })
  | Keepers_roster_graphql_t.KeeperRosterUnreadable u ->
      Ok
        (Roster_unreadable
           { name; reason = u.effective_meta_error.error_message })
  | Keepers_roster_graphql_t.KeeperRosterReady r ->
      let* summary = decode_gql_keeper_summary ~observed_at ~name r in
      Ok (Roster_keeper summary)

let decode_keepers_roster_root json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  try
    Ok
      (Keepers_roster_graphql_j.query_root_of_string
         (Yojson.Safe.to_string data))
  with
  | Atdgen_runtime.Oj_run.Error msg ->
      Error ("keepers GraphQL decode failed: " ^ msg)
  | Yojson.Json_error msg ->
      Error ("keepers GraphQL JSON error: " ^ msg)

let roster_of_page ~observed_at (page : Keepers_roster_graphql_t.keeper_roster_page) =
  let* rows =
    decode_list "members" (decode_gql_roster_member ~observed_at) page.members
  in
  let keepers =
    List.filter_map
      (function
        | Roster_keeper k -> Some k
        | Roster_unreadable _ | Roster_declared _ -> None)
      rows
  in
  let unreadable =
    List.filter_map
      (function
        | Roster_unreadable u -> Some u
        | Roster_keeper _ | Roster_declared _ -> None)
      rows
  in
  let declared =
    List.filter_map
      (function
        | Roster_declared d -> Some d
        | Roster_keeper _ | Roster_unreadable _ -> None)
      rows
  in
  Ok ({ keepers; unreadable; declared } : keepers_roster)

let decode_keepers_roster ~observed_at json =
  let* root = decode_keepers_roster_root json in
  roster_of_page ~observed_at root.keepers

let sandbox_profile_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "microvm" -> Profile_microvm
  | "remote_ssh" | "ssh" -> Profile_remote_ssh
  | "docker" -> Profile_docker
  | other -> Profile_other other

let decode_gql_candle_observation_opt
    (candle : Keepers_roster_graphql_t.keeper_candle_observation option) =
  match candle with
  | None -> Ok None
  | Some (Keepers_roster_graphql_t.KeeperCandleOff _) -> Ok (Some Candle_off)
  | Some (Keepers_roster_graphql_t.KeeperCandleDisabled { disabled_reason; _ }) ->
      Ok (Some (Candle_disabled { reason = disabled_reason }))
  | Some
      (Keepers_roster_graphql_t.KeeperCandleReady
         { issued_milli; burned_milli; circulating_milli; _ }) ->
      let* issued_milli =
        gql_require_nonblank ~field:"issuedMilli" issued_milli
      in
      let* burned_milli =
        gql_require_nonblank ~field:"burnedMilli" burned_milli
      in
      let* circulating_milli =
        gql_require_nonblank ~field:"circulatingMilli" circulating_milli
      in
      Ok
        (Some
           (Candle_ready { issued_milli; burned_milli; circulating_milli }))

let parse_candle_balance_milli_opt raw_opt =
  Option.bind raw_opt (fun s -> int_of_string_opt (String.trim s))

let roster_extras_of_page (page : Keepers_roster_graphql_t.keeper_roster_page) =
  let* candle_summary = decode_gql_candle_observation_opt page.candle in
  let profiles = ref [] in
  let balances = ref [] in
  let pulses = ref [] in
  let diagnostics = ref [] in
  let add_balance name milli =
    Option.iter
      (fun b -> balances := (name, b) :: !balances)
      (parse_candle_balance_milli_opt milli)
  in
  let add_profile name profile =
    Option.iter
      (fun p -> profiles := (name, sandbox_profile_of_string p) :: !profiles)
      (gql_nonblank_opt profile)
  in
  let add name = function
    | Keepers_roster_graphql_t.KeeperRosterReady r ->
        add_profile name r.meta.sandbox_profile;
        add_balance name r.ready_candle_balance_milli;
        (* A malformed pulse fails [decode_keepers_roster], so it never
           reaches here in production. *)
        (match Wire_turn_pulse.decode_gql_turn_pulse r.recent_turns with
        | Ok (Some pulse) -> pulses := (name, pulse) :: !pulses
        | Ok None | Error _ -> ());
        Option.iter
          (fun diag -> diagnostics := (name, diag) :: !diagnostics)
          (Wire_keeper_diagnostics.extract_gql_keeper_diagnostics r)
    | Keepers_roster_graphql_t.KeeperRosterDeclared d ->
        add_balance name d.declared_candle_balance_milli
    | Keepers_roster_graphql_t.KeeperRosterUnreadable u ->
        (* An invalid current declaration can still have stored metadata. *)
        Option.iter
          (fun (meta : Keepers_roster_graphql_t.keeper_brief_meta) ->
            add_profile name meta.sandbox_profile)
          u.persisted_meta;
        add_balance name u.unreadable_candle_balance_milli
  in
  List.iter
    (fun (member : Keepers_roster_graphql_t.keeper_roster_member) ->
      Option.iter
        (fun name -> add name member.observation)
        (gql_nonblank_opt member.member_name))
    page.members;
  Ok
    {
      sandbox_profiles = List.rev !profiles;
      candle_balances_milli = List.rev !balances;
      candle_summary;
      turn_pulses = List.rev !pulses;
      diagnostics = List.rev !diagnostics;
      roster_total = Some page.total;
      roster_truncated = page.truncated;
    }

let decode_keepers_roster_extras json =
  let* root = decode_keepers_roster_root json in
  roster_extras_of_page root.keepers

let decode_keepers_roster_snapshot ~observed_at json =
  let* root = decode_keepers_roster_root json in
  let page = root.keepers in
  let* roster = roster_of_page ~observed_at page in
  Ok
    ( roster,
      Result.to_option (roster_extras_of_page page),
      gql_nonblank_opt page.observer_instance_id )

let roster_observer_instance_id json =
  match decode_keepers_roster_root json with
  | Ok root ->
      gql_nonblank_opt
        root.Keepers_roster_graphql_t.keepers.observer_instance_id
  | Error _ -> None

let decode_named_roster_row ~keeper ~observer_instance_id ~observed_at json =
  let* root = decode_keepers_roster_root json in
  let page = root.Keepers_roster_graphql_t.keepers in
  let* owner =
    gql_require_nonblank ~field:"observerInstanceId" page.observer_instance_id
  in
  let* name =
    match Option.bind page.page_name gql_nonblank_opt with
    | Some n -> Ok n
    | None -> Error "field \"name\" must not be blank"
  in
  if
    (not (String.equal owner observer_instance_id))
    || (not (String.equal name keeper))
    || page.truncated
  then Error "Expected a complete roster result for the requested Keeper"
  else
    let* candle = decode_gql_candle_observation_opt page.candle in
    let* row =
      match (page.total, page.members) with
      | 0, [] -> Ok Not_listed
      | 1, [ item ] -> (
          let* decoded = decode_gql_roster_member ~observed_at item in
          match (decoded, item.observation) with
          | Roster_keeper k, Keepers_roster_graphql_t.KeeperRosterReady r
            when String.equal k.name keeper ->
              let* pulse = Wire_turn_pulse.decode_gql_turn_pulse r.recent_turns in
              let sandbox_profile =
                Option.map sandbox_profile_of_string
                  (gql_nonblank_opt r.meta.sandbox_profile)
              in
              Ok
                (Listed
                   ( k,
                     {
                       sandbox_profile;
                       balance_milli =
                         parse_candle_balance_milli_opt
                           r.ready_candle_balance_milli;
                       pulse;
                       diagnostics = Wire_keeper_diagnostics.extract_gql_keeper_diagnostics r;
                     } ))
          | Roster_unreadable u, Keepers_roster_graphql_t.KeeperRosterUnreadable _
            when String.equal u.name keeper ->
              Ok (Unreadable u)
          | Roster_declared d, Keepers_roster_graphql_t.KeeperRosterDeclared _
            when String.equal d.name keeper ->
              Ok (Declared_only d)
          | ( (Roster_keeper _ | Roster_unreadable _ | Roster_declared _),
              Keepers_roster_graphql_t.(
                KeeperRosterReady _
                | KeeperRosterDeclared _
                | KeeperRosterUnreadable _) ) ->
              Error "Keeper row identity mismatch")
      | _, _ -> Error "Expected one Keeper row or confirmed absence"
    in
    Ok (row, candle)
