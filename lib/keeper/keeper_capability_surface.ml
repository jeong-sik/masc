type capability_availability =
  | Active
  | Outside_skill_surface
  | Not_model_invocable
  | Denied_by_profile
  | Github_reader_not_ready of Repository_pulls.reader
  | Invalid_definition
  | Missing_configured_skill

type skill_exposure =
  | Model_visible
  | Operator_only

type tool_capability =
  { descriptor : Keeper_tool_descriptor.t
  ; availability : capability_availability
  }

type ordinary_tool_reference =
  { descriptor_id : string
  ; capability_id : string
  }

type skill_identity =
  | Exact_skill of Keeper_skill_inventory.skill_inventory_item
  | Missing_configured_skill_name of string

type skill_capability =
  { identity : skill_identity
  ; exposure : skill_exposure
  ; availability : capability_availability
  }

type candidate =
  | Ordinary_tool of tool_capability
  | Attached_tool of Agent_core.Types.tool_schema
  | Skill of skill_capability

type t =
  { masc_tools : Keeper_masc_tools.t
  ; skill_inventory : Keeper_skill_inventory.t
  ; descriptors : Keeper_tool_descriptor.t list
  ; skill_projection : Keeper_skill_catalog.turn_projection
  ; tool_capabilities : tool_capability list
  ; attached_tools : Agent_core.Types.tool_schema list
  ; skill_capabilities : skill_capability list
  ; skill_snapshot_revision : Skill_catalog_snapshot.snapshot_revision
  }

let valid_skill_availability
      ~skill_names
      ~skill_projection
      (valid : Keeper_skill_inventory.valid_skill)
  =
  if Keeper_skill_catalog.exact_is_executable skill_projection valid.reference
  then Active
  else
    match skill_names with
    | Some names
      when not (List.exists (String.equal valid.reference.identity.name) names) ->
      Outside_skill_surface
    | None | Some _ -> Not_model_invocable
;;

let skill_capability ~withheld_skill_sources ~skill_names ~skill_projection = function
  | Keeper_skill_inventory.Valid valid as item ->
    let source = Skill_source_config.source_id_to_string valid.reference.identity.source_id in
    let availability =
      if List.mem source withheld_skill_sources
      then Denied_by_profile
      else valid_skill_availability ~skill_names ~skill_projection valid
    in
    { identity = Exact_skill item
    ; exposure =
        (match availability with
         | Active -> Model_visible
         | Outside_skill_surface
         | Not_model_invocable
         | Denied_by_profile
         | Github_reader_not_ready _
         | Invalid_definition
         | Missing_configured_skill -> Operator_only)
    ; availability
    }
  | Keeper_skill_inventory.Invalid _ as item ->
    { identity = Exact_skill item
    ; exposure = Operator_only
    ; availability = Invalid_definition
    }
;;

let inventory_item_has_name name = function
  | Keeper_skill_inventory.Valid valid ->
    String.equal valid.reference.identity.name name
  | Keeper_skill_inventory.Invalid invalid ->
    (match invalid.reference with
     | Some reference -> String.equal reference.identity.name name
     | None -> String.equal invalid.directory name)
;;

let missing_skill_capabilities ~skill_names ~skill_inventory =
  match skill_names with
  | None -> []
  | Some names ->
    let inventory_items = Keeper_skill_inventory.items skill_inventory in
    names
    |> Json_util.dedupe_keep_order
    |> List.filter_map (fun name ->
      if List.exists (inventory_item_has_name name) inventory_items
      then None
      else
        Some
          { identity = Missing_configured_skill_name name
          ; exposure = Operator_only
          ; availability = Missing_configured_skill
          })
;;

(* Physical identity, because the surface holds the canonical descriptor values
   and a descriptor that merely shares a name or id is not the one admitted. *)
let descriptor_admitted descriptors descriptor =
  List.exists (fun admitted -> admitted == descriptor) descriptors
;;

