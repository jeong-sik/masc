type t = Agent_core.Types.api_usage

let to_yojson (usage : t) =
  let fields =
    [ "input_tokens", `Int usage.input_tokens
    ; "output_tokens", `Int usage.output_tokens
    ; "cache_creation_input_tokens", `Int usage.cache_creation_input_tokens
    ; "cache_read_input_tokens", `Int usage.cache_read_input_tokens
    ]
  in
  `Assoc
    (match usage.cost_usd with
     | None -> fields
     | Some cost_usd -> fields @ [ "cost_usd", `Float cost_usd ])
;;

let of_yojson json : (t, string) result =
  let ( let* ) = Result.bind in
  let module Json = Run_registry_core.Json in
  let* fields = Json.object_fields json in
  let* () =
    Json.exact_fields
      ~required:[ "input_tokens"; "output_tokens"; "cache_creation_input_tokens"; "cache_read_input_tokens" ]
      ~optional:[ "cost_usd" ]
      fields
  in
  let int_field name =
    match List.assoc_opt name fields with
    | Some (`Int value) when value >= 0 -> Ok value
    | Some _ | None -> Error (Printf.sprintf "field %s must be a non-negative integer" name)
  in
  let* input_tokens = int_field "input_tokens" in
  let* output_tokens = int_field "output_tokens" in
  let* cache_creation_input_tokens = int_field "cache_creation_input_tokens" in
  let* cache_read_input_tokens = int_field "cache_read_input_tokens" in
  let* cost_usd =
    match List.assoc_opt "cost_usd" fields with
    | None -> Ok None
    | Some (`Float cost_usd) when Float.is_finite cost_usd && cost_usd >= 0. -> Ok (Some cost_usd)
    | Some (`Int cost_usd) when cost_usd >= 0 -> Ok (Some (float_of_int cost_usd))
    | Some _ -> Error "field cost_usd must be a non-negative finite float"
  in
  Ok ({ input_tokens; output_tokens; cache_creation_input_tokens; cache_read_input_tokens; cost_usd } : t)
;;
