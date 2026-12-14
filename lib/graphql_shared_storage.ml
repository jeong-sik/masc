module Schema = Graphql.Schema
module Arg = Schema.Arg
module Storage = Keeper_storage
module Name = Keeper_id.Keeper_name
open Result.Syntax

let make_field ~read =
  let access =
    Schema.enum "SharedStorageAccess"
      ~values:
        [ Schema.enum_value "READ" ~value:Storage.Read
        ; Schema.enum_value "READ_WRITE" ~value:Storage.Read_write
        ]
  in
  let identity =
    Schema.enum "SharedStorageIdentity"
      ~values:
        [ Schema.enum_value "CURRENT" ~value:Storage.Current
        ; Schema.enum_value "REPLACED" ~value:Storage.Replaced
        ; Schema.enum_value "UNVERIFIED" ~value:Storage.Unverified
        ]
  in
  let grant =
    Schema.obj "SharedStorageGrant"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ ((g : Storage.grant), _) -> Keeper_id.Keeper_name.to_string g.keeper)
        ; Schema.field "access" ~typ:(Schema.non_null access) ~args:[]
            ~resolve:(fun _ ((g : Storage.grant), _) -> g.access)
        ; Schema.field "identity" ~typ:(Schema.non_null identity) ~args:[]
            ~resolve:(fun _ (_, state) -> state)
        ]
  in
  let lane_grant =
    Schema.obj "SharedStorageAddonGrant"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) -> g.lane.installation_id)
        ; Schema.field "workerRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) -> g.lane.worker_revision)
        ; Schema.field "access" ~typ:(Schema.non_null access) ~args:[]
            ~resolve:(fun _ (g : Storage.lane_grant) -> g.permission)
        ]
  in
  let folder =
    Schema.obj "SharedStorageFolder"
      ~fields:
        [ Schema.field "name" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.name)
        ; Schema.field "path" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.path)
        ; Schema.field "revision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.revision)
        ; Schema.field "directoryVerified" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.directory_verified)
        ; Schema.field "grants" ~typ:(Schema.non_null (Schema.list (Schema.non_null grant)))
            ~args:[] ~resolve:(fun _ (f : Storage.inspection) -> f.checked_grants)
        ; Schema.field "laneGrants" ~typ:(Schema.non_null (Schema.list (Schema.non_null lane_grant)))
            ~args:[] ~resolve:(fun _ (f : Storage.inspection) -> f.lane_grants)
        ]
  in
  Schema.io_field "sharedStorage"
    ~doc:"Operator-only local folder registrations and saved grants. Checks directory and Keeper identity without listing files or observing cloud sync."
    ~typ:(Schema.non_null (Schema.list (Schema.non_null folder)))
    ~args:[] ~resolve:(fun info () -> read info.Schema.ctx)
;;

type action = Allow_read | Allow_read_write | Revoke
type outcome = Saved | Registration_changed | Keeper_changed | Addon_changed | Directory_unavailable | Unconfirmed

type registration_outcome =
  | Registered
  | Already_registered
  | Preset_unavailable
  | Invalid_registration_name
  | Invalid_subfolder
  | Register_directory_unavailable
  | Register_unconfirmed

type remove_outcome =
  | Removed
  | Remove_registration_changed
  | Remove_unconfirmed

let parse_action action revision =
  match action, revision with
  | Revoke, None -> Ok Storage.Revoke
  | Revoke, Some _ -> Error "Omit keeperRevision when revoking a saved grant."
  | (Allow_read | Allow_read_write), None -> Error "Select a Keeper before assigning access."
  | Allow_read, Some keeper_revision -> Ok (Storage.Grant { access = Read; keeper_revision })
  | Allow_read_write, Some keeper_revision -> Ok (Storage.Grant { access = Read_write; keeper_revision })
;;

let outcome = function
  | Ok () -> Ok Saved
  | Error Storage.Registration_changed -> Ok Registration_changed
  | Error Storage.Keeper_changed -> Ok Keeper_changed
  | Error Storage.Folder_unavailable -> Ok Directory_unavailable
  | Error Storage.Change_unconfirmed -> Ok Unconfirmed
  | Error ((Storage.Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable | Denied) as error) ->
      Error (Storage.error_message error)
;;

let registration_outcome = function
  | Ok () -> Ok Registered
  | Error Storage.Already_registered -> Ok Already_registered
  | Error Storage.Preset_unavailable -> Ok Preset_unavailable
  | Error Storage.Invalid_subfolder -> Ok Invalid_subfolder
  | Error (Storage.Storage Storage.Invalid_name) -> Ok Invalid_registration_name
  | Error (Storage.Storage Storage.Folder_unavailable) -> Ok Register_directory_unavailable
  | Error (Storage.Storage Storage.Change_unconfirmed) -> Ok Register_unconfirmed
  | Error (Storage.Storage ((Storage.Invalid_grants | Invalid_config | Registry_unavailable | Registration_changed | Keeper_changed | Denied) as error)) ->
      Error (Storage.error_message error)
