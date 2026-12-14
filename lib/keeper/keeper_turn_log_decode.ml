type undecodable =
  | Not_json
  | Malformed of Keeper_memory_os_types.wire_error

let row bytes =
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error (_ : string) -> Error Not_json
  | json -> Result.map_error (fun error -> Malformed error) (Keeper_turn_log_codec.of_json json)
;;
