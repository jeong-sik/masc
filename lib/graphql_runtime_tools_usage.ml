module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module Usage = Runtime_provider_usage_window
module Kept = Dated_jsonl_kept_days
open Result.Syntax

type authorized =
  { config : Workspace.config
  ; caller : Auth_gate.authenticated
  ; authz_state : Authz_state.t option
  }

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

type tool_distribution_view =
  { dist_total : int
  ; dist_public_count : int
  ; dist_visible : int
  ; dist_hidden : int
  }

type catalog_usage_view =
  { cu_visible_total : int
  ; cu_visible_called : int
  ; cu_visible_without_observed_call : int
  ; cu_hidden_called : int
  ; cu_outside_catalog_called : int
  }

type tool_inventory_entry_view =
  { ti_name : string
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
  }

type tool_usage_row_view =
  { tu_name : string
  ; tu_public_names : string list
  ; tu_call_count : int
  ; tu_success_count : int
  ; tu_deferred_count : int
  ; tu_failure_count : int
  ; tu_p50_ms : float
  ; tu_p95_ms : float
  ; tu_p99_ms : float
  ; tu_mean_ms : float
  }

type tool_named_entry_view =
  { tn_name : string
  ; tn_public_names : string list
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
  ; dt_total_calls : int
  ; dt_distinct_tools_called : int
  ; dt_registered_count : int
  ; dt_never_called_count : int
  ; dt_tool_distribution : tool_distribution_view
  ; dt_catalog_usage : catalog_usage_view
  ; dt_tools : tool_inventory_entry_view list
  ; dt_usage_by_tool : tool_usage_row_view list
  ; dt_never_called : tool_named_entry_view list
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

let decode_inventory_entry json =
  match opt_nonblank_string "name" json with
  | None -> None
  | Some ti_name ->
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
      Some
        { ti_name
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
        }

let decode_usage_row json =
  match opt_nonblank_string "name" json with
  | None -> None
  | Some tu_name ->
      Some
        { tu_name
        ; tu_public_names = opt_string_list "public_names" json
        ; tu_call_count = max 0 (Option.value ~default:0 (opt_int "call_count" json))
        ; tu_success_count =
            max 0 (Option.value ~default:0 (opt_int "success_count" json))
        ; tu_deferred_count =
            max 0 (Option.value ~default:0 (opt_int "deferred_count" json))
        ; tu_failure_count =
            max 0 (Option.value ~default:0 (opt_int "failure_count" json))
        ; tu_p50_ms = Option.value ~default:0.0 (opt_finite_float "p50_ms" json)
        ; tu_p95_ms = Option.value ~default:0.0 (opt_finite_float "p95_ms" json)
        ; tu_p99_ms = Option.value ~default:0.0 (opt_finite_float "p99_ms" json)
        ; tu_mean_ms = Option.value ~default:0.0 (opt_finite_float "mean_ms" json)
        }

let decode_named_entry json =
  match opt_nonblank_string "name" json with
  | None -> None
  | Some tn_name ->
      Some { tn_name; tn_public_names = opt_string_list "public_names" json }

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

let decode_dashboard_tools_json ~effective_keeper_surface json =
  let generated_at =
    Option.value ~default:(Masc_domain.now_iso ())
      (opt_nonblank_string "generated_at" json)
  in
  let is_warming = Option.value ~default:false (opt_bool "is_warming" json) in
  if is_warming then
    let stale_reason =
      Option.value ~default:"warming" (opt_nonblank_string "stale_reason" json)
    in
    Tools_warming
      { dtw_generated_at = generated_at
      ; dtw_stale_reason = stale_reason
      ; dtw_effective_keeper_surface = effective_keeper_surface
      }
  else
    let inv = opt_assoc "tool_inventory" json in
    let usage = opt_assoc "tool_usage" json in
    let dt_tools =
      match inv with
      | Some obj -> List.filter_map decode_inventory_entry (opt_list "tools" obj)
      | None -> []
    in
    let dt_usage_by_tool =
      match usage with
      | Some obj -> List.filter_map decode_usage_row (opt_list "by_tool" obj)
      | None -> []
    in
    let dt_never_called =
      match usage with
      | Some obj -> List.filter_map decode_named_entry (opt_list "never_called" obj)
      | None -> []
    in
    let dt_total_calls =
      match usage with
      | Some obj -> max 0 (Option.value ~default:0 (opt_int "total_calls" obj))
      | None -> 0
    in
    let dt_distinct_tools_called =
      match usage with
      | Some obj ->
          max 0
            (Option.value
               ~default:(List.length dt_usage_by_tool)
               (opt_int "distinct_tools_called" obj))
      | None -> List.length dt_usage_by_tool
    in
    let dt_registered_count =
      match usage with
      | Some obj ->
          max 0
            (Option.value ~default:(List.length dt_tools)
               (opt_int "registered_count" obj))
      | None -> List.length dt_tools
    in
    let dt_never_called_count =
      match usage with
      | Some obj ->
          max 0
            (Option.value
               ~default:(List.length dt_never_called)
               (opt_int "never_called_count" obj))
      | None -> List.length dt_never_called
    in
    let dt_tool_distribution =
      match Option.bind usage (opt_assoc "tool_distribution") with
      | Some dist ->
          { dist_total = max 0 (Option.value ~default:0 (opt_int "total" dist))
          ; dist_public_count =
              max 0 (Option.value ~default:0 (opt_int "public" dist))
          ; dist_visible = max 0 (Option.value ~default:0 (opt_int "visible" dist))
          ; dist_hidden = max 0 (Option.value ~default:0 (opt_int "hidden" dist))
          }
      | None ->
          { dist_total = List.length dt_tools
          ; dist_public_count = 0
          ; dist_visible = List.length dt_tools
          ; dist_hidden = 0
          }
    in
    let dt_catalog_usage =
      match Option.bind usage (opt_assoc "catalog_usage") with
      | Some cu ->
          { cu_visible_total =
              max 0 (Option.value ~default:0 (opt_int "visible_total" cu))
          ; cu_visible_called =
              max 0 (Option.value ~default:0 (opt_int "visible_called" cu))
          ; cu_visible_without_observed_call =
              max 0
                (Option.value ~default:0
                   (opt_int "visible_without_observed_call" cu))
          ; cu_hidden_called =
              max 0 (Option.value ~default:0 (opt_int "hidden_called" cu))
          ; cu_outside_catalog_called =
              max 0 (Option.value ~default:0 (opt_int "outside_catalog_called" cu))
          }
      | None ->
          { cu_visible_total = dt_tool_distribution.dist_visible
          ; cu_visible_called = 0
          ; cu_visible_without_observed_call = dt_never_called_count
          ; cu_hidden_called = 0
          ; cu_outside_catalog_called = 0
          }
    in
    let dt_volume_gc_summary =
      summary_of_envelope_obj json
        [ "sandbox_volume_gc_report"; "volume_gc_periodic" ]
    in
    let dt_keeper_cleanup_summary =
      summary_of_envelope_obj json [ "keeper_cleanup"; "keeper_cleanup_status" ]
    in
    Tools_ready
      { dt_generated_at = generated_at
      ; dt_total_calls
      ; dt_distinct_tools_called
      ; dt_registered_count
      ; dt_never_called_count
      ; dt_tool_distribution
      ; dt_catalog_usage
      ; dt_tools
      ; dt_usage_by_tool
      ; dt_never_called
      ; dt_effective_keeper_surface = effective_keeper_surface
      ; dt_volume_gc_summary
      ; dt_keeper_cleanup_summary
      }

(* Physical-identity memoization of the published server tools JSON so warm
   requests perform zero JSON decoding or allocation beyond the response. *)
let tools_decode_memo : (Yojson.Safe.t * dashboard_tools_result) option Atomic.t =
  Atomic.make None

let decode_published_tools_memoized json =
  match Atomic.get tools_decode_memo with
  | Some (prev_json, prev_result) when prev_json == json -> prev_result
  | Some _ | None ->
      let decoded =
        decode_dashboard_tools_json ~effective_keeper_surface:None json
      in
      Atomic.set tools_decode_memo (Some (json, decoded));
      decoded

let compute_standalone_tools_json ~config =
  let ctx : Tool_misc.context =
    { config
    ; agent_name = "dashboard"
    ; help_schemas = Config.raw_all_tool_schemas
    }
  in
  let inventory = Tool_misc.tool_inventory_json ctx ~include_hidden:true in
  let usage =
    Tool_unified.summary_report
      ~public_names:Keeper_tool_descriptor_resolution.public_names_for_internal ()
  in
  `Assoc
    [ ("generated_at", `String (Masc_domain.now_iso ()))
    ; ("tool_inventory", inventory)
    ; ("tool_usage", usage)
    ]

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

