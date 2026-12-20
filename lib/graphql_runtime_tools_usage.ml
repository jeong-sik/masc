module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Usage = Runtime_provider_usage_window
module Kept = Dated_jsonl_kept_days
open Result.Syntax

let non_blank text =
  let trimmed = String.trim text in
  if String.equal trimmed "" then None else Some trimmed

let member key json = Json_util.assoc_member_opt key json

let opt_string key json =
  match member key json with
  | Some (`String s) -> Some s
  | Some _ | None -> None

let opt_nonblank_string key json =
  Option.bind (opt_string key json) non_blank

let opt_bool key json =
  match member key json with
  | Some (`Bool b) -> Some b
  | Some _ | None -> None

let opt_int key json =
  match member key json with
  | Some (`Int n) -> Some n
  | Some _ | None -> None

let opt_finite_float key json =
  match member key json with
  | Some (`Float f) when Float.is_finite f -> Some f
  | Some (`Int n) -> Some (float_of_int n)
  | Some _ | None -> None

let opt_list key json =
  match member key json with
  | Some (`List xs) -> xs
  | Some _ | None -> []

let opt_string_list key json =
  opt_list key json
  |> List.filter_map (function `String s -> Some s | _ -> None)

let opt_assoc key json =
  match member key json with
  | Some (`Assoc _ as obj) -> Some obj
  | Some _ | None -> None

(* ------------------------------------------------------------------------- *)
(* Server-owned warm reader hooks (zero circular dependency on masc.server)  *)
(* ------------------------------------------------------------------------- *)

let published_tools_reader :
    (Workspace.config -> Yojson.Safe.t option) option Atomic.t =
  Atomic.make None

let install_published_tools_reader reader =
  Atomic.set published_tools_reader (Some reader)

let provider_usage_history_reader :
    (Workspace.config -> now:float -> days:int -> (Yojson.Safe.t, string) result)
    option
    Atomic.t =
  Atomic.make None

let install_provider_usage_history_reader reader =
  Atomic.set provider_usage_history_reader (Some reader)

let lane_addon_exported_tools_reader :
    (Workspace.config -> string list) option Atomic.t =
  Atomic.make None

let install_lane_addon_exported_tools_reader reader =
  Atomic.set lane_addon_exported_tools_reader (Some reader)

(* ------------------------------------------------------------------------- *)
(* Dashboard tools views & decoding                                          *)
(* ------------------------------------------------------------------------- *)

type tool_delivery =
  | Td_delivered
  | Td_suppressed_runtime_unsupported
[@@deriving enumerate]

let tool_delivery_name = function
  | Td_delivered -> "DELIVERED"
  | Td_suppressed_runtime_unsupported -> "SUPPRESSED_RUNTIME_UNSUPPORTED"

type tool_origin =
  | To_descriptor
  | To_instruction_skill
[@@deriving enumerate]

let tool_origin_name = function
  | To_descriptor -> "DESCRIPTOR"
  | To_instruction_skill -> "INSTRUCTION_SKILL"

type tool_boundary =
  | Tb_internal_core
  | Tb_public_mcp
  | Tb_spawned_agent_mcp
  | Tb_lane_addon_export
[@@deriving enumerate]

let tool_boundary_name = function
  | Tb_internal_core -> "INTERNAL_CORE"
  | Tb_public_mcp -> "PUBLIC_MCP"
  | Tb_spawned_agent_mcp -> "SPAWNED_AGENT_MCP"
  | Tb_lane_addon_export -> "LANE_ADDON_EXPORT"

let classify_tool_boundary ~addon_tools ~name ~surfaces =
  if Set_util.StringSet.mem name addon_tools then Tb_lane_addon_export
  else if List.exists (String.equal "public_mcp") surfaces then Tb_public_mcp
  else if List.exists (String.equal "spawned_agent_mcp") surfaces then
    Tb_spawned_agent_mcp
  else Tb_internal_core

type tool_inventory_entry_view =
  { ti_name : string
  ; ti_backend_tool_name : string
  ; ti_usage : Tool_unified.measured option
  ; ti_description : string
  ; ti_registered_schema : bool
  ; ti_dispatch_registered : bool
  ; ti_direct_call_allowed : bool option
  ; ti_visibility : string option
  ; ti_required_permission : string option
  ; ti_domain : string option
  ; ti_family : string option
  ; ti_surfaces : string list
  ; ti_doc_refs : string list
  ; ti_prompt_hints : string list
  ; ti_boundary : tool_boundary
  }

type effective_keeper_tool_view =
  { ekt_name : string
  ; ekt_origin : tool_origin
  }

type effective_keeper_surface_available_view =
  { eks_keeper_name : string
  ; eks_runtime_id : string
  ; eks_official_client_kind : string
  ; eks_tool_delivery : tool_delivery
  ; eks_masc_enabled : bool
  ; eks_tool_surface_bytes : int
  ; eks_skill_tool_surface_bytes : int
  ; eks_skill_discovery_bytes : int
  ; eks_skill_body_bytes : int
  ; eks_tool_surface_sha256 : string option
  ; eks_tools : effective_keeper_tool_view list
  ; eks_skills_left_out : string list
  ; eks_lane_addon_conflicts : string list
  }

