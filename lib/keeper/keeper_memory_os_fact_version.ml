module Types = Keeper_memory_os_types

let store_wire_name = "current_memory_snapshot"

let fields ~claim ~category ~basis ~first_seen ~memory_id ~origin ~last_seen =
  [ "text", `String claim
  ; "category", `String category
  ; "basis", Types.basis_to_json basis
  ; "store", `String store_wire_name
  ; "first_seen", Keeper_memory_time.json first_seen
  ; "memory_id", `String memory_id
  ; "origin", `String (Types.origin_kind_to_string origin)
  ; "last_seen", Keeper_memory_time.json last_seen
  ]
;;

(* Versions in durable provenance used the host's previous UTC spelling.
   Only a null display can need an extended year. Never convert outside
   signed time_t. A time gmtime could not print has no prior spelling. *)
let historical_time seconds =
  if seconds < -.0x1p63 || seconds >= 0x1p63 || not (Float.is_finite seconds)
  then `Null
  else
    match Masc_domain.iso8601_of_unix_seconds seconds with
    | value -> `String value
    | exception (Unix.Unix_error _ | Invalid_argument _) -> `Null
;;

let of_fields ~first_seen ~last_seen fields =
  let fields =
    if List.exists (function (_, `Null) -> true | _ -> false) fields then
      List.map (function
        | ("first_seen" as key), `Null -> key, historical_time first_seen
        | ("last_seen" as key), `Null -> key, historical_time last_seen
        | field -> field) fields
    else fields
  in
  Snapshot_protocol.revision_of_json
    ~namespace:"sha256"
    (`Assoc
       [ "schema", `String "masc.ordinary-memory-fact-version.v1"
       ; "fact", `Assoc fields
       ; "first_seen_unix", `Float first_seen
       ; "last_seen_unix", `Float last_seen
       ])
;;

let of_fact (fact : Types.fact) =
  if Types.is_ordinary fact
  then
    Some
      (fields ~claim:fact.claim ~category:(Types.category_to_string fact.category)
         ~basis:fact.basis ~first_seen:fact.first_seen ~memory_id:(Types.memory_id fact)
         ~origin:fact.origin.kind ~last_seen:fact.last_seen
       |> of_fields ~first_seen:fact.first_seen ~last_seen:fact.last_seen)
  else None
;;
