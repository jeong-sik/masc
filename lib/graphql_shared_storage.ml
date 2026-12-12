module Schema = Graphql.Schema
module Storage = Keeper_storage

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
  let folder =
    Schema.obj "SharedStorageFolder"
      ~fields:
        [ Schema.field "name" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.name)
        ; Schema.field "path" ~typ:(Schema.non_null Schema.string) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.path)
        ; Schema.field "directoryVerified" ~typ:(Schema.non_null Schema.bool) ~args:[]
            ~resolve:(fun _ (f : Storage.inspection) -> f.directory_verified)
        ; Schema.field "grants" ~typ:(Schema.non_null (Schema.list (Schema.non_null grant)))
            ~args:[] ~resolve:(fun _ (f : Storage.inspection) -> f.checked_grants)
        ]
  in
  Schema.io_field "sharedStorage"
    ~doc:"Operator-only local folder registrations and saved grants. Checks directory and Keeper identity without listing files or observing cloud sync."
    ~typ:(Schema.non_null (Schema.list (Schema.non_null folder)))
    ~args:[] ~resolve:(fun info () -> read info.Schema.ctx)
;;