type effective_keeper_surface_unavailable_view =
  { eksu_keeper_name : string
  ; eksu_reason : string
  ; eksu_detail : string
  }

type effective_keeper_surface_view =
  | Surface_available of effective_keeper_surface_available_view
  | Surface_unavailable of effective_keeper_surface_unavailable_view

type dashboard_tools_ready_view =
  { dt_generated_at : string
  ; dt_usage : Tool_unified.t
  ; dt_tools : tool_inventory_entry_view list
  ; dt_effective_keeper_surface : effective_keeper_surface_view option
  ; dt_volume_gc_summary : string option
  ; dt_keeper_cleanup_summary : string option
  }

type dashboard_tools_warming_view =
  { dtw_generated_at : string
  ; dtw_stale_reason : string
  ; dtw_effective_keeper_surface : effective_keeper_surface_view option
  }

type dashboard_tools_result =
  | Tools_ready of dashboard_tools_ready_view
  | Tools_warming of dashboard_tools_warming_view

let summary_of_envelope_obj body keys =
  let rec find = function
    | [] -> None
    | key :: rest -> (
        match opt_assoc key body with
        | Some obj -> (
            match opt_nonblank_string "outcome" obj with
            | Some _ as s -> s
            | None -> (
                match opt_nonblank_string "status" obj with
                | Some _ as s -> s
                | None -> (
                    match opt_nonblank_string "state" obj with
                    | Some _ as s -> s
                    | None -> (
                        match opt_nonblank_string "kind" obj with
                        | Some _ as s -> s
                        | None -> Some "reported"))))
        | None -> find rest)
  in
  find keys

let distinct_keys context key rows =
  let seen = Hashtbl.create (List.length rows) in
  let rec loop = function
    | [] -> Ok ()
    | row :: rest ->
      let name = key row in
      if Hashtbl.mem seen name then Error ("duplicate " ^ context)
      else (Hashtbl.add seen name (); loop rest)
  in
  loop rows

