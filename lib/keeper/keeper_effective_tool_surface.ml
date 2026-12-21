open Result.Syntax

type tool_origin =
  | Descriptor
  | Instruction_skill

type tool =
  { name : string
  ; origin : tool_origin
  }

type tool_delivery =
  | Tools_delivered
  | Tools_suppressed_runtime_unsupported

type skill_load_reason =
  | Catalog_default
  | Keeper_profile

type projection_basis =
  | Computed_current

type t =
  { projection_basis : projection_basis
  ; keeper_name : string
  ; runtime_id : string
  ; official_client_kind : string
  ; tool_delivery : tool_delivery
  ; native_posture : Runtime_native_tools.posture option
  ; masc_enabled : bool
  ; skill_names : string list option
  ; tool_deny : string list
  ; unavailable_skill_names : Keeper_skill_catalog.configured_name_unavailable list
  ; current_task_id : string option
  ; skill_snapshot_revision : Skill_catalog_snapshot.snapshot_revision
  ; skill_resource_read_max_bytes : int option
  ; instruction_skills : Skill_reference.t list
  ; skill_profiles : Keeper_skill_observability.profile list
  ; skill_load_reasons : (Skill_reference.t * skill_load_reason list) list
  ; tool_surface_bytes : int
  ; skill_tool_surface_bytes : int
  ; skill_discovery_bytes : int
  ; skill_body_bytes : int
        (* Documents the catalog could not read, by the directory they were
           found in. They are here because this is the surface that answers
           "what can this Keeper call": a skill that was left out is absent
           from that answer, and absence with no reason beside it reads as a
           skill that was never written. *)
  ; lane_addon_conflicts : Lane_addon_tool_export.conflict list
  ; lane_addon_unready : Lane_addon_unready.t list
        (* Visible installations whose tools are missing from [tools] because
           they cannot serve now, with why. *)
  ; skills_left_out : string list
  ; tools : tool list
  ; tool_surface_sha256 : string option
  }

type unavailable =
  { keeper_name : string
  ; reason : string
  ; detail : string
  }

type outcome =
  | Available of t
  | Unavailable of unavailable

type projection_error =
  | Tool_schema_error of Tool_bridge.schema_error

let projection_error_to_string = function
  | Tool_schema_error error -> Tool_bridge.schema_error_to_string error

let rec collect_rows = function
  | [] -> Ok []
  | row :: rest ->
    Result.bind (Result.map_error (fun error -> Tool_schema_error error) row) (fun row ->
      Result.map (fun rows -> row :: rows) (collect_rows rest))

