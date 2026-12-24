open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let dashboard_tools_path ?keeper () =
  let keeper =
    Option.bind keeper (fun k ->
      let trimmed = String.trim k in
      if String.equal trimmed "" then None else Some trimmed)
  in
  Dashboard_tools_graphql_query.get_path ~keeper

type 'a tool_field =
  | Field_reported of 'a
  | Field_not_reported
  | Field_unreadable of string

type tool_visibility = Visibility_default | Visibility_hidden

let tool_visibility_to_wire = function
  | Visibility_default -> "default"
  | Visibility_hidden -> "hidden"

let tool_visibilities = [ Visibility_default; Visibility_hidden ]

let tool_visibility_of_wire raw =
  List.find_opt
    (fun visibility -> String.equal (tool_visibility_to_wire visibility) raw)
    tool_visibilities

(* A null field is [Field_not_reported]; a string [of_wire] does not know is
   [Field_unreadable] on this row alone, so one odd row does not hide the rest
   of the catalog. *)
let decode_tool_opt_field ~key ~of_wire = function
  | None -> Field_not_reported
  | Some raw -> (
      match of_wire raw with
      | Some value -> Field_reported value
      | None ->
          Field_unreadable
            (Printf.sprintf "field '%s' has an unknown value %S" key raw))

let decode_tool_visibility raw_opt =
  decode_tool_opt_field ~key:"visibility" ~of_wire:tool_visibility_of_wire
    raw_opt

let decode_tool_required_permission raw_opt =
  decode_tool_opt_field ~key:"requiredPermission"
    ~of_wire:Masc_domain.permission_of_string raw_opt

type tool_observation = {
  observed_at : Clock.Mono.t;
  calls : int;
  failures : int;
  deferred : int;
  duration_observed_count : int;
  p95_ms : float option;
}

type tool_catalog_entry = {
  name : string;
  backend_name : string;
  description : string option;
  public_names : string list;
  observation : tool_observation option;
  direct_call_allowed : bool option;
  surfaces : string list;
  domain : string;
  family : string option;
  doc_refs : string list;
  visibility : tool_visibility tool_field;
  required_permission : Masc_domain.permission tool_field;
}

let tool_stat get (entry : tool_catalog_entry) =
  match entry.observation with
  | None -> Observed.unreported
  | Some stats ->
    (match get stats with
     | None -> Observed.absent
     | Some value -> Observed.known ~observed_at:stats.observed_at value)

let tool_calls entry = tool_stat (fun s -> Some s.calls) entry
let tool_p95 entry = tool_stat (fun s -> s.p95_ms) entry
let tool_failure_percent entry =
  tool_stat (fun s ->
    Wire_tool_series.failure_percent ~calls:s.calls ~failures:s.failures ~deferred:s.deferred)
    entry

type effective_keeper_tool_entry = {
  name : string;
  origin : string;
}

type effective_keeper_surface =
  | Keeper_surface_unavailable of {
      keeper_name : string;
      reason : string;
      detail : string;
    }
  | Keeper_surface_available of {
      keeper_name : string;
      runtime_id : string;
      tool_delivery : string;
      tool_surface_bytes : int;
      skill_tool_surface_bytes : int;
      skill_discovery_bytes : int;
      skill_body_bytes : int;
      tool_surface_sha256 : string option;
      tools : effective_keeper_tool_entry list;
      skills_left_out : string list;
      lane_addon_conflicts : string list;
    }

type tools_dashboard_snapshot = {
  entries : tool_catalog_entry list;
  total_calls : int;
  distinct_tools_called : int;
  registered_count : int;
  effective_keeper_surface : effective_keeper_surface option;
}

module Tools_gql = Dashboard_tools_graphql_t

let dt_nonblank ~field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "dashboardTools.%s must not be blank" field)
  else Ok trimmed

let dt_nonblank_opt = function
  | None -> None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then None else Some trimmed

let dt_nonneg_int ~field n =
  if n >= 0 then Ok n
  else Error (Printf.sprintf "dashboardTools.%s must be non-negative: %d" field n)

let dt_tool_delivery_to_string = function
  | Tools_gql.Td_delivered -> "delivered"
  | Tools_gql.Td_suppressed_runtime_unsupported ->
      "suppressed_runtime_unsupported"

let dt_tool_origin_to_string = function
  | Tools_gql.To_descriptor -> "descriptor"
  | Tools_gql.To_instruction_skill -> "instruction_skill"