let unique_object context = function
  | `Assoc fields -> distinct_keys context fst fields
  | _ -> Error (context ^ " must be an object")

let backend_usage report backend =
  Tool_unified.lookup report backend |> Option.map Tool_unified.measurement

let decode_inventory_entry report json =
  let* () = unique_object "tool inventory entry" json in
  let* ti_name = Json_decode_fields.required_nonempty_string_field json "name" in
  let* ti_backend_tool_name =
    Json_decode_fields.required_nonempty_string_field json "backend_tool_name"
  in
  let ti_usage = backend_usage report ti_backend_tool_name in
  let ti_description = Option.value ~default:"" (opt_string "description" json) in
  let ti_registered_schema =
    Option.value ~default:true (opt_bool "registered_schema" json)
  in
  let ti_dispatch_registered =
    Option.value ~default:false (opt_bool "dispatch_registered" json)
  in
  let ti_direct_call_allowed = opt_bool "direct_call_allowed" json in
  let ti_visibility = opt_nonblank_string "visibility" json in
  let ti_required_permission = opt_nonblank_string "requiredPermission" json in
  let ti_domain = opt_nonblank_string "domain" json in
  let ti_family = opt_nonblank_string "family" json in
  let ti_surfaces = opt_string_list "surfaces" json in
  let ti_doc_refs = opt_string_list "doc_refs" json in
  let ti_prompt_hints = opt_string_list "prompt_hints" json in
  let ti_boundary =
    classify_tool_boundary ~addon_tools:Set_util.StringSet.empty ~name:ti_name
      ~surfaces:ti_surfaces
  in
  Ok
    { ti_name
    ; ti_backend_tool_name
    ; ti_usage
    ; ti_description
    ; ti_registered_schema
    ; ti_dispatch_registered
    ; ti_direct_call_allowed
    ; ti_visibility
    ; ti_required_permission
    ; ti_domain
    ; ti_family
    ; ti_surfaces
    ; ti_doc_refs
    ; ti_prompt_hints
    ; ti_boundary
    }

let effective_keeper_surface_of_outcome = function
  | Keeper_effective_tool_surface.Unavailable u ->
      Surface_unavailable
        { eksu_keeper_name = u.keeper_name
        ; eksu_reason = u.reason
        ; eksu_detail = u.detail
        }
  | Keeper_effective_tool_surface.Available s ->
      let eks_tool_delivery =
        match s.tool_delivery with
        | Keeper_effective_tool_surface.Tools_delivered -> Td_delivered
        | Keeper_effective_tool_surface.Tools_suppressed_runtime_unsupported ->
            Td_suppressed_runtime_unsupported
      in
      let eks_tools =
        List.map
          (fun (t : Keeper_effective_tool_surface.tool) ->
            let ekt_origin =
              match t.origin with
              | Keeper_effective_tool_surface.Descriptor -> To_descriptor
              | Keeper_effective_tool_surface.Instruction_skill ->
                  To_instruction_skill
            in
            { ekt_name = t.name; ekt_origin })
          s.tools
      in
      let eks_lane_addon_conflicts =
        List.map
          (fun (c : Lane_addon_tool_export.conflict) -> c.name)
          s.lane_addon_conflicts
      in
      Surface_available
        { eks_keeper_name = s.keeper_name
        ; eks_runtime_id = s.runtime_id
        ; eks_official_client_kind = s.official_client_kind
        ; eks_tool_delivery
        ; eks_masc_enabled = s.masc_enabled
        ; eks_tool_surface_bytes = s.tool_surface_bytes
        ; eks_skill_tool_surface_bytes = s.skill_tool_surface_bytes
        ; eks_skill_discovery_bytes = s.skill_discovery_bytes
        ; eks_skill_body_bytes = s.skill_body_bytes
        ; eks_tool_surface_sha256 = s.tool_surface_sha256
        ; eks_tools
        ; eks_skills_left_out = s.skills_left_out
        ; eks_lane_addon_conflicts
        }

(* Both readers use the same typed join. The only reusable inputs are the
   immutable inventory and metrics trees from the previous publication.
   The server attaches live summaries outside those trees on every read. *)
let previous_part previous key part =
  match previous with
  | Some (json, Ok (Tools_ready view)) when Json_decode_fields.member key json == part ->
      Some view
  | Some (_, (Ok (Tools_ready _ | Tools_warming _) | Error _)) | None -> None

let ready_tools ~previous ~generated_at ~volume_gc ~keeper_cleanup inv (usage : Tool_unified.t) =
  let* () =
    if List.for_all (fun n -> n <= Int32.to_int Int32.max_int)
         [usage.total_calls; usage.registered_count; usage.distribution.total;
          usage.distribution.public]
    then Ok ()
    else Error "tool usage exceeds the GraphQL Int range"
  in
  let* dt_tools =
    match previous_part previous "tool_inventory" inv with
    | Some view when view.dt_usage == usage -> Ok view.dt_tools
    | Some view ->
        Ok (List.map (fun entry ->
          {entry with ti_usage = backend_usage usage entry.ti_backend_tool_name}) view.dt_tools)
    | None ->
        let open Json_decode_fields in
        let* () = unique_object "tool inventory" inv in
        let* tools = required_list_field inv "tools" in
        let* entries = decode_list "tools" (decode_inventory_entry usage) tools in
        let* () = distinct_keys "tool name" (fun entry -> entry.ti_name) entries in
        Ok entries
  in
  Ok (Tools_ready
    { dt_generated_at = generated_at
    ; dt_usage = usage
    ; dt_tools
    ; dt_effective_keeper_surface = None
    ; dt_volume_gc_summary = volume_gc
    ; dt_keeper_cleanup_summary = keeper_cleanup
    })

let decode_dashboard_tools_json ~previous json =
  let* () = unique_object "tools snapshot" json in
  let generated_at =
    match opt_nonblank_string "generated_at" json with
    | Some value -> value
    | None -> Masc_domain.now_iso ()
  in
  let is_warming = Option.value ~default:false (opt_bool "is_warming" json) in
  if is_warming then
    let stale_reason =
      Option.value ~default:"warming" (opt_nonblank_string "stale_reason" json)
    in
    Ok (Tools_warming
      { dtw_generated_at = generated_at
      ; dtw_stale_reason = stale_reason
      ; dtw_effective_keeper_surface = None
      })
  else
    let open Json_decode_fields in
    let* usage = required_object_field json "tool_usage" in
    let* dt_usage = match previous_part previous "tool_usage" usage with
      | Some view -> Ok view.dt_usage
      | None -> Tool_unified.of_json usage
    in
    let* inv = required_object_field json "tool_inventory" in
    let dt_volume_gc_summary =
      summary_of_envelope_obj json
        [ "sandbox_volume_gc_report"; "volume_gc_periodic" ]
    in
    let dt_keeper_cleanup_summary =
      summary_of_envelope_obj json [ "keeper_cleanup"; "keeper_cleanup_status" ]
    in
    ready_tools ~previous ~generated_at ~volume_gc:dt_volume_gc_summary
      ~keeper_cleanup:dt_keeper_cleanup_summary inv dt_usage

type catalog_read = (dashboard_tools_result, string) result

(* Reuse the immutable publication by physical identity. The per-request
   Keeper surface and live add-on boundaries are applied after this cache. *)
let tools_decode_memo : (Yojson.Safe.t * catalog_read) option Atomic.t =
  Atomic.make None

let decode_published_tools_memoized json =
  let previous = Atomic.get tools_decode_memo in
  match previous with
  | Some (prev_json, prev_result) when prev_json == json -> prev_result
  | Some _ | None ->
      let decoded = decode_dashboard_tools_json ~previous json in
      Atomic.set tools_decode_memo (Some (json, decoded));
      decoded

let standalone_tools () =
  let inventory, usage =
    Tool_misc_introspection.dashboard_tools
      ~public_names:Keeper_tool_descriptor_resolution.public_names_for_internal
  in
  ready_tools ~previous:None ~generated_at:(Masc_domain.now_iso ())
    ~volume_gc:None ~keeper_cleanup:None inventory usage

(* ------------------------------------------------------------------------- *)
(* Provider usage history views, standalone incremental reader, & decoder    *)
(* ------------------------------------------------------------------------- *)

type utilization_unit =
  | Puu_fraction
  | Puu_percent
  | Puu_usd
  | Puu_credit_balance
  | Puu_credit_unlimited
  | Puu_credit_overage
[@@deriving enumerate]

let utilization_unit_name = function
  | Puu_fraction -> "FRACTION"
  | Puu_percent -> "PERCENT"
  | Puu_usd -> "USD"
  | Puu_credit_balance -> "CREDIT_BALANCE"
  | Puu_credit_unlimited -> "CREDIT_UNLIMITED"
  | Puu_credit_overage -> "CREDIT_OVERAGE"

type reported_no_windows_view =
  { rnw_scope_id : string
  ; rnw_observed_at : float
  }

type history_point_view =
  { hp_scope_id : string
  ; hp_source : string
  ; hp_kind : string
  ; hp_limit_id : string option
  ; hp_observed_at : float
  ; hp_resets_at : float option
  ; hp_unit : utilization_unit
  ; hp_value : float option
  ; hp_limit : float option
  ; hp_currency : string option
  ; hp_total : float option
  ; hp_remaining : float option
  ; hp_in_use : bool option
  }

type provider_usage_history_ready_view =
  { puh_days : int
  ; puh_generated_at : float
  ; puh_sampling : string
  ; puh_unreadable_reports : int
  ; puh_reported_no_windows : reported_no_windows_view list
  ; puh_points : history_point_view list
  }

type provider_usage_history_result =
  | History_ready of provider_usage_history_ready_view
  | History_unavailable of string

let validate_history_days = function
  | None -> Ok 14
  | Some ((1 | 7 | 14) as d) -> Ok d
  | Some _ -> Error (Gql_field_error.Failed "days must be 1, 7, or 14")

let decode_history_point json =
  let* hp_scope_id =
    match opt_nonblank_string "scope_id" json with
    | Some s -> Ok s
    | None -> Error "missing scope_id"
  in
  let* hp_source =
    match opt_nonblank_string "source" json with
    | Some s -> Ok s
    | None -> Error "missing source"
  in
  let* hp_kind =
    match opt_nonblank_string "kind" json with
    | Some s -> Ok s
    | None -> Error "missing kind"
  in
  let* hp_observed_at =
    match opt_finite_float "observed_at" json with
    | Some f -> Ok f
    | None -> Error "missing observed_at"
  in
  let hp_limit_id = opt_nonblank_string "limit_id" json in
  let hp_resets_at = opt_finite_float "resets_at" json in
  let base unit =
    { hp_scope_id
    ; hp_source
    ; hp_kind
    ; hp_limit_id
    ; hp_observed_at
    ; hp_resets_at
    ; hp_unit = unit
    ; hp_value = None
    ; hp_limit = None
    ; hp_currency = None
    ; hp_total = None
    ; hp_remaining = None
    ; hp_in_use = None
    }
  in
  match opt_string "unit" json with
  | Some "fraction" ->
      let* value =
        match opt_finite_float "value" json with
        | Some v -> Ok v
        | None -> Error "missing fraction value"
      in
      Ok { (base Puu_fraction) with hp_value = Some value }
  | Some "percent" ->
      let* value =
        match opt_finite_float "value" json with
        | Some v -> Ok v
        | None -> Error "missing percent value"
      in
      Ok { (base Puu_percent) with hp_value = Some value }
  | Some "usd" ->
      let* value =
        match opt_finite_float "value" json with
        | Some v -> Ok v
        | None -> Error "missing usd value"
      in
      let hp_limit = opt_finite_float "limit" json in
      Ok { (base Puu_usd) with hp_value = Some value; hp_limit }
  | Some "credit_balance" ->
      let* currency =
        match opt_nonblank_string "currency" json with
        | Some c -> Ok c
        | None -> Error "missing credit_balance currency"
      in
      let* remaining =
        match opt_finite_float "remaining" json with
        | Some r -> Ok r
        | None -> Error "missing credit_balance remaining"
      in
      let hp_total = opt_finite_float "total" json in
      Ok
        { (base Puu_credit_balance) with
          hp_currency = Some currency
        ; hp_total
        ; hp_remaining = Some remaining
        }
  | Some "credit_unlimited" -> Ok (base Puu_credit_unlimited)
  | Some "credit_overage" ->
      let* in_use =
        match opt_bool "in_use" json with
        | Some b -> Ok b
        | None -> Error "missing credit_overage in_use"
      in
      Ok { (base Puu_credit_overage) with hp_in_use = Some in_use }
  | Some other -> Error ("unsupported unit: " ^ other)
  | None -> Error "missing unit"

let decode_provider_usage_history_json ~days json =
  match opt_string "state" json with
  | Some "unavailable" ->
      let reason =
        Option.value ~default:"provider usage history store unavailable"
          (opt_nonblank_string "reason" json)
      in
      History_unavailable reason
  | Some other ->
      History_unavailable ("unexpected provider usage history state: " ^ other)
  | None ->
      let puh_days = Option.value ~default:days (opt_int "days" json) in
      let puh_generated_at =
        Option.value ~default:(Time_compat.now ())
          (opt_finite_float "generated_at" json)
      in
      let puh_sampling =
        Option.value ~default:"latest_provider_report_per_utc_day"
          (opt_nonblank_string "sampling" json)
      in
      let puh_unreadable_reports =
        max 0 (Option.value ~default:0 (opt_int "unreadable_reports" json))
      in
      let puh_reported_no_windows =
        opt_list "reported_no_windows" json
        |> List.filter_map (fun row ->
               match
                 opt_nonblank_string "scope_id" row,
                 opt_finite_float "observed_at" row
               with
               | Some rnw_scope_id, Some rnw_observed_at ->
                   Some { rnw_scope_id; rnw_observed_at }
               | _ -> None)
      in
      let puh_points =
        opt_list "points" json
        |> List.filter_map (fun row -> Result.to_option (decode_history_point row))
      in
      History_ready
        { puh_days
        ; puh_generated_at
        ; puh_sampling
        ; puh_unreadable_reports
        ; puh_reported_no_windows
        ; puh_points
        }

(* Use the same row decoder, source/day replacement and display order as the
   server. Only its file cache and diagnostics depend on the server. *)
module Standalone_history = struct
  module Projection = Runtime_provider_usage_history_projection

  let consume projection = function
    | Dated_jsonl.Parsed (`List items) ->
        fst (Projection.consume_report projection items)
    | Dated_jsonl.Malformed_json _ | Dated_jsonl.Parsed _ ->
        Projection.note_unreadable projection

  let kept_tbl : (string, Projection.t Kept.t) Hashtbl.t = Hashtbl.create 4
  let kept_mu = Stdlib.Mutex.create ()

  let reset () =
    Stdlib.Mutex.protect kept_mu (fun () -> Hashtbl.clear kept_tbl)

  let window_start ~now ~days =
    (floor (now /. Masc_time_constants.day) -. float_of_int (days - 1))
    *. Masc_time_constants.day

  let failure_in_window ~now ~days =
    match Usage.record_observer_failure_at () with
    | Some at -> at >= window_start ~now ~days && at <= now
    | None -> false

  let read ~config ~now ~days =
    if failure_in_window ~now ~days then
      History_unavailable
        "provider usage history incomplete: a report could not be stored"
    else
      let store =
        Dated_jsonl.open_store
          (Dated_jsonl.Store.at
             (Workspace.dated_store_root config)
             Dated_jsonl.Store.Root.Provider_usage_history)
      in
      let widest_days =
        Kept.days_between ~since:(window_start ~now ~days:14) ~until:now
      in
      let prev =
        Stdlib.Mutex.protect kept_mu (fun () ->
          Option.value ~default:Kept.empty
            (Hashtbl.find_opt kept_tbl config.Workspace.base_path))
      in
      match
        Kept.refresh store ~days:widest_days ~init:(Projection.unbounded ())
          ~f:consume prev
      with
      | Error _ ->
          History_unavailable "provider usage history store unavailable"
      | Ok files ->
          Stdlib.Mutex.protect kept_mu (fun () ->
            Hashtbl.replace kept_tbl config.Workspace.base_path files);
          let since_at = window_start ~now ~days in
          let proj =
            Kept.fold files ~init:(Projection.create ~since_at ~now)
              ~f:(fun acc (day : Kept.day) file ->
                if day.starts_at >= since_at then Projection.absorb acc file else acc)
          in
          Projection.response_json ~days proj
          |> decode_provider_usage_history_json ~days