let client_kind (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ -> "agent_core"
  | Runtime_execution.Codex_app_server _ -> "codex"
  | Runtime_execution.Claude_code _ -> "claude_code"
  | Runtime_execution.Acp _ -> "acp"
;;

let descriptor_schema_tool (descriptor : Keeper_tool_descriptor.t) name =
  Tool_bridge.agent_core_tool_of_masc_with_execution_env
    ~name
    ~description:descriptor.description
    ~input_schema:descriptor.input_schema
    (fun _ _ -> invalid_arg "schema-only Keeper tool cannot execute")
;;

let descriptor_rows descriptors =
  List.concat_map
    (fun (descriptor : Keeper_tool_descriptor.t) ->
       List.map
         (fun name ->
            Result.map (fun tool -> { name; origin = Descriptor }, tool)
              (descriptor_schema_tool descriptor name))
         (Keeper_tool_descriptor.keeper_model_names descriptor))
    descriptors
;;

let project
      ~masc_enabled
      ~lane_addon_conflicts
      ~lane_addon_unready
      ~lane_addon_exports
      ~keeper_name
      ~runtime_id
      ~skills_left_out
      ~official_client_kind
      ~tool_delivery
      ~native_posture
      ~tool_deny
      ~sandbox_profile
      ~skill_names
      ~current_task_id
      ~(tool_authority : Keeper_turn_tool_authority.t option)
      ~skill_snapshot
  =
  let tool_descriptors = match tool_authority with
    | Some authority -> authority.Keeper_turn_tool_authority.descriptors
    | None -> Keeper_tool_descriptor.all_descriptors ()
        @ List.map Keeper_lane_addon_descriptor.create lane_addon_exports in
  let skill_resource_read_max_bytes =
    match Skill_catalog_snapshot.config_state skill_snapshot with
    | Configured { config; _ } ->
      Option.map
        Skill_source_config.resource_read_max_bytes_to_int
        config.resource_read_max_bytes
    | Config_rejected _ | Config_unreadable _ -> None
  in
  let preparation =
    Keeper_turn_tool_authority.bind ~descriptors:tool_descriptors
      ~snapshot:skill_snapshot tool_authority
  in
    let global_skill_catalog = preparation.catalog in
    let projection_diagnostics = preparation.diagnostics in
    let capability_surface =
      Keeper_capability_surface.create_with_descriptors_policy
        ~masc_enabled
        ~tool_descriptors
        ~tool_deny
        ~sandbox_profile
        ~skill_names
        ~global_skill_catalog
        ~skill_inventory:preparation.inventory
    in
    let descriptors = Keeper_capability_surface.descriptors capability_surface in
    let turn_skill_projection =
      Keeper_capability_surface.skill_projection capability_surface
    in
    let skill_catalog = Keeper_capability_surface.skill_catalog capability_surface in
    let readable_instruction_skills =
      Keeper_instruction_skill.instruction_skills_of_catalog skill_catalog
    in
    let instruction_skills =
      List.map
        (fun (skill : Keeper_instruction_skill.instruction_skill) ->
           skill.reference)
        readable_instruction_skills
    in
    let instruction_rows =
      if not masc_enabled
      then []
      else
        match
          Keeper_instruction_skill.listing
            ~available_list:
              (Keeper_capability_surface.skill_available_list capability_surface)
            readable_instruction_skills
        with
        | Ok None -> []
        | Ok (Some (available_list, skills)) ->
          let schema_tool =
            Keeper_instruction_skill.instruction_skill_schema_tool
              ~available_list
              ~instruction_skills:skills
          in
          [ Result.map (fun (tool : Agent_core.Tool.t) ->
              { name = tool.schema.name; origin = Instruction_skill }, tool) schema_tool ]
        | Error error -> [ Error error ]
    in
    let* rows =
      collect_rows (descriptor_rows descriptors @ instruction_rows)
    in
    let instruction_skills, tools, schema_tools =
      match tool_delivery with
      | Tools_delivered -> instruction_skills, List.map fst rows, List.map snd rows
      | Tools_suppressed_runtime_unsupported -> [], [], []
    in
    let skill_profiles =
      match tool_delivery with
      | Tools_delivered -> Keeper_skill_observability.of_catalog skill_catalog
      | Tools_suppressed_runtime_unsupported -> []
    in
    let global_references =
      Keeper_skill_catalog.skills global_skill_catalog
      |> List.filter_map (fun (skill : Keeper_skill_catalog.skill) -> skill.reference)
    in
    let skill_load_reasons =
      List.map
        (fun (profile : Keeper_skill_observability.profile) ->
           let selection_reason =
             match skill_names with
             | Some _ -> [ Keeper_profile ]
             | None ->
               if List.exists (Skill_reference.equal profile.reference) global_references
               then [ Catalog_default ]
               else []
           in
           profile.reference, selection_reason)
        skill_profiles
    in
    let tool_surface_bytes =
      List.fold_left
        (fun total tool ->
           total + Keeper_skill_observability.tool_component_bytes tool)
        0
        schema_tools
    in
    let skill_tool_surface_bytes =
      let is_skill_row = function
        | { origin = Instruction_skill; _ }, _ -> true
        | { origin = Descriptor; _ }, _ -> false
      in
      match tool_delivery with
      | Tools_suppressed_runtime_unsupported -> 0
      | Tools_delivered ->
        rows
        |> List.filter is_skill_row
        |> List.fold_left
             (fun total (_, tool) ->
                total + Keeper_skill_observability.tool_component_bytes tool)
             0
    in
    let skill_body_bytes =
      List.fold_left
        (fun total (profile : Keeper_skill_observability.profile) ->
           total + profile.body_bytes)
        0
        skill_profiles
    in
    let skill_discovery_bytes =
      List.fold_left
        (fun total (profile : Keeper_skill_observability.profile) ->
           total + profile.discovery_bytes)
        0
        skill_profiles
    in
    let tool_surface_sha256 =
      Option.map
        (fun native_posture ->
           Keeper_official_client_session_store.tool_surface_sha256
             ~native_posture
             schema_tools)
        native_posture
    in
    Ok
      { projection_basis = Computed_current
      ; keeper_name
      ; runtime_id
      ; official_client_kind
      ; tool_delivery
      ; native_posture
      ; masc_enabled
      ; skill_names
      ; tool_deny
      ; unavailable_skill_names =
          Keeper_skill_catalog.configured_names_unavailable turn_skill_projection
      ; current_task_id
      ; skill_snapshot_revision =
          Skill_catalog_snapshot.snapshot_revision skill_snapshot
      ; skill_resource_read_max_bytes
      ; instruction_skills
      ; skill_profiles
      ; skill_load_reasons
      ; tool_surface_bytes
      ; skill_tool_surface_bytes
      ; skill_discovery_bytes
      ; skill_body_bytes
        (* Both sides added to this record and neither replaced the other:
           main (#31092) brought the profile and byte fields above, and this
           branch made [skills_left_out] also name what the turn could not
           reach. Keeping one would drop the other's answer. *)
      ; lane_addon_conflicts
      ; lane_addon_unready
      ; skills_left_out =
          skills_left_out
          @ List.map
              (fun (diagnostic : Keeper_skill_catalog.projection_diagnostic) ->
                 Printf.sprintf "%s: %s"
                   (Skill_catalog_snapshot.identity_to_yojson diagnostic.identity
                    |> Yojson.Safe.to_string)
                   (Keeper_skill_catalog.error_to_string diagnostic.error))
              projection_diagnostics
          @ List.map
              Keeper_skill_catalog.turn_unavailable_to_string
              turn_skill_projection.unavailable
      ; tools
      ; tool_surface_sha256
      }
;;

(* No route means no runtime is loaded and the keeper has no assignment. A
   workspace whose model setup is unfinished stays in that state, so the
   answer names what to fix instead of failing the read (#47124). *)
let no_loaded_route () =
  match Runtime_startup_state.get () with
  | Runtime_startup_state.Setup_required reason ->
    "runtime_setup_required", Runtime_startup_state.message reason
  | Runtime_startup_state.Not_initialized | Runtime_startup_state.Available ->
    ( "runtime_not_loaded"
    , "no runtime is loaded and this keeper has no runtime assignment" )
;;

let ordered_candidate_ids_of_route ~keeper_name route =
  let append_unique acc id =
    if List.exists (String.equal id) acc then acc else acc @ [ id ]
  in
  let entry = Runtime.entry_runtime_id_of_route ~keeper_name route in
  let lane_ids =
    match Runtime.resolve_assignment route with
    | `Lane lane ->
      Runtime.lane_walk ~keeper_name ~spill:(Runtime.spill_of_keeper ~keeper_name) lane
      |> Runtime_lane.walk_ids
    | `Unavailable _ | `Missing -> []
  in
  let seed =
    match entry with
    | Some binding -> [ binding ]
    | None ->
      (match lane_ids with
       | _ :: _ -> []
       | [] -> [ route ])
  in
  List.fold_left append_unique seed lane_ids
;;

let resolve_native_posture ~base_path ~keeper_name (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Agent_core _ -> Ok None
  | Runtime_execution.Claude_code _ ->
    Keeper_official_client_host.resolve_native_posture
      ~posture_source:Runtime_native_tools.Declared_on_disk
      ~base_path
      ~keeper_name
      ~client_label:"Claude Code"
      ~default:Runtime_native_tools.claude_code_default
      ~none_supported:true
    |> Result.map Option.some
  | Runtime_execution.Codex_app_server _ ->
    Keeper_official_client_host.resolve_native_posture
      ~posture_source:Runtime_native_tools.Declared_on_disk
      ~base_path
      ~keeper_name
      ~client_label:"Codex"
      ~default:Runtime_native_tools.codex_default
      ~none_supported:false
    |> Result.map Option.some
  | Runtime_execution.Acp config ->
    Keeper_official_client_host.resolve_native_posture
      ~posture_source:Runtime_native_tools.Declared_on_disk
      ~base_path
      ~keeper_name
      ~client_label:("ACP(" ^ Runtime_acp_client.driver_to_string config.driver ^ ")")
      ~default:Runtime_native_tools.Native_none
      ~none_supported:
        (Runtime_execution.own_tools_closed
           (Runtime_execution.own_tools ~measured:None runtime.execution))
    |> Result.map Option.some
;;

let resolve_runtime_and_posture ~base_path ~keeper_name
    ~(profile_defaults : Keeper_types_profile.keeper_profile_defaults) =
  match Keeper_meta_contract.runtime_route_of_keeper_name keeper_name with
  | None -> Error (no_loaded_route ())
  | Some route ->
    (* The assignment is a routing label. A posture belongs to a binding, and
       the binding this keeper opens first is the route's entry candidate — the
       same rule [Keeper_unified_turn_pre_dispatch.build_runtime_execution]
       uses to size the turn. When the workspace requires [native = "none"]
       and the profile allows fallback (unset or explicit ["none"]), skip
       unclosed candidates before calling [resolve_native_posture] so no
       misleading degradation warning/event or gate mutation fires for a
       skipped candidate. *)
    let runtime_not_concrete () =
      Error
        ( "runtime_not_concrete"
        , Printf.sprintf
            "runtime assignment %S resolves to no materialized binding; no exact official-client posture can be projected"
            route )
    in
    let is_unclosed (runtime : Runtime_instance.t) =
      not
        (Runtime_execution.own_tools_closed
           (Runtime_execution.own_tools ~measured:None runtime.execution))
    in
    (match ordered_candidate_ids_of_route ~keeper_name route with
     | [] -> runtime_not_concrete ()
     | head_id :: rest_ids ->
       (match Runtime.get_runtime_by_id head_id with
        | None -> runtime_not_concrete ()
        | Some head_runtime ->
          let profile_allows_fallback =
            match profile_defaults.native_tool_posture with
            | None | Some Runtime_native_tools.Native_none -> true
            | Some
                ( Runtime_native_tools.Native_read
                | Runtime_native_tools.Native_full ) -> false
          in
          let try_head () =
            match resolve_native_posture ~base_path ~keeper_name head_runtime with
            | Ok native_posture -> Ok (head_id, head_runtime, native_posture)
            | Error head_error ->
              Error
                ( "native_posture_rejected"
                , Agent_core.Error.to_string head_error )
          in
          if
            is_unclosed head_runtime
            && profile_allows_fallback
            && Keeper_official_client_host.workspace_requires_native_none ~keeper_name
          then (
            let rec find_fallback = function
              | [] -> try_head ()
              | candidate_id :: remaining ->
                (match Runtime.get_runtime_by_id candidate_id with
                 | None -> find_fallback remaining
                 | Some candidate_runtime ->
                   if is_unclosed candidate_runtime
                   then find_fallback remaining
                   else
                     (match
                        resolve_native_posture
                          ~base_path
                          ~keeper_name
                          candidate_runtime
                      with
                      | Ok native_posture ->
                        Ok (candidate_id, candidate_runtime, native_posture)
                      | Error _ -> find_fallback remaining))
            in
            find_fallback rest_ids)
          else
            try_head ()))
;;

let runtime_tool_delivery (runtime : Runtime_instance.t) =
  match runtime.execution with
  | Runtime_execution.Codex_app_server _ -> Tools_delivered
  | Runtime_execution.Claude_code _
  | Runtime_execution.Acp _
  | Runtime_execution.Agent_core _ ->
    if Runtime_tool_support.declares_tools runtime
    then Tools_delivered
    else Tools_suppressed_runtime_unsupported
;;

let unavailable keeper_name (reason, detail) =
  Unavailable { keeper_name; reason; detail }
;;

let published_skill_snapshot ~base_path =
  match Skill_catalog_snapshot_service.find_workspace_of_base_path ~base_path with
  | Error error ->
    Error
      ( "skill_snapshot_invalid_workspace"
      , Config_dir_resolver.canonical_base_path_error_to_string error )
  | Ok None ->
    Error ("skill_snapshot_not_registered", "Skill snapshot is not registered")
  | Ok (Some workspace) ->
    (match Skill_catalog_snapshot_service.current ~workspace with
     | None ->
       Error ("skill_snapshot_uninitialized", "Skill snapshot is not published")
     | Some snapshot -> Ok snapshot)
;;

let resolve ~config ~keeper_name =
  match Keeper_meta_store.read_meta config keeper_name with
  | Error detail -> unavailable keeper_name ("keeper_meta_unreadable", detail)
  | Ok None ->
    unavailable keeper_name ("keeper_not_found", "Keeper metadata does not exist")
  | Ok (Some meta) ->
    let current_task_id =
      Option.map Keeper_id.Task_id.to_string meta.current_task_id
    in
    (match
       Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
         ~base_path:config.base_path
         keeper_name
     with
     | Error error ->
       unavailable
         keeper_name
         ( "keeper_profile_unreadable"
         , Keeper_types_profile.keeper_toml_load_error_to_string error )
     | Ok profile_defaults ->
    (match published_skill_snapshot ~base_path:config.base_path with
     | Error error -> unavailable keeper_name error
     | Ok skill_snapshot ->
          (match
             resolve_runtime_and_posture
               ~base_path:config.base_path
               ~keeper_name
               ~profile_defaults
           with
           | Error error -> unavailable keeper_name error
           | Ok (runtime_id, runtime, native_posture) ->
                (let snapshot = Keeper_lane_addon_runtime.snapshot ~config ~keeper_name in
                let authority = Keeper_turn_tool_authority.capture_with_exports
                    ~config ~keeper_name ~snapshot:skill_snapshot ~exports:snapshot.exports in
                (match
                   project
                     ~masc_enabled:(Keeper_meta_contract.effective_masc_tools_enabled meta)
                     ~lane_addon_conflicts:snapshot.conflicts
                     ~lane_addon_unready:snapshot.unready
                     ~lane_addon_exports:snapshot.exports
                     ~keeper_name
                     ~runtime_id
                     ~official_client_kind:(client_kind runtime)
                     ~tool_delivery:(runtime_tool_delivery runtime)
                     ~native_posture
                     ~tool_deny:profile_defaults.tool_deny
                     ~sandbox_profile:meta.sandbox_profile
                     ~skill_names:profile_defaults.skill_names
                     ~current_task_id
                     ~skills_left_out:[]
                     ~tool_authority:(Some authority)
                     ~skill_snapshot
                 with
                 | Ok surface -> Available surface
                 | Error (Tool_schema_error error) ->
                   unavailable keeper_name
                     ("tool_schema_invalid", Tool_bridge.schema_error_to_string error))))))
;;

let string_list values = `List (List.map (fun value -> `String value) values)
let reference_list values = Skill_reference.list_to_yojson values

let skill_load_reason_to_yojson = function
  | Catalog_default -> `Assoc [ "kind", `String "catalog_default" ]
  | Keeper_profile -> `Assoc [ "kind", `String "keeper_profile" ]
;;

let skill_profile_to_yojson surface profile =
  let reasons =
    surface.skill_load_reasons
    |> List.find_map (fun (reference, reasons) ->
         if Skill_reference.equal reference profile.Keeper_skill_observability.reference
         then Some reasons
         else None)
    |> Option.value ~default:[]
  in
  `Assoc
    (Keeper_skill_observability.to_fields profile
     @ [ ( "load_reasons"
         , `List (List.map skill_load_reason_to_yojson reasons) ) ])
;;

let tool_delivery_to_yojson = function
  | Tools_delivered -> `Assoc [ "status", `String "delivered" ]
  | Tools_suppressed_runtime_unsupported ->
    `Assoc
      [ "status", `String "suppressed"
      ; "reason", `String "runtime_tools_unsupported"
      ]

let projection_basis_to_string = function
  | Computed_current -> "computed_current"
;;

let origin_to_yojson = function
  | Descriptor -> `Assoc [ "kind", `String "descriptor" ]
  | Instruction_skill -> `Assoc [ "kind", `String "instruction_skill" ]
;;

let to_yojson = function
  | Unavailable { keeper_name; reason; detail } ->
    `Assoc
      [ "status", `String "unavailable"
      ; "keeper_name", `String keeper_name
      ; "reason", `String reason
      ; "detail", `String detail
      ]
  | Available surface ->
    `Assoc
      [ "status", `String "available"
      ; ( "projection_basis"
        , `String (projection_basis_to_string surface.projection_basis) )
      ; "keeper_name", `String surface.keeper_name
      ; "runtime_id", `String surface.runtime_id
      ; "official_client_kind", `String surface.official_client_kind
      ; "tool_delivery", tool_delivery_to_yojson surface.tool_delivery
      ; ( "native_posture"
        , match surface.native_posture with
          | None -> `Null
          | Some posture -> `String (Runtime_native_tools.to_string posture) )
      ; "masc_enabled", `Bool surface.masc_enabled
      ; ( "skill_selection"
        , match surface.skill_names with
          | None -> `Assoc [ "mode", `String "all" ]
          | Some names ->
            `Assoc
              [ "mode", `String "names"
              ; "names", string_list names
              ] )
      ; "tool_deny", string_list surface.tool_deny
      ; ( "unavailable_skill_names"
        , `List
            (List.map
               Keeper_skill_catalog.configured_name_unavailable_to_yojson
               surface.unavailable_skill_names) )
      ; ( "current_task_id"
        , match surface.current_task_id with
          | None -> `Null
          | Some task_id -> `String task_id )
      ; ( "skill_snapshot_revision"
        , `String
            (Skill_catalog_snapshot.snapshot_revision_to_string
               surface.skill_snapshot_revision) )
      ; ( "skill_resource_read_max_bytes"
        , match surface.skill_resource_read_max_bytes with
          | Some max_bytes -> `Int max_bytes
          | None -> `Null )
      ; "instruction_skills", reference_list surface.instruction_skills
      ; ( "skill_profiles"
        , `List
            (List.map (skill_profile_to_yojson surface) surface.skill_profiles) )
      ; "tool_surface_bytes", `Int surface.tool_surface_bytes
      ; "skill_tool_surface_bytes", `Int surface.skill_tool_surface_bytes
      ; "skill_discovery_bytes", `Int surface.skill_discovery_bytes
      ; "skill_body_bytes", `Int surface.skill_body_bytes
      ; "lane_addon_conflicts", `List (List.map (fun (conflict : Lane_addon_tool_export.conflict) ->
          `Assoc ["name",`String conflict.name; "instances",string_list conflict.instances;
            "reason",`String (match conflict.reason with
              | Reserved_host_name -> "reserved_host_name"
              | Multiple_installations -> "multiple_installations")]) surface.lane_addon_conflicts)
      ; "lane_addon_unavailable", `List (List.map (fun (unready : Lane_addon_unready.t) ->
          `Assoc ["installation",`String unready.installation; "package",`String unready.package_id;
            "tools",string_list unready.declared_tools;
            "state",`String (match unready.reason with
              | Starting -> "starting" | Stopping -> "stopping"
              | Detaching -> "detaching" | Failed _ -> "failed");
            "message",`String (Lane_addon_unready.message unready)]) surface.lane_addon_unready)
      ; "skills_left_out", string_list surface.skills_left_out
      ; "count", `Int (List.length surface.tools)
      ; ( "tools"
        , `List
            (List.map
               (fun tool ->
                  `Assoc
                    [ "name", `String tool.name
                    ; "origin", origin_to_yojson tool.origin
                    ])
               surface.tools) )
      ; ( "tool_surface_sha256"
        , match surface.tool_surface_sha256 with
          | None -> `Null
          | Some digest -> `String digest )
      ]
;;

module For_testing = struct
  let project_with_masc_enabled ~masc_enabled =
    project ~masc_enabled ~lane_addon_conflicts:[] ~lane_addon_unready:[] ~lane_addon_exports:[]

  let project =
    project ~masc_enabled:true ~lane_addon_conflicts:[] ~lane_addon_unready:[] ~lane_addon_exports:[]
end