let create_with_descriptors_policy
      ~masc_tools
      ~pull_requests_reader
      ~tool_descriptors
      ~tool_allow
      ~tool_deny
      ~withheld_skill_sources
      ~skill_names
      ~global_skill_catalog
      ~skill_inventory
  =
  (* The profile's [tool_allow] and [tool_deny] narrow the model-visible
     built-in descriptors on this turn. When [tool_allow] is [Some allow],
     only matching model-visible descriptors are admitted (so [Some []] drops
     all built-ins while keeping attached services active under [Full]);
     [tool_deny] narrows that selection fail-closed. Non-admitted descriptors
     stay in the inventory under [Denied_by_profile] so an operator sees why
     the tool is absent; a row is not an invocation, and
     [candidate_invocation_name] answers only for an active candidate.
     Descriptors with no model-visible names ([Operator_only],
     [Transport_alias]) remain [Not_model_invocable]. *)
  let is_lane_addon (descriptor : Keeper_tool_descriptor.t) =
    Option.is_some (Keeper_tool_descriptor.lane_addon_export descriptor.runtime_handler) in
  (* [addon:masc_dos_press] names one machine's tool, [addon:masc_machine_press]
     the tool the model calls, which is every machine's. *)
  let policy_names descriptor =
    let names = Keeper_tool_descriptor.keeper_model_names descriptor in
    if is_lane_addon descriptor then names @ Machine_tools.names_reaching names else names in
  let allowed descriptor =
    match tool_allow, policy_names descriptor with
    | None, _ | Some _, [] -> true
    | Some allow, (_ :: _ as names) ->
      let lane_addon = is_lane_addon descriptor in
      List.exists
        (fun name -> List.exists (Keeper_tool_deny.matches ~lane_addon ~name) allow)
        names
  in
  (* A one-item batch can perform a single create. An existing profile
     that forbids creation must not gain that ability through the loader. *)
  let creation_denied =
    List.exists
      (Keeper_tool_deny.matches ~lane_addon:false ~name:Keeper_tooling.Name.(to_string Task_create))
      tool_deny
  in
  let denied descriptor =
    let lane_addon = is_lane_addon descriptor in
    tool_deny <> []
    && List.exists
         (fun name ->
           List.exists (Keeper_tool_deny.matches ~lane_addon ~name) tool_deny
           || (creation_denied && not lane_addon
               && Tool_name.Task_name.(of_string name = Some Batch_add_tasks)))
         (policy_names descriptor)
  in
  let in_masc_tools descriptor =
    match masc_tools with
    | Keeper_masc_tools.Full -> true
    | Keeper_masc_tools.No_tools -> false
    | Keeper_masc_tools.Board_reads ->
      (match Keeper_tool_descriptor.board_name descriptor with
       | Some name -> Keeper_masc_tools.reads_the_board name
       | None -> false)
  in
  let skills_offered = Keeper_masc_tools.is_full masc_tools in
  (* [keeper_pull_requests_list] answers only from what the server's own
     GitHub reader read, so without that reader no call can succeed. *)
  let without_github_reader descriptor =
    if not
         (String.equal
            descriptor.Keeper_tool_descriptor.internal_name
            Tool_schemas_misc.(misc_tool_name Misc_pull_requests))
    then None
    else (
      match pull_requests_reader with
      | None | Some Repository_pulls.Reader_ready -> None
      | Some
          (( Repository_pulls.Reader_not_declared
           | Repository_pulls.Reader_declaration_invalid _
           | Repository_pulls.Reader_token_unreadable _ ) as reader) ->
        Some (Github_reader_not_ready reader))
  in
  let off_turn_availability descriptor =
    if not (in_masc_tools descriptor)
    then Some Denied_by_profile
    else if not (allowed descriptor)
    then Some Denied_by_profile
    else if denied descriptor
    then Some Denied_by_profile
    else without_github_reader descriptor
  in
  let descriptors =
      (List.filter (fun descriptor -> Keeper_tool_descriptor.keeper_model_names descriptor <> []) tool_descriptors)
      |> List.filter (fun descriptor ->
        Option.is_none (off_turn_availability descriptor))
      |> Keeper_lane_addon_descriptor.with_machine_tools
  in
  let effective_skill_names = if skills_offered then skill_names else Some [] in
  let effective_global_catalog =
    if skills_offered
    then Keeper_skill_catalog.without withheld_skill_sources global_skill_catalog
    else Keeper_skill_catalog.empty
  in
  let skill_projection =
    Keeper_skill_catalog.project_turn
      ~names:effective_skill_names
      ~global:effective_global_catalog
  in
  let tool_capabilities =
    tool_descriptors
    |> List.map (fun descriptor ->
      { descriptor
        (* [keeper_model_names] answers [] for an operator-only descriptor and
           for one with schema errors, the two ways a descriptor is outside
           [model_visible_descriptors]. *)
      ; availability =
          (match off_turn_availability descriptor with
           | Some availability -> availability
           | None ->
             (match Keeper_tool_descriptor.keeper_model_names descriptor with
              | [] -> Not_model_invocable
              | _ :: _ -> Active))
      })
    (* A machine's worker tool this Keeper may call is offered as the machines'
       one tool. One it may not call keeps its own row, which says why. *)
    |> List.filter (fun ({ descriptor; availability } : tool_capability) ->
      match availability, Keeper_tool_descriptor.lane_addon_export descriptor.runtime_handler with
      | Active, Some export -> not (Machine_tools.merges export)
      | ( ( Active | Outside_skill_surface | Not_model_invocable | Denied_by_profile
          | Github_reader_not_ready _ | Invalid_definition | Missing_configured_skill )
        , (Some _ | None) ) -> true)
    |> fun rows ->
    rows
    @ List.filter_map (fun (descriptor : Keeper_tool_descriptor.t) ->
        match Keeper_tool_descriptor.addon_tool descriptor.runtime_handler with
        | Some (Every_machine _) -> Some { descriptor; availability = Active }
        | Some (One_export _) | None -> None)
      descriptors
  in
  let skill_capabilities =
    if not skills_offered
    then []
    else
      Keeper_skill_inventory.items skill_inventory
      |> List.map (skill_capability ~withheld_skill_sources ~skill_names ~skill_projection)
      |> fun capabilities ->
      capabilities
      @ missing_skill_capabilities
          ~skill_names
        ~skill_inventory
  in
  { masc_tools
  ; skill_inventory
  ; descriptors
  ; skill_projection
  ; tool_capabilities
  ; attached_tools = []
  ; skill_capabilities
  ; skill_snapshot_revision = Keeper_skill_inventory.snapshot_revision skill_inventory
  }
;;

let create_with_descriptors
      ~tool_descriptors
      ~tool_deny
      ~skill_names
      ~global_skill_catalog
      ~skill_inventory
  =
  create_with_descriptors_policy
    ~masc_tools:Keeper_masc_tools.Full
    ~pull_requests_reader:None
    ~tool_descriptors
    ~tool_allow:None
    ~tool_deny
    ~withheld_skill_sources:[]
    ~skill_names
    ~global_skill_catalog
    ~skill_inventory
;;

let masc_tools surface = surface.masc_tools

let create_with_policy
      ~masc_tools
      ~tool_deny
      ~skill_names
      ~global_skill_catalog
      ~skill_inventory
  =
  create_with_descriptors_policy
    ~masc_tools
    ~pull_requests_reader:None
    ~tool_descriptors:(Keeper_tool_descriptor.all_descriptors ())
    ~tool_allow:None
    ~tool_deny
    ~withheld_skill_sources:[]
    ~skill_names
    ~global_skill_catalog
    ~skill_inventory
;;

let create ~tool_deny ~skill_names ~global_skill_catalog
    ~skill_inventory =
  create_with_policy
    ~masc_tools:Keeper_masc_tools.Full
    ~tool_deny
    ~skill_names
    ~global_skill_catalog
    ~skill_inventory

let find_descriptor_by_id surface id =
  List.find_opt (fun (descriptor : Keeper_tool_descriptor.t) -> String.equal descriptor.id id)
    surface.descriptors

let find_descriptor_by_name surface name =
  List.find_opt (fun (descriptor : Keeper_tool_descriptor.t) ->
    List.mem name (Keeper_tool_descriptor.registered_names descriptor)) surface.descriptors

let find_addon_export surface name =
  List.find_map (fun (descriptor : Keeper_tool_descriptor.t) ->
    List.find_opt (fun (export : Lane_addon_tool_export.t) ->
      String.equal export.tool.name name)
      (Keeper_tool_descriptor.addon_exports descriptor.runtime_handler)) surface.descriptors

let descriptors surface = surface.descriptors
let admits surface descriptor = descriptor_admitted surface.descriptors descriptor

let tool_row_availability surface descriptor =
  List.find_map
    (fun (capability : tool_capability) ->
       if capability.descriptor == descriptor then Some capability.availability else None)
    surface.tool_capabilities
;;

let tool_row_availability_for_name surface name =
  List.find_map
    (fun (capability : tool_capability) ->
       if List.mem name (Keeper_tool_descriptor.keeper_model_names capability.descriptor)
       then Some capability.availability
       else None)
    surface.tool_capabilities
;;

(* The Skill counterpart of tool_row_availability_for_name. A carried list
   holds only what this turn can execute, so it cannot tell a Skill outside
   the [skills] names selection from a name no source holds; this row can. *)
let skill_row_for_name surface name =
  List.find_map
    (fun (capability : skill_capability) ->
       match capability.identity with
       | Exact_skill item when inventory_item_has_name name item -> Some capability
       | Missing_configured_skill_name missing when String.equal missing name ->
         Some capability
       | Exact_skill _ | Missing_configured_skill_name _ -> None)
    surface.skill_capabilities
;;
let skill_projection surface = surface.skill_projection
let skill_catalog surface = surface.skill_projection.catalog
let skill_outside_selection surface = surface.skill_projection.outside_selection
let tool_capabilities surface = surface.tool_capabilities

let ordinary_tool_reference capability =
  { descriptor_id = capability.descriptor.id
  ; capability_id = capability.descriptor.capability_id
  }
;;

let ordinary_tool_reference_to_yojson reference =
  `Assoc
    [ "descriptor_id", `String reference.descriptor_id
    ; "capability_id", `String reference.capability_id
    ]
;;

let skill_capabilities surface = surface.skill_capabilities
let skill_snapshot_revision surface = surface.skill_snapshot_revision

let skill_available_list surface =
  (* The reader and its operator preview must agree about discovery. Use the
     admitted descriptors, not the registry: a profile can deny search. *)
  match Keeper_skill_inventory.available_list surface.skill_inventory with
  | Some Deferred as choice ->
    let can_search =
      List.exists
        (fun (descriptor : Keeper_tool_descriptor.t) ->
           descriptor.runtime_handler = Keeper_tool_descriptor.Tool_capability_search)
        surface.descriptors
    in
    if can_search then choice else Some Skill_source_config.Names
  | (None | Some (Names | Names_and_descriptions)) as choice -> choice
;;

let with_attached_tools surface schemas =
  let attached_tools = if Keeper_masc_tools.is_full surface.masc_tools then schemas else [] in
  { surface with attached_tools }
;;

let candidates surface =
  List.map (fun capability -> Ordinary_tool capability) surface.tool_capabilities
  @ List.map (fun schema -> Attached_tool schema) surface.attached_tools
  @ List.map (fun capability -> Skill capability) surface.skill_capabilities
;;

let capability_availability_to_string = function
  | Active -> "active"
  | Outside_skill_surface -> "outside_skill_surface"
  | Not_model_invocable -> "not_model_invocable"
  | Denied_by_profile -> "denied_by_profile"
  | Github_reader_not_ready _ -> "github_reader_not_ready"
  | Invalid_definition -> "invalid_definition"
  | Missing_configured_skill -> "missing_configured_skill"
;;

let skill_exposure_to_string = function
  | Model_visible -> "model_visible"
  | Operator_only -> "operator_only"
;;

let catalog_status_to_string = function
  | Keeper_skill_inventory.Effective -> "effective"
  | Keeper_skill_inventory.Shadowed -> "shadowed"
;;

let availability_detail_fields = function
  | Github_reader_not_ready reader ->
    [ "github_reader", Repository_pulls.reader_to_yojson reader ]
  | Active
  | Outside_skill_surface
  | Not_model_invocable
  | Denied_by_profile
  | Invalid_definition
  | Missing_configured_skill -> []
;;

let tool_capability_to_yojson capability =
  `Assoc
    (Keeper_tool_descriptor.discovery_fields capability.descriptor
     @ [ ( "model_names"
         , Json_encode.string_list
             (Keeper_tool_descriptor.keeper_model_names capability.descriptor) )
       ; ( "availability"
         , `String
             (capability_availability_to_string capability.availability) )
       ]
     @ availability_detail_fields capability.availability)
;;

let invalid_reference_fields (invalid : Keeper_skill_inventory.invalid_skill) =
  match invalid.reference with
  | Some reference -> [ "reference", Skill_reference.to_yojson reference ]
  | None ->
    [ "reference", `Null
    ; ( "source_id"
      , `String (Skill_source_config.source_id_to_string invalid.source_id) )
    ; ( "package_id"
      , Option.fold
          ~none:`Null
          ~some:(fun package_id ->
            `String (Skill_reference.package_id_to_string package_id))
          invalid.package_id )
    ; "directory", `String invalid.directory
    ; ( "content_revision"
      , Option.fold
          ~none:`Null
          ~some:(fun revision ->
            `String (Skill_reference.content_revision_to_string revision))
          invalid.content_revision )
    ]
;;

let skill_capability_to_yojson capability =
  let availability =
    capability_availability_to_string capability.availability
  in
  match capability.identity with
  | Missing_configured_skill_name name ->
    `Assoc
      [ "reference", `Null
      ; "name", `String name
      ; "kind", `String "missing_configured"
      ; "exposure", `String (skill_exposure_to_string capability.exposure)
      ; "availability", `String availability
      ]
  | Exact_skill (Keeper_skill_inventory.Valid valid) ->
    `Assoc
      ([ "reference", Skill_reference.to_yojson valid.reference
       ; "description", `String valid.description
       ; "catalog_status", `String (catalog_status_to_string valid.catalog_status)
       ; "exposure", `String (skill_exposure_to_string capability.exposure)
       ; "availability", `String availability
       ]
       @ availability_detail_fields capability.availability
       @ [ "kind", `String "instruction" ])
  | Exact_skill (Keeper_skill_inventory.Invalid invalid) ->
    `Assoc
      (invalid_reference_fields invalid
       @ [ "kind", `String "invalid"
         ; "error", Keeper_skill_inventory.invalid_error_to_yojson invalid.error
         ; "exposure", `String (skill_exposure_to_string capability.exposure)
         ; "availability", `String availability
         ])