let decode_effective_keeper_surface_graphql = function
  | None -> Ok None
  | Some (Tools_gql.DashboardEffectiveKeeperSurfaceUnavailable u) ->
      let* keeper_name =
        dt_nonblank ~field:"effectiveKeeperSurface.keeperName" u.unav_keeper_name
      in
      let reason =
        match dt_nonblank_opt (Some u.unav_reason) with
        | Some r -> r
        | None -> "unavailable"
      in
      Ok
        (Some
           (Keeper_surface_unavailable
              { keeper_name; reason; detail = u.unav_detail }))
  | Some (Tools_gql.DashboardEffectiveKeeperSurfaceAvailable a) ->
      let* keeper_name =
        dt_nonblank ~field:"effectiveKeeperSurface.keeperName" a.av_keeper_name
      in
      let tools =
        List.map
          (fun (t : Tools_gql.dashboard_effective_keeper_tool) ->
            {
              name = t.ekt_name;
              origin = dt_tool_origin_to_string t.ekt_origin;
            })
          a.av_tools
      in
      Ok
        (Some
           (Keeper_surface_available
              {
                keeper_name;
                runtime_id = a.runtime_id;
                tool_delivery = dt_tool_delivery_to_string a.tool_delivery;
                tool_surface_bytes = max 0 a.tool_surface_bytes;
                skill_tool_surface_bytes = max 0 a.skill_tool_surface_bytes;
                skill_discovery_bytes = max 0 a.skill_discovery_bytes;
                skill_body_bytes = max 0 a.skill_body_bytes;
                tool_surface_sha256 = dt_nonblank_opt a.tool_surface_sha256;
                tools;
                skills_left_out = a.skills_left_out;
                lane_addon_conflicts = a.lane_addon_conflicts;
              }))

let decode_tools_dashboard ~observed_at json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Tools_gql.query_root) =
    try
      Ok
        (Dashboard_tools_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("dashboardTools GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("dashboardTools GraphQL JSON error: " ^ msg)
  in
  let read = root.Tools_gql.dashboard_tools in
  let* total_calls = dt_nonneg_int ~field:"totalCalls" read.total_calls in
  let* distinct_tools_called =
    dt_nonneg_int ~field:"distinctToolsCalled" read.distinct_tools_called
  in
  let* registered_count =
    dt_nonneg_int ~field:"registeredCount" read.registered_count
  in
  let* effective_keeper_surface =
    decode_effective_keeper_surface_graphql read.effective_keeper_surface
  in
  let decode_observation (u : Tools_gql.dashboard_tool_usage_row) =
    let calls = u.call_count and failures = u.failure_count
    and deferred = u.deferred_count and duration_observed_count = u.duration_observed_count in
    if not (Wire_tool_series.valid_counts ~calls ~failures ~deferred)
    then Error "invalid tool outcome counts"
    else if duration_observed_count < 0 || duration_observed_count > calls
    then Error "invalid tool duration count"
    else
      match duration_observed_count, u.p95_ms with
      | 0, None -> Ok { observed_at; calls; failures; deferred; duration_observed_count; p95_ms = None }
      | n, Some ms when n > 0 && Float.is_finite ms && ms >= 0. ->
        Ok { observed_at; calls; failures; deferred; duration_observed_count; p95_ms = Some ms }
      | _ -> Error "tool percentile disagrees with its measured population"
  in
  let size = List.length read.tools in
  let names = Hashtbl.create size and backends = Hashtbl.create size in
  let remaining = ref total_calls in
  let decode_inv_item (item : Tools_gql.dashboard_tool_inventory_entry) =
    let* name = dt_nonblank ~field:"tools[].name" item.ti_name in
    let* backend_name = dt_nonblank ~field:"tools[].backendToolName" item.backend_tool_name in
    let* domain = dt_nonblank ~field:"tools[].domain" item.ti_domain in
    let family = dt_nonblank_opt item.ti_family in
    let* public_names, observation =
      match item.ti_usage with
      | None -> Ok ([], None)
      | Some u ->
        let* stats = decode_observation u in
        Ok (u.tu_public_names, Some stats)
    in
    let* () =
      if Hashtbl.mem names name then Error "duplicate tool name"
      else (
        Hashtbl.add names name ();
        match Hashtbl.find_opt backends backend_name with
        | Some prior when prior <> (domain, observation) ->
          Error "conflicting observations for one backend"
        | Some _ -> Ok ()
        | None ->
          let calls = match observation with Some s -> s.calls | None -> 0 in
          if calls > !remaining then Error "catalog calls exceed the published total"
          else (
            remaining := !remaining - calls;
            Hashtbl.add backends backend_name (domain, observation);
            Ok ()))
    in
    Ok
      {
        name;
        backend_name;
        description = dt_nonblank_opt (Some item.ti_description);
        public_names;
        observation;
        direct_call_allowed = item.direct_call_allowed;
        surfaces = item.ti_surfaces;
        domain;
        family;
        doc_refs = item.doc_refs;
        visibility = decode_tool_visibility item.ti_visibility;
        required_permission =
          decode_tool_required_permission item.required_permission;
      }
  in
  let* entries = decode_list "tools" decode_inv_item read.tools in
  Ok
    {
      entries;
      total_calls;
      distinct_tools_called;
      registered_count;
      effective_keeper_surface;
    }
