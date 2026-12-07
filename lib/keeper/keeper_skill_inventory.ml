type skill_kind =
  | Instruction

type catalog_status =
  | Effective
  | Shadowed

type valid_skill =
  { reference : Skill_reference.t
  ; description : string
  ; kind : skill_kind
  ; catalog_status : catalog_status
  ; diagnostics : Keeper_skill_catalog.error list
  }

type invalid_error =
  | Snapshot_rejection of Skill_catalog_snapshot.rejection_reason
  | Catalog_rejection of Keeper_skill_catalog.error

type invalid_skill =
  { source_index : int
  ; source_id : Skill_source_config.source_id
  ; package_id : Skill_reference.package_id option
  ; directory : string
  ; content_revision : Skill_reference.content_revision option
  ; reference : Skill_reference.t option
  ; error : invalid_error
  }

type skill_inventory_item =
  | Valid of valid_skill
  | Invalid of invalid_skill

type t =
  { snapshot : Skill_catalog_snapshot.t
  ; snapshot_revision : Skill_catalog_snapshot.snapshot_revision
  ; items : skill_inventory_item list
  }

let valid_of_projection ~effective entry (skill : Keeper_skill_catalog.skill) diagnostics =
  Valid
    { reference = Skill_catalog_snapshot.entry_reference entry
    ; description = skill.description
    ; kind = Instruction
    ; catalog_status = if effective then Effective else Shadowed
    ; diagnostics
    }
;;

let item_of_entry ~effective (entry : Skill_catalog_snapshot.entry) = function
  | Keeper_skill_catalog.Projected skill -> valid_of_projection ~effective entry skill []
  | Entry_unavailable error ->
    Invalid
      { source_index = entry.source_index
      ; source_id = entry.identity.source_id
      ; package_id = Some entry.identity.package_id
      ; directory = entry.directory
      ; content_revision = Some entry.content_revision
      ; reference = Some (Skill_catalog_snapshot.entry_reference entry)
      ; error = Catalog_rejection error
      }
;;

let item_of_rejection (rejection : Skill_catalog_snapshot.rejection) =
  Invalid
    { source_index = rejection.source_index
    ; source_id = rejection.source_id
    ; package_id = rejection.package_id
    ; directory = rejection.directory
    ; content_revision = rejection.content_revision
    ; reference = None
    ; error = Snapshot_rejection rejection.reason
    }
;;

let of_prepared preparation =
  let snapshot = Keeper_skill_catalog.prepared_snapshot preparation in
  let projected =
    Keeper_skill_catalog.fold_prepared_entries
      preparation
      ~init:[]
      ~f:(fun items entry projection ~effective ->
        item_of_entry ~effective entry projection :: items)
    |> List.rev
  in
  let rejected = Skill_catalog_snapshot.rejections snapshot |> List.map item_of_rejection in
  { snapshot
  ; snapshot_revision = Skill_catalog_snapshot.snapshot_revision snapshot
  ; items = projected @ rejected
  }
;;

let of_snapshot ?(descriptors = Keeper_tool_descriptor.all_descriptors ()) snapshot =
  of_prepared (Keeper_skill_catalog.prepare_snapshot ~descriptors snapshot)
;;

let snapshot_revision inventory = inventory.snapshot_revision

let available_list inventory =
  match Skill_catalog_snapshot.config_state inventory.snapshot with
  | Configured { config; _ } -> Some config.available_list
  | Config_rejected _ | Config_unreadable _ -> None
;;

let items inventory = inventory.items

let snapshot_rejection_to_yojson = function
  | Skill_catalog_snapshot.Document_rejected diagnostics ->
    `Assoc
      [ "kind", `String "document_rejected"
      ; ( "diagnostics"
        , `List (List.map Agent_core.Skill_document.diagnostic_to_yojson diagnostics) )
      ]
  | Skill_catalog_snapshot.Document_unreadable { path; detail } ->
    `Assoc
      [ "kind", `String "document_unreadable"
      ; "path", `String path
      ; "detail", `String detail
      ]
  | Skill_catalog_snapshot.Exact_identity_duplicate { first_directory } ->
    `Assoc
      [ "kind", `String "exact_identity_duplicate"
      ; "first_directory", `String first_directory
      ]
  | Skill_catalog_snapshot.Invalid_package_id _ ->
    `Assoc [ "kind", `String "invalid_package_id" ]
;;

let invalid_error_to_yojson = function
  | Snapshot_rejection reason ->
    `Assoc
      [ "origin", `String "snapshot"
      ; "reason", snapshot_rejection_to_yojson reason
      ]
  | Catalog_rejection error ->
    `Assoc
      [ "origin", `String "catalog"
      ; "kind", `String "catalog_rejection"
      ; "detail", `String (Keeper_skill_catalog.error_to_string error)
      ]
;;