;;

let skill_name = function
  | Missing_configured_skill_name name -> name
  | Exact_skill (Keeper_skill_inventory.Valid valid) ->
    valid.reference.identity.name
  | Exact_skill (Keeper_skill_inventory.Invalid invalid) ->
    (match invalid.reference with
     | Some reference -> reference.identity.name
     | None -> invalid.directory)
;;

let candidate_name = function
  | Ordinary_tool capability -> capability.descriptor.internal_name
  | Attached_tool schema -> schema.name
  | Skill capability -> skill_name capability.identity
;;

let candidate_description = function
  | Ordinary_tool capability -> capability.descriptor.description
  | Attached_tool schema -> schema.description
  | Skill { identity = Exact_skill (Keeper_skill_inventory.Valid valid); _ } ->
    valid.description
  | Skill { identity = Exact_skill (Keeper_skill_inventory.Invalid invalid); _ } ->
    Keeper_skill_inventory.invalid_error_to_yojson invalid.error
    |> Yojson.Safe.to_string
  | Skill { identity = Missing_configured_skill_name _; _ } ->
    "Configured Skill is absent from the frozen catalog."
;;

(* A name the model could call, so only for an active candidate. A row kept
   for an operator under another availability -- denied, withheld,
   outside the Skill selection -- names no invocation. *)
