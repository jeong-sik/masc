type id = string

let mint_id = Random_id.uuid_v7
let equal_id = String.equal
let id_to_json id = `String id
let id_of_json = function
  | `String value -> Random_id.parse_uuid_v7 value
  | _ -> Error "reply capture id must be a UUIDv7 string"

type availability =
  | Captured of id
  | Unobserved
  | Storage_failed

type t =
  { turn_ref : Ids.Turn_ref.t
  ; availability : availability
  }

let availability_to_json = function
  | Captured id -> `Assoc [ "status", `String "captured"; "id", id_to_json id ]
  | Unobserved -> `Assoc [ "status", `String "unobserved" ]
  | Storage_failed -> `Assoc [ "status", `String "storage_failed" ]

let availability_of_json = function
  | `Assoc ([ ("status", `String "captured"); ("id", id) ]
           | [ ("id", id); ("status", `String "captured") ]) ->
    Result.map (fun id -> Captured id) (id_of_json id)
  | `Assoc [ "status", `String "unobserved" ] -> Ok Unobserved
  | `Assoc [ "status", `String "storage_failed" ] -> Ok Storage_failed
  | _ -> Error "invalid reply capture receipt"