end

let read_provider_usage_history ~config ~now ~days =
  Domain_pool_ref.submit_io_or_inline
    ~name:"Graphql_runtime_tools_usage.providerUsageHistory" (fun () ->
      match Atomic.get provider_usage_history_reader with
      | Some reader -> (
          match reader config ~now ~days with
          | Ok json -> decode_provider_usage_history_json ~days json
          | Error reason -> History_unavailable reason)
      | None -> Standalone_history.read ~config ~now ~days)

type request =
  { config : Workspace.config
  ; catalog : catalog_read Lazy.t
  ; surface : string -> effective_keeper_surface_view
  ; history : int -> provider_usage_history_result
  }

type authorized =
  { request : request
  ; caller : Auth_gate.authenticated
  ; authz_state : Authz_state.t option
  }

(* GraphQL resolves aliases separately. Share a reading within one operation
   only, including an unavailable result, and retry on the next operation. *)
let memoize read =
  let results = Hashtbl.create 3 in
  fun key ->
    match Hashtbl.find_opt results key with
    | Some result -> result
    | None ->
        let result = read key in
        Hashtbl.add results key result;
        result

let create_request config =
  let now = lazy (Time_compat.now ()) in
  let catalog =
    lazy
      (match Option.bind (Atomic.get published_tools_reader) (fun read -> read config) with
       | Some json -> decode_published_tools_memoized json
       | None ->
           Domain_pool_ref.submit_io_or_inline
             ~name:"Graphql_runtime_tools_usage.dashboardTools" standalone_tools)
  in
  let surface keeper_name =
    Domain_pool_ref.submit_io_or_inline
      ~name:"Graphql_runtime_tools_usage.effectiveKeeperSurface" (fun () ->
        Keeper_effective_tool_surface.resolve ~config ~keeper_name
        |> effective_keeper_surface_of_outcome)
  in
  let history days =
    read_provider_usage_history ~config ~now:(Lazy.force now) ~days
  in
  { config; catalog; surface = memoize surface; history = memoize history }