let read_dashboard_tools ~(auth : authorized) ~keeper =
  let config = auth.config in
  let* keeper =
    match keeper with
    | None -> Ok None
    | Some keeper_name ->
        let* () = check_keeper_surface_access ~auth ~keeper_name in
        Ok (Some keeper_name)
  in
  let published_json =
    Option.bind (Atomic.get published_tools_reader) (fun reader -> reader config)
  in
  match keeper, published_json with
  | None, Some json ->
      (* Wait-free warm path: immutable server snapshot, memoized by identity. *)
      Ok (decode_published_tools_memoized json)
  | Some keeper_name, Some json ->
      let surface =
        Domain_pool_ref.submit_io_or_inline
          ~name:"Graphql_runtime_tools_usage.effectiveKeeperSurface" (fun () ->
            Keeper_effective_tool_surface.resolve ~config ~keeper_name
            |> effective_keeper_surface_of_outcome)
      in
      Ok
        (decode_dashboard_tools_json
           ~effective_keeper_surface:(Some surface) json)
  | _, None ->
      let result =
        Domain_pool_ref.submit_io_or_inline
          ~name:"Graphql_runtime_tools_usage.dashboardTools" (fun () ->
            let json = compute_standalone_tools_json ~config in
            let effective_keeper_surface =
              Option.map
                (fun keeper_name ->
                  Keeper_effective_tool_surface.resolve ~config ~keeper_name
                  |> effective_keeper_surface_of_outcome)
                keeper
            in
            decode_dashboard_tools_json ~effective_keeper_surface json)
      in
      Ok result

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