let candidate_invocation_name = function
  | Attached_tool schema -> Some schema.name
  | Ordinary_tool { availability = (Not_model_invocable
                                   | Denied_by_profile
                                   | Outside_skill_surface
                                   | Github_reader_not_ready _
                                   | Invalid_definition
                                   | Missing_configured_skill)
                  ; _
                  }
  | Skill { availability = (Not_model_invocable
                           | Denied_by_profile
                           | Outside_skill_surface
                           | Github_reader_not_ready _
                           | Invalid_definition
                           | Missing_configured_skill)
          ; _
          } -> None
  | Ordinary_tool ({ availability = Active; _ } as capability) ->
    (match Keeper_tool_descriptor.keeper_model_names capability.descriptor with
     | [ name ] -> Some name
     | [] -> None
     | _ :: _ :: _ -> None)
  | Skill
      { identity = Exact_skill (Keeper_skill_inventory.Valid _)
      ; availability = Active
      ; _
      } -> Some "keeper_skill"
  | Skill
      { identity = (Exact_skill (Keeper_skill_inventory.Invalid _)
                   | Missing_configured_skill_name _)
      ; _
      } -> None
;;

let candidate_to_yojson = function
  | Attached_tool schema ->
    `Assoc
      [ "candidate_kind", `String "attached_tool"
      ; ( "capability"
        , `Assoc
            [ "availability", `String (capability_availability_to_string Active)
            ; "description", `String (Keeper_identity_tool_search.summary_of schema.description)
            ] )
      ]
  | Ordinary_tool capability ->
    `Assoc
      [ "candidate_kind", `String "ordinary_tool"
      ; ( "reference"
        , ordinary_tool_reference capability
          |> ordinary_tool_reference_to_yojson )
      ; "capability", tool_capability_to_yojson capability
      ]
  | Skill capability ->
    `Assoc
      [ "candidate_kind", `String "skill"
      ; "capability", skill_capability_to_yojson capability
      ]
;;

type digest_skill_error_kind =
  | Snapshot_document_rejected
  | Snapshot_document_unreadable
  | Snapshot_exact_identity_duplicate
  | Snapshot_invalid_package_id
  | Catalog_rejection_kind of Keeper_skill_catalog.error

type digest_skill_kind =
  | Digest_instruction
  | Digest_invalid
  | Digest_missing_configured

type digest_skill_identity =
  | Digest_exact_reference of Skill_reference.t
  | Digest_invalid_source of
      { source_id : Skill_source_config.source_id
      ; package_id : Skill_reference.package_id option
      ; directory : string
      ; content_revision : Skill_reference.content_revision option
      }
  | Digest_configured_name of string

type digest_candidate =
  | Digest_tool of tool_capability
  | Digest_attached_tool of Agent_core.Types.tool_schema
  | Digest_skill of
      { logical_identity : digest_skill_identity
      ; exposure : skill_exposure
      ; availability : capability_availability
      ; kind : digest_skill_kind
      ; catalog_status : Keeper_skill_inventory.catalog_status option
      ; error_kind : digest_skill_error_kind option
      }

let digest_skill_error_kind = function
  | Keeper_skill_inventory.Snapshot_rejection reason ->
    (match reason with
     | Skill_catalog_snapshot.Document_rejected _ -> Snapshot_document_rejected
     | Skill_catalog_snapshot.Document_unreadable _ -> Snapshot_document_unreadable
     | Skill_catalog_snapshot.Exact_identity_duplicate _ ->
       Snapshot_exact_identity_duplicate
     | Skill_catalog_snapshot.Invalid_package_id _ -> Snapshot_invalid_package_id)
  | Keeper_skill_inventory.Catalog_rejection error ->
    Catalog_rejection_kind error
;;

let digest_skill_error_kind_to_string = function
  | Snapshot_document_rejected -> "snapshot:document_rejected"
  | Snapshot_document_unreadable -> "snapshot:document_unreadable"
  | Snapshot_exact_identity_duplicate -> "snapshot:exact_identity_duplicate"
  | Snapshot_invalid_package_id -> "snapshot:invalid_package_id"
  | Catalog_rejection_kind error ->
    "catalog:" ^ Keeper_skill_catalog.error_code error
;;

let digest_skill_kind_to_string = function
  | Digest_instruction -> "instruction"
  | Digest_invalid -> "invalid"
  | Digest_missing_configured -> "missing_configured"
;;

let digest_skill_identity_to_yojson = function
  | Digest_exact_reference reference -> Skill_reference.to_yojson reference
  | Digest_configured_name name -> `Assoc [ "configured_name", `String name ]
  | Digest_invalid_source { source_id; package_id; directory; content_revision } ->
    `Assoc
      [ ( "source_id"
        , `String (Skill_source_config.source_id_to_string source_id) )
      ; ( "package_id"
        , Option.fold
            ~none:`Null
            ~some:(fun package_id ->
              `String (Skill_reference.package_id_to_string package_id))
            package_id )
      ; "directory", `String directory
      ; ( "content_revision"
        , Option.fold
            ~none:`Null
            ~some:(fun revision ->
              `String (Skill_reference.content_revision_to_string revision))
            content_revision )
      ]
;;

let digest_invalid_identity (invalid : Keeper_skill_inventory.invalid_skill) =
  match invalid.reference with
  | Some reference -> Digest_exact_reference reference
  | None ->
    Digest_invalid_source
      { source_id = invalid.source_id
      ; package_id = invalid.package_id
      ; directory = invalid.directory
      ; content_revision = invalid.content_revision
      }
;;

let digest_candidate = function
  | Ordinary_tool capability -> Digest_tool capability
  | Attached_tool schema -> Digest_attached_tool schema
  | Skill capability ->
    (match capability.identity with
     | Missing_configured_skill_name name ->
       Digest_skill
         { logical_identity = Digest_configured_name name
         ; exposure = capability.exposure
         ; availability = capability.availability
         ; kind = Digest_missing_configured
         ; catalog_status = None
         ; error_kind = None
         }
     | Exact_skill (Keeper_skill_inventory.Valid valid) ->
       Digest_skill
         { logical_identity = Digest_exact_reference valid.reference
         ; exposure = capability.exposure
         ; availability = capability.availability
         ; kind = Digest_instruction
         ; catalog_status = Some valid.catalog_status
         ; error_kind = None
         }
     | Exact_skill (Keeper_skill_inventory.Invalid invalid) ->
       Digest_skill
         { logical_identity = digest_invalid_identity invalid
         ; exposure = capability.exposure
         ; availability = capability.availability
         ; kind = Digest_invalid
         ; catalog_status = None
         ; error_kind = Some (digest_skill_error_kind invalid.error)
         })
;;

let digest_candidate_to_yojson = function
  | Digest_attached_tool schema ->
    `Assoc
      [ "candidate_kind", `String "attached_tool"
      ; "schema", Agent_core.Types.tool_schema_to_json schema
      ]
  | Digest_tool capability ->
    `Assoc
      [ ( "candidate"
        , candidate_to_yojson (Ordinary_tool capability) )
      ; "input_schema", capability.descriptor.input_schema
      ]
  | Digest_skill skill ->
    `Assoc
      [ "candidate_kind", `String "skill"
      ; "logical_identity", digest_skill_identity_to_yojson skill.logical_identity
      ; "exposure", `String (skill_exposure_to_string skill.exposure)
      ; ( "availability"
        , `String (capability_availability_to_string skill.availability) )
      ; "kind", `String (digest_skill_kind_to_string skill.kind)
      ; ( "catalog_status"
        , Option.fold
            ~none:`Null
            ~some:(fun status -> `String (catalog_status_to_string status))
            skill.catalog_status )
      ; ( "error_kind"
        , Option.fold
            ~none:`Null
            ~some:(fun kind -> `String (digest_skill_error_kind_to_string kind))
            skill.error_kind )
      ]
;;

let digest_material_to_yojson surface =
  `Assoc
    [ ( "candidates"
      , `List
          (candidates surface
           |> List.map digest_candidate
           |> List.map digest_candidate_to_yojson) )
    ]
;;

let digest surface =
  let canonical =
    digest_material_to_yojson surface
    |> Yojson.Safe.sort
    |> Yojson.Safe.to_string
  in
  Agent_core_sha256.hex canonical
;;

(* The name the Keeper calls the Tool by, as [Keeper_tool_descriptor.keeper_model_names]
   gives it. A Tool with no Keeper-facing name (operator only, or an alias of
   another Tool) is listed by its public name. *)
let tool_inventory_name (descriptor : Keeper_tool_descriptor.t) =
  match descriptor.Keeper_tool_descriptor.keeper_model_projection with
  | Keeper_tool_descriptor.Internal_name -> descriptor.Keeper_tool_descriptor.internal_name
  | Keeper_tool_descriptor.Preferred_public_name
  | Keeper_tool_descriptor.Operator_only
  | Keeper_tool_descriptor.Transport_alias _ -> descriptor.Keeper_tool_descriptor.public_name
;;

let tool_inventory_entry (capability : tool_capability) =
  let alias =
    match capability.descriptor.Keeper_tool_descriptor.keeper_model_projection with
    | Keeper_tool_descriptor.Transport_alias { projected_by } ->
      [ "transport_alias_of", `String projected_by ]
    | Keeper_tool_descriptor.Preferred_public_name
    | Keeper_tool_descriptor.Internal_name
    | Keeper_tool_descriptor.Operator_only -> []
  in
  ( capability.availability
  , tool_inventory_name capability.descriptor
  , alias @ availability_detail_fields capability.availability )
;;

let skill_inventory_kind (capability : skill_capability) =
  match capability.identity with
  | Exact_skill (Keeper_skill_inventory.Valid _) -> "instruction"
  | Exact_skill (Keeper_skill_inventory.Invalid _) -> "invalid"
  | Missing_configured_skill_name _ -> "missing_configured"
;;

(* Write a shared key once. Keep first occurrence order both between groups
   and within each group, including shadowed Skills with the same name. *)
let grouped_inventory ~key ~render entries =
  let groups =
    List.fold_left
      (fun groups entry ->
         let k = key entry in
         if List.mem_assoc k groups
         then
           List.map
             (fun (group, members) ->
                if String.equal group k then group, entry :: members else group, members)
             groups
         else groups @ [ k, [ entry ] ])
      []
      entries
  in
  `Assoc (List.map (fun (k, members) -> k, render (List.rev members)) groups)
;;

let tool_inventory_group entries =
  let names = List.map (fun (_, name, _) -> `String name) entries in
  let details =
    List.filter_map
      (function
        | _, _, [] -> None
        | _, name, fields -> Some (`Assoc (("name", `String name) :: fields)))
      entries
  in
  `Assoc
    (("names", `List names)
     :: (match details with [] -> [] | _ -> [ "details", `List details ]))
;;

let skill_inventory_group entries =
  grouped_inventory
    ~key:skill_inventory_kind
    ~render:(fun skills ->
      `List (List.map (fun (s : skill_capability) -> `String (skill_name s.identity)) skills))
    entries
;;

let inventory_to_yojson surface =
  let tools =
    List.map tool_inventory_entry surface.tool_capabilities
    @ List.map
        (fun (schema : Agent_core.Types.tool_schema) -> Active, schema.name, [])
        surface.attached_tools
  in
  `Assoc
    [ "schema", `String "masc.keeper.capability_inventory.v2"
    ; ( "skill_snapshot_revision"
      , `String
          (Skill_catalog_snapshot.snapshot_revision_to_string
             surface.skill_snapshot_revision) )
    ; "surface_digest", `String (digest surface)
    ; ( "tools"
      , grouped_inventory
          ~key:(fun (availability, _, _) -> capability_availability_to_string availability)
          ~render:tool_inventory_group
          tools )
    ; ( "skills"
      , grouped_inventory
          ~key:(fun (s : skill_capability) -> capability_availability_to_string s.availability)
          ~render:skill_inventory_group
          surface.skill_capabilities )
    ]
;;