;;

let remove_outcome = function
  | Ok () -> Ok Removed
  | Error Storage.Registration_changed -> Ok Remove_registration_changed
  | Error Storage.Change_unconfirmed -> Ok Remove_unconfirmed
  | Error ((Storage.Invalid_name | Invalid_grants | Invalid_config | Registry_unavailable | Keeper_changed | Folder_unavailable | Denied) as error) ->
      Error (Storage.error_message error)
;;

let make_grant_fields ~authorize =
  let keeper_authority ctx ~parent ~field =
    let* config, reads = authorize ctx ~parent ~field in
    match reads with
    | None -> Error "Keeper read judge is not configured"
    | Some reads -> Ok (config.Workspace.base_path, reads)
  in
  let candidate =
    Schema.obj "SharedStorageCandidate"
      ~fields:
        [ Schema.field "keeperName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (name, _) -> Name.to_string name)
        ; Schema.field "keeperRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (_, revision) -> revision)
        ]
  in
  let candidates =
    let field = "sharedStorageCandidates" in
    Schema.io_field field
      ~doc:"Readable operator Keepers with persisted identities whose profiles permit file transfer."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null candidate))) ~args:[]
      ~resolve:(fun info () ->
        let* base_path, reads_keeper = keeper_authority info.Schema.ctx ~parent:"Query" ~field in
        Storage.candidates ~base_path ~reads_keeper |> Result.map_error Storage.error_message)
  in
  let addon =
    Schema.obj "SharedStorageAddon"
      ~fields:
        [ Schema.field "installationId" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (lane : Storage.lane) -> lane.installation_id)
        ; Schema.field "workerRevision" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (lane : Storage.lane) -> lane.worker_revision)
        ]
  in
  let addons =
    let field = "sharedStorageAddons" in
    Schema.io_field field
      ~doc:"Running operator-only Lane installations that declared shared storage."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null addon))) ~args:[]
      ~resolve:(fun info () ->
        let* config, _ = authorize info.Schema.ctx ~parent:"Query" ~field in
        Ok (Lane_addon_runtime.storage_installations ~config))
  in
  let provider =
    Schema.enum "SharedStorageProvider"
      ~values:
        [ Schema.enum_value "LOCAL" ~value:Storage.Local
        ; Schema.enum_value "ICLOUD" ~value:Storage.Icloud
        ; Schema.enum_value "DROPBOX" ~value:Storage.Dropbox
        ; Schema.enum_value "GOOGLE_DRIVE" ~value:Storage.Google_drive
        ; Schema.enum_value "ONEDRIVE" ~value:Storage.Onedrive
        ; Schema.enum_value "EXTERNAL_DRIVE" ~value:Storage.External_drive
        ]
  in
  let preset =
    Schema.obj "SharedStoragePreset"
      ~fields:
        [ Schema.field "id" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.id)
        ; Schema.field "provider" ~typ:(Schema.non_null provider) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.provider)
        ; Schema.field "accountLabel" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.account_label)
        ; Schema.field "defaultName" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.default_name)
        ; Schema.field "targetPath" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.target_path)
        ; Schema.field "directoryExists" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.directory_exists)
        ; Schema.field "registeredName" ~typ:Schema.string ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.registered_name)
        ; Schema.field "defaultNameTaken" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (p : Storage.preset) -> p.default_name_taken)
        ]
  in
  let presets =
    let field = "sharedStoragePresets" in
    Schema.io_field field
      ~doc:"Server-discovered operator-owned local and cloud-sync preset locations eligible for one-touch registration."
      ~typ:(Schema.non_null (Schema.list (Schema.non_null preset))) ~args:[]
      ~resolve:(fun info () ->
        let* config, _ = authorize info.Schema.ctx ~parent:"Query" ~field in
        Storage.presets ~base_path:config.Workspace.base_path ()
        |> Result.map_error Storage.error_message)
  in
  let action =
    Arg.enum "SharedStorageGrantAction"
      ~values:
        [ Schema.enum_value "ALLOW_READ" ~value:Allow_read
        ; Schema.enum_value "ALLOW_READ_WRITE" ~value:Allow_read_write
        ; Schema.enum_value "REVOKE" ~value:Revoke
        ]
  in
  let status =
    Schema.enum "SharedStorageGrantOutcome"
      ~values:
        [ Schema.enum_value "SAVED" ~value:Saved
        ; Schema.enum_value "REGISTRATION_CHANGED" ~value:Registration_changed
        ; Schema.enum_value "KEEPER_CHANGED" ~value:Keeper_changed
        ; Schema.enum_value "ADDON_CHANGED" ~value:Addon_changed
        ; Schema.enum_value "DIRECTORY_UNAVAILABLE" ~value:Directory_unavailable
        ; Schema.enum_value "UNCONFIRMED" ~value:Unconfirmed
        ]
  in
  let change =
    let field = "changeSharedStorageGrant" in
    Schema.io_field field
      ~doc:"Change one grant on the observed registration. No path can be supplied. Granting requires the selected Keeper's revision."
      ~typ:(Schema.non_null status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string)
                ; arg "keeperName" ~typ:(non_null string)
                ; arg "action" ~typ:(non_null action)
                ; arg "keeperRevision" ~typ:string ]
      ~resolve:(fun info () name expected_revision raw action keeper_revision ->
        let* base_path, reads_keeper = keeper_authority info.Schema.ctx ~parent:"Mutation" ~field in
        let* keeper = Name.of_string raw in
        let* change = parse_action action keeper_revision in
        Storage.change_grant ~base_path ~name ~expected_revision ~reads_keeper ~keeper change
        |> outcome)
  in
  let change_addon =
    let field = "changeSharedStorageAddonGrant" in
    Schema.io_field field
      ~doc:"Change one Lane grant. A new grant requires the current worker revision. Revocation also works after uninstall."
      ~typ:(Schema.non_null status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string)
                ; arg "installationId" ~typ:(non_null string)
                ; arg "action" ~typ:(non_null action)
                ; arg "workerRevision" ~typ:string ]
      ~resolve:(fun info () name expected_revision installation_id action worker_revision ->
        let* config, _ = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        let apply edit =
          Storage.change_lane ~base_path:config.Workspace.base_path ~name ~expected_revision edit |> outcome
        in
        match action, worker_revision with
        | Revoke, None -> apply (Revoke_lane installation_id)
        | Revoke, Some _ -> Error "Omit workerRevision when revoking a saved grant."
        | (Allow_read | Allow_read_write), None -> Error "Select a running installation before assigning access."
        | (Allow_read | Allow_read_write), Some worker_revision ->
            let lane = Storage.{installation_id; worker_revision} in
            if List.mem lane (Lane_addon_runtime.storage_installations ~config) then
              let permission = if action = Allow_read then Storage.Read else Storage.Read_write in
              apply (Allow_lane {lane; permission})
            else Ok Addon_changed)
  in
  let registration_status =
    Schema.enum "SharedStorageRegistrationOutcome"
      ~values:
        [ Schema.enum_value "REGISTERED" ~value:Registered
        ; Schema.enum_value "ALREADY_REGISTERED" ~value:Already_registered
        ; Schema.enum_value "PRESET_UNAVAILABLE" ~value:Preset_unavailable
        ; Schema.enum_value "INVALID_NAME" ~value:Invalid_registration_name
        ; Schema.enum_value "INVALID_SUBFOLDER" ~value:Invalid_subfolder
        ; Schema.enum_value "DIRECTORY_UNAVAILABLE" ~value:Register_directory_unavailable
        ; Schema.enum_value "UNCONFIRMED" ~value:Register_unconfirmed
        ]
  in
  let remove_status =
    Schema.enum "SharedStorageRemoveOutcome"
      ~values:
        [ Schema.enum_value "REMOVED" ~value:Removed
        ; Schema.enum_value "REGISTRATION_CHANGED" ~value:Remove_registration_changed
        ; Schema.enum_value "UNCONFIRMED" ~value:Remove_unconfirmed
        ]
  in
  let register_preset =
    let field = "registerSharedStoragePreset" in
    Schema.io_field field
      ~doc:"Create (if needed) and register a server-approved preset folder or one verified subfolder inside it as an unassigned shared folder. Never accepts arbitrary host paths or overwrites an existing registration."
      ~typ:(Schema.non_null registration_status)
      ~args:Arg.[ arg "presetId" ~typ:(non_null string)
                ; arg "name" ~typ:string
                ; arg "subfolder" ~typ:string ]
      ~resolve:(fun info () preset_id name subfolder ->
        let* config, _ = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        Storage.register_preset ?name ?subfolder
          ~base_path:config.Workspace.base_path ~preset_id ()
        |> registration_outcome)
  in
  let remove_folder =
    let field = "removeSharedStorage" in
    Schema.io_field field
      ~doc:"Remove a registered shared folder declaration after verifying its observed revision. Leaves host files untouched and works even when the folder is offline."
      ~typ:(Schema.non_null remove_status)
      ~args:Arg.[ arg "storage" ~typ:(non_null string)
                ; arg "expectedRevision" ~typ:(non_null string) ]
      ~resolve:(fun info () name expected_revision ->
        let* config, _ = authorize info.Schema.ctx ~parent:"Mutation" ~field in
        Storage.remove_checked ~base_path:config.Workspace.base_path
          ~name ~expected_revision
        |> remove_outcome)
  in
  [candidates; addons; presets], [change; change_addon; register_preset; remove_folder]
;;