(* Standalone incremental Dated_jsonl_kept_days projection when masc.server's
   reader hook is not installed (e.g., offline library tests). Mirrors
   Server_provider_usage_history's daily sampling and incremental day-file
   caching so repeated reads never rescan historical files. *)
module Standalone_history = struct
  type snapshot_state =
    | Reported
    | Reported_no_windows

  type snapshot =
    { snap_observed_at : float
    ; snap_state : snapshot_state
    }

  type stored_point =
    { sp_scope_id : string
    ; sp_source : string
    ; sp_kind : string
    ; sp_limit_id : string option
    ; sp_observed_at : float
    ; sp_resets_at : float option
    ; sp_unit : utilization_unit
    ; sp_value : float option
    ; sp_limit : float option
    ; sp_currency : string option
    ; sp_total : float option
    ; sp_remaining : float option
    ; sp_in_use : bool option
    ; sp_retracted : bool
    }

  module Source_day = struct
    type t =
      { scope_id : string
      ; source : string
      ; day : string
      }

    let compare a b =
      compare (a.scope_id, a.source, a.day) (b.scope_id, b.source, b.day)
  end

  module Window_key = struct
    type t = string * string option

    let compare (ka, la) (kb, lb) =
      let c = String.compare ka kb in
      if c <> 0 then c else Option.compare String.compare la lb
  end

  module Scope_day = struct
    type t =
      { scope_id : string
      ; day : string
      }

    let compare a b = compare (a.scope_id, a.day) (b.scope_id, b.day)
  end

  module Display_day = struct
    type t = Scope_day.t * Window_key.t

    let compare (da, wa) (db, wb) =
      match Scope_day.compare da db with
      | 0 -> Window_key.compare wa wb
      | order -> order
  end

  module Source_day_map = Map.Make (Source_day)
  module Window_map = Map.Make (Window_key)
  module Display_day_map = Map.Make (Display_day)
  module Scope_day_map = Map.Make (Scope_day)
  module Scope_day_set = Set.Make (Scope_day)

  type source_day =
    { sd_snapshot : snapshot option
    ; sd_windows : stored_point Window_map.t
    }

  type projection =
    { pr_since_at : float
    ; pr_now : float
    ; pr_sources : source_day Source_day_map.t
    ; pr_unreadable : int
    }

  let create ~since_at ~now =
    { pr_since_at = since_at
    ; pr_now = now
    ; pr_sources = Source_day_map.empty
    ; pr_unreadable = 0
    }

  let unbounded () =
    create ~since_at:Float.neg_infinity ~now:Float.infinity

  let in_window p observed_at =
    observed_at >= p.pr_since_at && observed_at <= p.pr_now

  let update_source_day p key f =
    let prev =
      match Source_day_map.find_opt key p.pr_sources with
      | Some held -> held
      | None -> { sd_snapshot = None; sd_windows = Window_map.empty }
    in
    { p with pr_sources = Source_day_map.add key (f prev) p.pr_sources }

  let decode_stored_point json =
    match opt_string "unit" json with
    | Some "credit_retracted" ->
        let* sp_scope_id =
          match opt_nonblank_string "scope_id" json with
          | Some s -> Ok s
          | None -> Error "missing scope_id"
        in
        let* sp_source =
          match opt_nonblank_string "source" json with
          | Some s -> Ok s
          | None -> Error "missing source"
        in
        let* sp_kind =
          match opt_nonblank_string "kind" json with
          | Some s -> Ok s
          | None -> Error "missing kind"
        in
        let* sp_observed_at =
          match opt_finite_float "observed_at" json with
          | Some f -> Ok f
          | None -> Error "missing observed_at"
        in
        Ok
          { sp_scope_id
          ; sp_source
          ; sp_kind
          ; sp_limit_id = opt_nonblank_string "limit_id" json
          ; sp_observed_at
          ; sp_resets_at = opt_finite_float "resets_at" json
          ; sp_unit = Puu_credit_unlimited
          ; sp_value = None
          ; sp_limit = None
          ; sp_currency = None
          ; sp_total = None
          ; sp_remaining = None
          ; sp_in_use = None
          ; sp_retracted = true
          }
    | Some _ | None ->
        let* pt = decode_history_point json in
        Ok
          { sp_scope_id = pt.hp_scope_id
          ; sp_source = pt.hp_source
          ; sp_kind = pt.hp_kind
          ; sp_limit_id = pt.hp_limit_id
          ; sp_observed_at = pt.hp_observed_at
          ; sp_resets_at = pt.hp_resets_at
          ; sp_unit = pt.hp_unit
          ; sp_value = pt.hp_value
          ; sp_limit = pt.hp_limit
          ; sp_currency = pt.hp_currency
          ; sp_total = pt.hp_total
          ; sp_remaining = pt.hp_remaining
          ; sp_in_use = pt.hp_in_use
          ; sp_retracted = false
          }

  let consume_item p json =
    match opt_string "record" json with
    | Some "complete_snapshot" -> (
        match
          opt_nonblank_string "scope_id" json,
          opt_nonblank_string "source" json,
          opt_finite_float "observed_at" json
        with
        | Some scope_id, Some source, Some observed_at ->
            let state =
              match opt_string "state" json with
              | Some "reported_no_windows" -> Ok Reported_no_windows
              | Some "reported" | None -> Ok Reported
              | Some _ -> Error ()
            in
            (match state with
             | Error () -> { p with pr_unreadable = p.pr_unreadable + 1 }
             | Ok snap_state ->
                 if not (in_window p observed_at) then p
                 else
                   let day = Log.format_utc_date_of observed_at in
                   let key = { Source_day.scope_id; source; day } in
                   update_source_day p key (fun held ->
                     match held.sd_snapshot with
                     | Some prev when prev.snap_observed_at >= observed_at ->
                         held
                     | Some _ | None ->
                         { held with
                           sd_snapshot =
                             Some { snap_observed_at = observed_at; snap_state }
                         }))
        | _ -> { p with pr_unreadable = p.pr_unreadable + 1 })
    | Some _ -> { p with pr_unreadable = p.pr_unreadable + 1 }
    | None -> (
        match decode_stored_point json with
        | Error _ -> { p with pr_unreadable = p.pr_unreadable + 1 }
        | Ok pt ->
            if not (in_window p pt.sp_observed_at) then p
            else
              let day = Log.format_utc_date_of pt.sp_observed_at in
              let key =
                { Source_day.scope_id = pt.sp_scope_id
                ; source = pt.sp_source
                ; day
                }
              in
              update_source_day p key (fun held ->
                let wkey = (pt.sp_kind, pt.sp_limit_id) in
                match Window_map.find_opt wkey held.sd_windows with
                | Some prev when prev.sp_observed_at >= pt.sp_observed_at -> held
                | Some _ | None ->
                    { held with
                      sd_windows = Window_map.add wkey pt held.sd_windows
                    }))

  let consume p = function
    | Dated_jsonl.Malformed_json _ ->
        { p with pr_unreadable = p.pr_unreadable + 1 }
    | Dated_jsonl.Parsed (`List items) ->
        List.fold_left consume_item p items
    | Dated_jsonl.Parsed _ ->
        { p with pr_unreadable = p.pr_unreadable + 1 }

  let absorb p kept =
    let p = { p with pr_unreadable = p.pr_unreadable + kept.pr_unreadable } in
    Source_day_map.fold
      (fun key held p ->
        let p =
          match held.sd_snapshot with
          | Some snap when in_window p snap.snap_observed_at ->
              update_source_day p key (fun cur ->
                match cur.sd_snapshot with
                | Some prev when prev.snap_observed_at >= snap.snap_observed_at ->
                    cur
                | Some _ | None -> { cur with sd_snapshot = Some snap })
          | Some _ | None -> p
        in
        Window_map.fold
          (fun wkey pt p ->
            if not (in_window p pt.sp_observed_at) then p
            else
              update_source_day p key (fun cur ->
                match Window_map.find_opt wkey cur.sd_windows with
                | Some prev when prev.sp_observed_at >= pt.sp_observed_at -> cur
                | Some _ | None ->
                    { cur with
                      sd_windows = Window_map.add wkey pt cur.sd_windows
                    }))
          held.sd_windows p)
      kept.pr_sources p

  let kept_tbl : (string, projection Kept.t) Hashtbl.t = Hashtbl.create 4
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
        Kept.refresh store ~days:widest_days ~init:(unbounded ()) ~f:consume prev
      with
      | Error _ ->
          History_unavailable "provider usage history store unavailable"
      | Ok files ->
          Stdlib.Mutex.protect kept_mu (fun () ->
            Hashtbl.replace kept_tbl config.Workspace.base_path files);
          let since_at = window_start ~now ~days in
          let proj =
            Kept.fold files ~init:(create ~since_at ~now)
              ~f:(fun acc (day : Kept.day) file ->
                if day.starts_at >= since_at then absorb acc file else acc)
          in
          let daily =
            Source_day_map.fold
              (fun (sd : Source_day.t) held acc ->
                Window_map.fold
                  (fun wkey pt acc ->
                    match held.sd_snapshot with
                    | Some snap when pt.sp_observed_at < snap.snap_observed_at ->
                        acc
                    | Some _ | None ->
                        let day =
                          { Scope_day.scope_id = sd.scope_id; day = sd.day }
                        in
                        let key = (day, wkey) in
                        match Display_day_map.find_opt key acc with
                        | Some prev
                          when compare (prev.sp_observed_at, prev.sp_source)
                                 (pt.sp_observed_at, pt.sp_source)
                               >= 0 ->
                            acc
                        | Some _ | None -> Display_day_map.add key pt acc)
                  held.sd_windows acc)
              proj.pr_sources Display_day_map.empty
          in
          let reported_days =
            Display_day_map.fold
              (fun (day, _) _ set -> Scope_day_set.add day set)
              daily Scope_day_set.empty
          in
          let empty_days =
            Source_day_map.fold
              (fun (sd : Source_day.t) held acc ->
                match held.sd_snapshot with
                | None | Some { snap_state = Reported; _ } -> acc
                | Some { snap_observed_at; snap_state = Reported_no_windows } ->
                    let day =
                      { Scope_day.scope_id = sd.scope_id; day = sd.day }
                    in
                    if Scope_day_set.mem day reported_days then acc
                    else
                      match Scope_day_map.find_opt day acc with
                      | Some prev when prev >= snap_observed_at -> acc
                      | Some _ | None ->
                          Scope_day_map.add day snap_observed_at acc)
              proj.pr_sources Scope_day_map.empty
          in
          let puh_reported_no_windows =
            Scope_day_map.fold
              (fun (day : Scope_day.t) observed_at rows ->
                { rnw_scope_id = day.scope_id; rnw_observed_at = observed_at }
                :: rows)
              empty_days []
            |> List.sort (fun a b ->
                   let c = String.compare a.rnw_scope_id b.rnw_scope_id in
                   if c <> 0 then c
                   else Float.compare a.rnw_observed_at b.rnw_observed_at)
          in
          let puh_points =
            Display_day_map.fold
              (fun _ pt acc -> if pt.sp_retracted then acc else pt :: acc)
              daily []
            |> List.sort (fun a b ->
                   let c = String.compare a.sp_scope_id b.sp_scope_id in
                   if c <> 0 then c
                   else
                     let c = String.compare a.sp_kind b.sp_kind in
                     if c <> 0 then c
                     else
                       let c =
                         Option.compare String.compare a.sp_limit_id
                           b.sp_limit_id
                       in
                       if c <> 0 then c
                       else Float.compare a.sp_observed_at b.sp_observed_at)
            |> List.map (fun pt ->
                   { hp_scope_id = pt.sp_scope_id
                   ; hp_source = pt.sp_source
                   ; hp_kind = pt.sp_kind
                   ; hp_limit_id = pt.sp_limit_id
                   ; hp_observed_at = pt.sp_observed_at
                   ; hp_resets_at = pt.sp_resets_at
                   ; hp_unit = pt.sp_unit
                   ; hp_value = pt.sp_value
                   ; hp_limit = pt.sp_limit
                   ; hp_currency = pt.sp_currency
                   ; hp_total = pt.sp_total
                   ; hp_remaining = pt.sp_remaining
                   ; hp_in_use = pt.sp_in_use
                   })
          in
          History_ready
            { puh_days = days
            ; puh_generated_at = now
            ; puh_sampling = "latest_provider_report_per_utc_day"
            ; puh_unreadable_reports = proj.pr_unreadable
            ; puh_reported_no_windows
            ; puh_points
            }
end

let read_provider_usage_history ~config ~days =
  let now = Time_compat.now () in
  Domain_pool_ref.submit_io_or_inline
    ~name:"Graphql_runtime_tools_usage.providerUsageHistory" (fun () ->
      match Atomic.get provider_usage_history_reader with
      | Some reader -> (
          match reader config ~now ~days with
          | Ok json -> decode_provider_usage_history_json ~days json
          | Error reason -> History_unavailable reason)
      | None -> Standalone_history.read ~config ~now ~days)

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
            ~resolve:(fun _ (d : tool_distribution_view) -> d.dist_total)
        ; Schema.field "publicCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : tool_distribution_view) -> d.dist_public_count)
        ; Schema.field "visible"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : tool_distribution_view) -> d.dist_visible)
        ; Schema.field "hidden"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (d : tool_distribution_view) -> d.dist_hidden)
        ]
  in
  let catalog_usage_typ =
    Schema.obj "DashboardToolCatalogUsage"
      ~fields:
        [ Schema.field "visibleTotal"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : catalog_usage_view) -> c.cu_visible_total)
        ; Schema.field "visibleCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : catalog_usage_view) -> c.cu_visible_called)
        ; Schema.field "visibleWithoutObservedCall"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : catalog_usage_view) ->
              c.cu_visible_without_observed_call)
        ; Schema.field "hiddenCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : catalog_usage_view) -> c.cu_hidden_called)
        ; Schema.field "outsideCatalogCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (c : catalog_usage_view) ->
              c.cu_outside_catalog_called)
        ]
  in
  let inventory_entry_typ =
    Schema.obj "DashboardToolInventoryEntry"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (e : tool_inventory_entry_view) -> e.ti_name)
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
        ]
  in
  let usage_row_typ =
    Schema.obj "DashboardToolUsageRow"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_name)
        ; Schema.field "publicNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_public_names)
        ; Schema.field "callCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_call_count)
        ; Schema.field "successCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_success_count)
        ; Schema.field "deferredCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_deferred_count)
        ; Schema.field "failureCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_failure_count)
        ; Schema.field "p50Ms"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_p50_ms)
        ; Schema.field "p95Ms"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_p95_ms)
        ; Schema.field "p99Ms"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_p99_ms)
        ; Schema.field "meanMs"
            ~typ:(Schema.non_null Schema.float)
            ~args:Arg.[]
            ~resolve:(fun _ (r : tool_usage_row_view) -> r.tu_mean_ms)
        ]
  in
  let named_entry_typ =
    Schema.obj "DashboardToolNamedEntry"
      ~fields:
        [ Schema.field "name"
            ~typ:(Schema.non_null Schema.string)
            ~args:Arg.[]
            ~resolve:(fun _ (n : tool_named_entry_view) -> n.tn_name)
        ; Schema.field "publicNames"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null Schema.string)))
            ~args:Arg.[]
            ~resolve:(fun _ (n : tool_named_entry_view) -> n.tn_public_names)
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
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_total_calls)
        ; Schema.field "distinctToolsCalled"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_distinct_tools_called)
        ; Schema.field "registeredCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_registered_count)
        ; Schema.field "neverCalledCount"
            ~typ:(Schema.non_null Schema.int)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_never_called_count)
        ; Schema.field "toolDistribution"
            ~typ:(Schema.non_null tool_distribution_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_tool_distribution)
        ; Schema.field "catalogUsage"
            ~typ:(Schema.non_null catalog_usage_typ)
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_catalog_usage)
        ; Schema.field "tools"
            ~typ:
              (Schema.non_null (Schema.list (Schema.non_null inventory_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_tools)
        ; Schema.field "usageByTool"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null usage_row_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) ->
              r.dt_usage_by_tool)
        ; Schema.field "neverCalled"
            ~typ:(Schema.non_null (Schema.list (Schema.non_null named_entry_typ)))
            ~args:Arg.[]
            ~resolve:(fun _ (r : dashboard_tools_ready_view) -> r.dt_never_called)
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
        match read_provider_usage_history ~config:auth.config ~days with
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

  let reset_caches () =
    Atomic.set tools_decode_memo None;
    Standalone_history.reset ()
end