let check_keeper_surface_access ~(auth : authorized) ~keeper_name =
  match auth.authz_state with
  | None ->
      Error (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  | Some state ->
      if
        not
          (Keeper_access.check ~state
             ~caller:(Keeper_access.Caller auth.caller)
             ~scope:Keeper_access_scope.Sandbox_or_stop ~keeper:keeper_name)
      then
        Error
          (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
      else if not (Keeper_access.pat_allows_keeper_mutation auth.caller) then
        Error
          (Gql_field_error.Forbidden
             "PAT lacks own-Keeper management scope for this Keeper")
      else Ok ()

let apply_tool_boundaries ~config (view : dashboard_tools_ready_view) =
  let addon_tools =
    match Atomic.get lane_addon_exported_tools_reader with
    | None -> []
    | Some reader -> reader config
  in
  if addon_tools = [] then view
  else
    let addon_tools = Set_util.StringSet.of_list addon_tools in
    { view with
      dt_tools =
        List.map
          (fun (entry : tool_inventory_entry_view) ->
            { entry with
              ti_boundary =
                classify_tool_boundary ~addon_tools ~name:entry.ti_name
                  ~surfaces:entry.ti_surfaces
            })
          view.dt_tools
    }

let read_dashboard_tools ~(auth : authorized) ~keeper =
  let* surface =
    match keeper with
    | None -> Ok None
    | Some keeper_name ->
        let* () = check_keeper_surface_access ~auth ~keeper_name in
        Ok (Some (auth.request.surface keeper_name))
  in
  let* result =
    Result.map_error (fun reason -> Gql_field_error.Failed ("invalid tools snapshot: " ^ reason))
      (Lazy.force auth.request.catalog)
  in
  match result, surface with
  | Tools_ready view, None ->
      Ok (Tools_ready (apply_tool_boundaries ~config:auth.request.config view))
  | Tools_warming _, None -> Ok result
  | Tools_ready view, Some _ ->
      let view = apply_tool_boundaries ~config:auth.request.config view in
      Ok (Tools_ready { view with dt_effective_keeper_surface = surface })
  | Tools_warming view, Some _ ->
      Ok (Tools_warming { view with dtw_effective_keeper_surface = surface })

(* ------------------------------------------------------------------------- *)
(* GraphQL schema definitions (polymorphic in 'ctx)                          *)
(* ------------------------------------------------------------------------- *)

let make_fields (type ctx)
    ~(authorize :
       ctx -> parent:string -> field:string -> (authorized, Gql_field_error.t) result) :
    (ctx, unit) Schema.field list =
  let tool_delivery_typ =
    Schema.enum "DashboardToolDelivery"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (tool_delivery_name v) ~value:v)
           all_of_tool_delivery)
  in
  let tool_origin_typ =
    Schema.enum "DashboardToolOrigin"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (tool_origin_name v) ~value:v)
           all_of_tool_origin)
  in
  let effective_tool_typ =
    Schema.obj "DashboardEffectiveKeeperTool"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (t : effective_keeper_tool_view) -> t.ekt_name)
        ; Schema.field "origin"
            ~typ:(Schema.non_null tool_origin_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (t : effective_keeper_tool_view) -> t.ekt_origin)
        ]
  in
  let surface_available_typ =
    Schema.obj "DashboardEffectiveKeeperSurfaceAvailable"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_keeper_name)
        ; Schema.field "runtimeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_runtime_id)
        ; Schema.field "officialClientKind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_official_client_kind)
        ; Schema.field "toolDelivery"
            ~typ:(Schema.non_null tool_delivery_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_tool_delivery)
        ; Schema.field "mascEnabled"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_masc_enabled)
        ; Schema.field "toolSurfaceBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_tool_surface_bytes)
        ; Schema.field "skillToolSurfaceBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_skill_tool_surface_bytes)
        ; Schema.field "skillDiscoveryBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_skill_discovery_bytes)
        ; Schema.field "skillBodyBytes"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_skill_body_bytes)
        ; Schema.field "toolSurfaceSha256"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_tool_surface_sha256)
        ; Schema.field "tools"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null effective_tool_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_tools)
        ; Schema.field "skillsLeftOut"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_skills_left_out)
        ; Schema.field "laneAddonConflicts"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (s : effective_keeper_surface_available_view) ->
              s.eks_lane_addon_conflicts)
        ]
  in
  let surface_unavailable_typ =
    Schema.obj "DashboardEffectiveKeeperSurfaceUnavailable"
      ~fields:
        [ Schema.field "keeperName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : effective_keeper_surface_unavailable_view) ->
              u.eksu_keeper_name)
        ; Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : effective_keeper_surface_unavailable_view) ->
              u.eksu_reason)
        ; Schema.field "detail"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (u : effective_keeper_surface_unavailable_view) ->
              u.eksu_detail)
        ]
  in
  let effective_surface_typ :
      (ctx, [ `DashboardEffectiveKeeperSurface ]) Schema.abstract_typ =
    Schema.union "DashboardEffectiveKeeperSurface"
  in
  let surface_as_available =
    Schema.add_type effective_surface_typ surface_available_typ
  in
  let surface_as_unavailable =
    Schema.add_type effective_surface_typ surface_unavailable_typ
  in
  let tool_distribution_typ =
    Schema.obj "DashboardToolDistribution"
      ~fields:
        [ Schema.field "total"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Tool_unified.distribution) -> d.total)
        ; Schema.field "publicCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Tool_unified.distribution) -> d.public)
        ; Schema.field "visible"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Tool_unified.distribution) -> d.visible)
        ; Schema.field "hidden"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : Tool_unified.distribution) -> d.total - d.visible)
        ]
  in
  let catalog_usage_typ =
    Schema.obj "DashboardToolCatalogUsage"
      ~fields:
        [ Schema.field "visibleTotal"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Tool_unified.t) -> c.distribution.visible)
        ; Schema.field "visibleCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Tool_unified.t) -> c.coverage.visible_called)
        ; Schema.field "visibleWithoutObservedCall"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Tool_unified.t) ->
              List.length c.never_called)
        ; Schema.field "hiddenCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Tool_unified.t) -> c.coverage.hidden_called)
        ; Schema.field "outsideCatalogCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : Tool_unified.t) ->
              c.coverage.outside_catalog_called)
        ]
  in
  let tool_boundary_typ =
    Schema.enum "DashboardToolBoundary"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (tool_boundary_name v) ~value:v)
           all_of_tool_boundary)
  in
  let usage_row_typ =
    let timing name (get : Tool_metrics.latency -> float) =
      Schema.field name ~typ:Schema.float ~args:Arg.[]
        ~resolve:(fun _ (r : Tool_unified.measured) -> Option.map get r.stats.latency)
    in
    Schema.obj "DashboardToolUsageRow"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.stats.tool_name)
        ; Schema.field "publicNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.public_names)
        ; Schema.field "callCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.stats.call_count)
        ; Schema.field "successCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.stats.success_count)
        ; Schema.field "deferredCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.stats.deferred_count)
        ; Schema.field "failureCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) -> r.stats.failure_count)
        ; Schema.field "durationObservedCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : Tool_unified.measured) ->
              Tool_metrics.duration_observed_count r.stats)
        ; timing "p50Ms" (fun t -> t.p50_ms)
        ; timing "p95Ms" (fun t -> t.p95_ms)
        ; timing "p99Ms" (fun t -> t.p99_ms)
        ; timing "meanMs" (fun t -> t.mean_ms)
        ]
  in
  let inventory_entry_typ =
    Schema.obj "DashboardToolInventoryEntry"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_name)
        ; Schema.field "backendToolName"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_backend_tool_name)
        ; Schema.field "usage"
            ~typ:usage_row_typ
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_usage)
        ; Schema.field "description"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_description)
        ; Schema.field "registeredSchema"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) ->
              e.ti_registered_schema)
        ; Schema.field "dispatchRegistered"
            ~typ:(Schema.non_null Schema.bool)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) ->
              e.ti_dispatch_registered)
        ; Schema.field "directCallAllowed"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) ->
              e.ti_direct_call_allowed)
        ; Schema.field "visibility"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_visibility)
        ; Schema.field "requiredPermission"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) ->
              e.ti_required_permission)
        ; Schema.field "domain"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_domain)
        ; Schema.field "family"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_family)
        ; Schema.field "surfaces"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_surfaces)
        ; Schema.field "docRefs"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_doc_refs)
        ; Schema.field "promptHints"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_prompt_hints)
        ; Schema.field "boundary"
            ~typ:(Schema.non_null tool_boundary_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_boundary)
        ]
  in
  let named_entry_typ =
    Schema.obj "DashboardToolNamedEntry"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (n : Tool_unified.named) -> n.name)
        ; Schema.field "publicNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (n : Tool_unified.named) -> n.public_names)
        ]
  in
  let tools_ready_typ =
    Schema.obj "DashboardToolsReady"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_generated_at)
        ; Schema.field "totalCalls"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_usage.total_calls)
        ; Schema.field "distinctToolsCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              List.length r.dt_usage.by_tool)
        ; Schema.field "registeredCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_usage.registered_count)
        ; Schema.field "neverCalledCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              List.length r.dt_usage.never_called)
        ; Schema.field "toolDistribution"
            ~typ:(Schema.non_null tool_distribution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_usage.distribution)
        ; Schema.field "catalogUsage"
            ~typ:(Schema.non_null catalog_usage_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_usage)
        ; Schema.field "tools"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null inventory_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_tools)
        ; Schema.field "usageByTool"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null usage_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_usage.by_tool)
        ; Schema.field "neverCalled"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null named_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_usage.never_called)
        ; Schema.field "effectiveKeeperSurface"
            ~typ:effective_surface_typ
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              Option.map
                (function
                  | Surface_available a -> surface_as_available a
                  | Surface_unavailable u -> surface_as_unavailable u)
                r.dt_effective_keeper_surface)
        ; Schema.field "volumeGcSummary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_volume_gc_summary)
        ; Schema.field "keeperCleanupSummary"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_keeper_cleanup_summary)
        ]
  in
  let tools_warming_typ =
    Schema.obj "DashboardToolsWarming"
      ~fields:
        [ Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : dashboard_tools_warming_view) ->
              w.dtw_generated_at)
        ; Schema.field "staleReason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (w : dashboard_tools_warming_view) ->
              w.dtw_stale_reason)
        ; Schema.field "effectiveKeeperSurface"
            ~typ:effective_surface_typ
            ~args:Arg.[]
            ~resolve:(fun _ (w : dashboard_tools_warming_view) ->
              Option.map
                (function
                  | Surface_available a -> surface_as_available a
                  | Surface_unavailable u -> surface_as_unavailable u)
                w.dtw_effective_keeper_surface)
        ]
  in
  let tools_result_typ : (ctx, [ `DashboardToolsResult ]) Schema.abstract_typ =
    Schema.union "DashboardToolsResult"
  in
  let tools_as_ready = Schema.add_type tools_result_typ tools_ready_typ in
  let tools_as_warming = Schema.add_type tools_result_typ tools_warming_typ in
  let utilization_unit_typ =
    Schema.enum "ProviderUsageUtilizationUnit"
      ~values:
        (List.map
           (fun v -> Schema.enum_value (utilization_unit_name v) ~value:v)
           all_of_utilization_unit)
  in
  let reported_no_windows_typ =
    Schema.obj "ProviderUsageReportedNoWindows"
      ~fields:
        [ Schema.field "scopeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : reported_no_windows_view) -> r.rnw_scope_id)
        ; Schema.field "observedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : reported_no_windows_view) -> r.rnw_observed_at)
        ]
  in
  let history_point_typ =
    Schema.obj "ProviderUsageHistoryPoint"
      ~fields:
        [ Schema.field "scopeId"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_scope_id)
        ; Schema.field "source"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_source)
        ; Schema.field "kind"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_kind)
        ; Schema.field "limitId"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_limit_id)
        ; Schema.field "observedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_observed_at)
        ; Schema.field "resetsAt"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_resets_at)
        ; Schema.field "unit"
            ~typ:(Schema.non_null utilization_unit_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_unit)
        ; Schema.field "value"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_value)
        ; Schema.field "limit"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_limit)
        ; Schema.field "currency"
            ~typ:Schema.string
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_currency)
        ; Schema.field "total"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_total)
        ; Schema.field "remaining"
            ~typ:Schema.float
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_remaining)
        ; Schema.field "inUse"
            ~typ:Schema.bool
            ~args:Arg.[]
            ~resolve:(fun _ (p : history_point_view) -> p.hp_in_use)
        ]
  in
  let history_ready_typ =
    Schema.obj "ProviderUsageHistoryReady"
      ~fields:
        [ Schema.field "days"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) -> h.puh_days)
        ; Schema.field "generatedAt"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) ->
              h.puh_generated_at)
        ; Schema.field "sampling"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) ->
              h.puh_sampling)
        ; Schema.field "unreadableReports"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) ->
              h.puh_unreadable_reports)
        ; Schema.field "reportedNoWindows"
            ~typ:
              (Schema.non_null
                 (Schema.list (Schema.non_null reported_no_windows_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) ->
              h.puh_reported_no_windows)
        ; Schema.field "points"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null history_point_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (h : provider_usage_history_ready_view) ->
              h.puh_points)
        ]
  in
  let history_unavailable_typ =
    Schema.obj "ProviderUsageHistoryUnavailable"
      ~fields:
        [ Schema.field "reason"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (reason : string) -> reason)
        ]
  in
  let history_result_typ :
      (ctx, [ `ProviderUsageHistoryResult ]) Schema.abstract_typ =
    Schema.union "ProviderUsageHistoryResult"
  in
  let history_as_ready = Schema.add_type history_result_typ history_ready_typ in
  let history_as_unavailable =
    Schema.add_type history_result_typ history_unavailable_typ
  in
  [ Schema.io_field "dashboardTools"
      ~typ:(Schema.non_null tools_result_typ)
      ~args:Arg.[ Arg.arg "keeper" ~typ:Arg.string ]
      ~resolve:(fun info () keeper ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"dashboardTools"
        in
        let keeper = Option.bind keeper non_blank in
        let* res = read_dashboard_tools ~auth ~keeper in
        match res with
        | Tools_ready view -> Ok (tools_as_ready view)
        | Tools_warming view -> Ok (tools_as_warming view))
  ; Schema.io_field "providerUsageHistory"
      ~typ:(Schema.non_null history_result_typ)
      ~args:Arg.[ Arg.arg "days" ~typ:Arg.int ]
      ~resolve:(fun info () days ->
        let* auth =
          authorize info.ctx ~parent:"Query" ~field:"providerUsageHistory"
        in
        let* days = validate_history_days days in
        match auth.request.history days with
        | History_ready view -> Ok (history_as_ready view)
        | History_unavailable reason -> Ok (history_as_unavailable reason))
  ]

module For_testing = struct
  let with_published_tools_reader reader f =
    let prev = Atomic.get published_tools_reader in
    Atomic.set published_tools_reader reader;
    Atomic.set tools_decode_memo None;
    Fun.protect
      ~finally:(fun () ->
        Atomic.set published_tools_reader prev;
        Atomic.set tools_decode_memo None)
      f

  let with_provider_usage_history_reader reader f =
    let prev = Atomic.get provider_usage_history_reader in
    Atomic.set provider_usage_history_reader reader;
    Fun.protect
      ~finally:(fun () -> Atomic.set provider_usage_history_reader prev)
      f

  let with_lane_addon_exported_tools_reader reader f =
    let prev = Atomic.get lane_addon_exported_tools_reader in
    Atomic.set lane_addon_exported_tools_reader reader;
    Fun.protect
      ~finally:(fun () -> Atomic.set lane_addon_exported_tools_reader prev)
      f

  let reset_caches () =
    Atomic.set tools_decode_memo None;
    Standalone_history.reset ()
end
