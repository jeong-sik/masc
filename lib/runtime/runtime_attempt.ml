type t =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  }

let routing_run_id_key = "routing_run_id"
let runtime_id_key = "runtime_id"
let lane_attempt_index_key = "lane_attempt_index"

let to_json attempt =
  `Assoc
    [ routing_run_id_key, `String attempt.routing_run_id
    ; runtime_id_key, `String attempt.runtime_id
    ; lane_attempt_index_key, `Int attempt.lane_attempt_index
    ]
;;

let of_json json =
  let open Result.Syntax in
  let* (_ : (string * Yojson.Safe.t) list) =
    Json_decode_fields.object_fields
      ~context:"attempt"
      ~required:[ routing_run_id_key; runtime_id_key; lane_attempt_index_key ]
      json
  in
  let* routing_run_id = Json_decode_fields.required_string_field json routing_run_id_key in
  let* runtime_id = Json_decode_fields.required_string_field json runtime_id_key in
  let+ lane_attempt_index =
    Json_decode_fields.required_nonnegative_int_field json lane_attempt_index_key
  in
  { routing_run_id; runtime_id; lane_attempt_index }
;;
