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
  [candidates; addons], [change; change_addon]
;;
