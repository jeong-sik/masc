type cumulative_position = Fresh | Resumed

type basis =
  | Per_request
  | Turn_total
  | Conversation_counter of
      { runtime_id : string
      ; conversation_id : string
      ; position : cumulative_position
      }
  | Unavailable

type sample =
  { input_tokens : int
  ; output_tokens : int
  ; cache_creation_input_tokens : int option
  ; cache_read_input_tokens : int option
  ; cost_usd : float option
  }

let spend_usage (sample : sample) : Agent_core.Types.api_usage =
  { input_tokens = sample.input_tokens
  ; output_tokens = sample.output_tokens
  ; cache_creation_input_tokens = Option.value sample.cache_creation_input_tokens ~default:0
  ; cache_read_input_tokens = Option.value sample.cache_read_input_tokens ~default:0
  ; cost_usd = sample.cost_usd
  }
;;

type cursor =
  { runtime_id : string
  ; conversation_id : string
  ; cumulative : sample
  }

module Cursor_map = Map.Make (struct
  type t = string * string

  let compare (left_runtime, left_conversation) (right_runtime, right_conversation) =
    match String.compare left_runtime right_runtime with
    | 0 -> String.compare left_conversation right_conversation
    | order -> order
end)

type stored_cursor =
  { cursor : cursor
  ; checkpoint : Agent_core_sha256.t option
  }

type cursors =
  { positions : stored_cursor Cursor_map.t
  ; publications : Keeper_spend_publication.t list
  }

let publications t = t.publications
let with_publications t publications = { t with publications }
let empty_cursors = { positions = Cursor_map.empty; publications = [] }

let find_cursor cursors ~runtime_id ~conversation_id =
  Option.map (fun stored -> stored.cursor) (Cursor_map.find_opt (runtime_id, conversation_id) cursors.positions)
;;
let set_cursor ?checkpoint cursors (cursor : cursor) =
  { cursors with positions = Cursor_map.add (cursor.runtime_id, cursor.conversation_id)
      { cursor; checkpoint } cursors.positions }
;;

let confirmed_cursor cursors ~runtime_id ~conversation_id ~checkpoint =
  match Cursor_map.find_opt (runtime_id, conversation_id) cursors.positions with
  | Some { cursor; checkpoint = Some saved } when Agent_core_sha256.equal saved checkpoint ->
    Some cursor
  | Some _ | None -> None
;;

type status =
  | Exact
  | Usage_missing
  | Scope_unavailable
  | Invalid_observation
  | Exact_cost_unavailable
  | Baseline_missing
  | Counter_regressed
[@@deriving enumerate]

type t =
  { observation : sample option
  ; basis : basis
  ; delta : sample option
  ; status : status
  ; observed_at : float
  }

let reported_cost_usd (sample : sample) =
  (* DET-OK: a sum of reported costs gains nothing from a sample that reported
     none. *)
  Option.value ~default:0.0 sample.cost_usd
;;

let status_to_string = function
  | Exact -> "exact"
  | Usage_missing -> "usage_missing"
  | Scope_unavailable -> "scope_unavailable"
  | Invalid_observation -> "invalid_observation"
  | Exact_cost_unavailable -> "exact_cost_unavailable"
  | Baseline_missing -> "baseline_missing"
  | Counter_regressed -> "counter_regressed"
;;

let scope_of_basis = function
  | Per_request -> Runtime_usage_scope.Per_request
  | Turn_total -> Runtime_usage_scope.Turn_total
  | Conversation_counter _ -> Runtime_usage_scope.Conversation_cumulative
  | Unavailable -> Runtime_usage_scope.Usage_scope_unavailable
;;

let delta_trust t =
  Keeper_usage_trust.of_usage (Option.map spend_usage t.delta)
;;

let position_to_string = function Fresh -> "fresh" | Resumed -> "resumed"

let position_of_string = function
  | "fresh" -> Ok Fresh
  | "resumed" -> Ok Resumed
  | value -> Error (Printf.sprintf "unknown cumulative position %S" value)
;;

let sample_to_json sample =
  `Assoc
    [ "input_tokens", `Int sample.input_tokens
    ; "output_tokens", `Int sample.output_tokens
    ; "cache_creation_input_tokens", Json_encode.int_opt sample.cache_creation_input_tokens
    ; "cache_read_input_tokens", Json_encode.int_opt sample.cache_read_input_tokens
    ; "cost_usd", Json_encode.float_opt sample.cost_usd
    ]
;;

open Result.Syntax

let int_field name fields =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | _ -> Error (Printf.sprintf "%s must be an integer" name)
;;

(* A cache count the runtime did not report is null. *)
let count_field name fields =
  match List.assoc_opt name fields with
  | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | _ -> Error (Printf.sprintf "%s must be null or an integer" name)
;;

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error (Printf.sprintf "%s must be a non-empty string" name)
;;

let float_field name fields =
  match List.assoc_opt name fields with
  | Some (`Float value) when Float.is_finite value -> Ok value
  | Some (`Int value) -> Ok (Float.of_int value)
  | _ -> Error (name ^ " must be finite")
;;

let sample_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"usage sample"
      ~required:
        [ "input_tokens"
        ; "output_tokens"
        ; "cache_creation_input_tokens"
        ; "cache_read_input_tokens"
        ; "cost_usd"
        ]
      json
  in
  let* input_tokens = int_field "input_tokens" fields in
  let* output_tokens = int_field "output_tokens" fields in
  let* cache_creation_input_tokens = count_field "cache_creation_input_tokens" fields in
  let* cache_read_input_tokens = count_field "cache_read_input_tokens" fields in
  let* cost_usd =
    match List.assoc_opt "cost_usd" fields with
    | Some `Null -> Ok None
    | Some (`Float value) when Float.is_finite value -> Ok (Some value)
    | Some (`Int value) -> Ok (Some (Float.of_int value))
    | _ -> Error "cost_usd must be null or a finite number"
  in
  Ok
    { input_tokens
    ; output_tokens
    ; cache_creation_input_tokens
    ; cache_read_input_tokens
    ; cost_usd
    }
;;

let count_is_valid = Option.fold ~none:true ~some:(fun count -> count >= 0)

let sample_is_valid sample =
  sample.input_tokens >= 0
  && sample.output_tokens >= 0
  && count_is_valid sample.cache_creation_input_tokens
  && count_is_valid sample.cache_read_input_tokens
  && Option.fold
       ~none:true
       ~some:(fun cost -> cost >= 0.0 && Float.is_finite cost)
       sample.cost_usd
;;

let basis_to_json = function
  | Per_request -> `Assoc [ "kind", `String "per_request" ]
  | Turn_total -> `Assoc [ "kind", `String "turn_total" ]
  | Unavailable -> `Assoc [ "kind", `String "unavailable" ]
  | Conversation_counter { runtime_id; conversation_id; position } ->
    `Assoc
      [ "kind", `String "conversation_counter"
      ; "runtime_id", `String runtime_id
      ; "conversation_id", `String conversation_id
      ; "position", `String (position_to_string position)
      ]
;;

let basis_of_json = function
  | `Assoc [ "kind", `String "per_request" ] -> Ok Per_request
  | `Assoc [ "kind", `String "turn_total" ] -> Ok Turn_total
  | `Assoc [ "kind", `String "unavailable" ] -> Ok Unavailable
  | json ->
    let* fields =
      Json_decode_fields.object_fields
        ~context:"usage basis"
        ~required:[ "kind"; "runtime_id"; "conversation_id"; "position" ]
        json
    in
    let* kind = string_field "kind" fields in
    if not (String.equal kind "conversation_counter")
    then Error (Printf.sprintf "unknown usage basis %S" kind)
    else
      let* runtime_id = string_field "runtime_id" fields in
      let* conversation_id = string_field "conversation_id" fields in
      let* position_raw = string_field "position" fields in
      let* position = position_of_string position_raw in
      Ok (Conversation_counter { runtime_id; conversation_id; position })
;;

let stored_cursor_to_json { cursor; checkpoint } =
  let fields =
    [ "runtime_id", `String cursor.runtime_id
    ; "conversation_id", `String cursor.conversation_id
    ; "cumulative", sample_to_json cursor.cumulative
    ]
  in
  match checkpoint with
  | None -> `Assoc fields
  | Some id -> `Assoc (("settlement_sha256", `String (Agent_core_sha256.to_hex id)) :: fields)
;;

let cursor_to_json cursor = stored_cursor_to_json { cursor; checkpoint = None }

let stored_cursor_of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"usage cursor"
      ~required:[ "runtime_id"; "conversation_id"; "cumulative" ]
      ~optional:[ "settlement_sha256" ]
      json
  in
  let* checkpoint =
    match List.assoc_opt "settlement_sha256" fields with
    | None -> Ok None
    | Some (`String value) ->
      (match Agent_core_sha256.of_hex value with
       | Ok id -> Ok (Some id)
       | Error _ -> Error "invalid usage cursor settlement digest")
    | Some _ -> Error "invalid usage cursor settlement digest"
  in
  let* runtime_id = string_field "runtime_id" fields in
  let* conversation_id = string_field "conversation_id" fields in
  let* cumulative_json =
    match List.assoc_opt "cumulative" fields with
    | Some value -> Ok value
    | None -> Error "cumulative is required"
  in
  let* cumulative = sample_of_json cumulative_json in
  if not (sample_is_valid cumulative)
  then Error "usage cursor cumulative sample must be non-negative and finite"
  else Ok { cursor = { runtime_id; conversation_id; cumulative }; checkpoint }
;;

let cursor_of_json json = Result.map (fun stored -> stored.cursor) (stored_cursor_of_json json)

let positions_to_json positions =
  match Cursor_map.bindings positions with
  | [] -> `Null
  | [_, stored] -> stored_cursor_to_json stored
  | bindings -> `List (List.map (fun (_, stored) -> stored_cursor_to_json stored) bindings)
;;

let cursors_to_json { positions; publications } =
  let positions = positions_to_json positions in
  match publications with
  | [] -> positions
  | _ ->
    `Assoc
      [ "positions", positions
      ; "committed_rows", `List (List.map (fun (r : Keeper_spend_publication.t) -> r.payload) publications)
      ]
;;

let positions_of_json json =
  let entries = match json with `Null -> [] | `List entries -> entries | entry -> [ entry ] in
  List.fold_left
    (fun result entry ->
       let* cursors = result in
       let* stored = stored_cursor_of_json entry in
       let key = stored.cursor.runtime_id, stored.cursor.conversation_id in
       if Cursor_map.mem key cursors
       then Error "duplicate usage cursor identity"
       else Ok (Cursor_map.add key stored cursors))
    (Ok Cursor_map.empty) entries
;;

module Publication_keys = Set.Make (struct
  type t = Cost_ledger.inference_key
  let compare = Cost_ledger.compare_inference_key
end)

let cursors_of_json json =
  match json with
  | `Assoc fields when List.mem_assoc "committed_rows" fields ->
    let* fields = Json_decode_fields.object_fields ~context:"usage publication"
        ~required:[ "positions"; "committed_rows" ] ~optional:[] json in
    let* positions = positions_of_json (List.assoc "positions" fields) in
    let* publications =
      match List.assoc "committed_rows" fields with
      | `List (_ :: _ as entries) ->
        let* _, rev = List.fold_left (fun result entry ->
          let* keys, rows = result in
          let* row = Keeper_spend_publication.of_json entry in
          if Publication_keys.mem row.key keys
          then Error "duplicate committed usage row"
          else Ok (Publication_keys.add row.key keys, row :: rows))
          (Ok (Publication_keys.empty, [])) entries in
        Ok (List.rev rev)
      | _ -> Error "expected a non-empty list of committed rows"
    in
    Ok { positions; publications }
  | _ ->
    let* positions = positions_of_json json in
    Ok { positions; publications = [] }
;;

let status_of_string value =
  match List.find_opt (fun v -> String.equal (status_to_string v) value) all_of_status with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "unknown usage resolution status %S" value)
;;

let validate_resolution resolution =
  let exact_shape observation delta =
    match observation, delta with
    | Some observation, Some delta
      when sample_is_valid observation && sample_is_valid delta ->
      (match resolution.basis with
       | Unavailable -> Error "exact resolution cannot have unavailable basis"
       | Per_request
       | Turn_total
       | Conversation_counter { position = Fresh; _ }
         when observation <> delta ->
         Error "fresh, per-request or turn-total exact delta must equal its observation"
       | Per_request
       | Turn_total
       | Conversation_counter { position = Fresh; _ }
       | Conversation_counter { position = Resumed; _ } -> Ok ())
    | Some _, Some _ -> Error "exact resolution samples must be valid"
    | None, _ | _, None -> Error "exact resolution needs observation and delta"
  in
  match resolution.status with
  | Exact ->
    let* () = exact_shape resolution.observation resolution.delta in
    (match resolution.delta with
     | Some { cost_usd = Some _; _ } -> Ok ()
     | Some { cost_usd = None; _ } | None ->
       Error "exact resolution needs an exact cost delta")
  | Exact_cost_unavailable ->
    let* () = exact_shape resolution.observation resolution.delta in
    (match resolution.delta with
     | Some { cost_usd = None; _ } -> Ok ()
     | Some { cost_usd = Some _; _ } | None ->
       Error "exact_cost_unavailable resolution must omit cost delta")
  | Usage_missing ->
    if resolution.observation = None && resolution.delta = None
    then Ok ()
    else Error "usage_missing resolution cannot carry observation or delta"
  | Scope_unavailable ->
    (match resolution.basis, resolution.observation, resolution.delta with
     | Unavailable, Some observation, None when sample_is_valid observation -> Ok ()
     | (Per_request | Turn_total | Conversation_counter _ | Unavailable), _, _ ->
       Error "scope_unavailable resolution has contradictory fields")
  | Invalid_observation ->
    (match resolution.observation, resolution.delta with
     | Some observation, None when not (sample_is_valid observation) -> Ok ()
     | _ -> Error "invalid_observation resolution has contradictory fields")
  | Baseline_missing | Counter_regressed ->
    (match resolution.basis, resolution.observation, resolution.delta with
     | ( Conversation_counter { position = Resumed; _ }
       , Some observation
       , None )
       when sample_is_valid observation -> Ok ()
     | ( ( Per_request
         | Turn_total
         | Conversation_counter { position = Fresh | Resumed; _ }
         | Unavailable )
       , _
       , _ ) -> Error "cumulative resolution has contradictory fields")
;;

let to_json resolution =
  `Assoc
    [ ( "observation"
      , Option.fold ~none:`Null ~some:sample_to_json resolution.observation )
    ; ( "usage_scope"
      , `String
          (Runtime_usage_scope.to_string (scope_of_basis resolution.basis)) )
    ; "basis", basis_to_json resolution.basis
    ; "delta", Option.fold ~none:`Null ~some:sample_to_json resolution.delta
    ; "status", `String (status_to_string resolution.status)
    ; "observed_at", `Float resolution.observed_at
    ]
;;

let of_json json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"usage resolution"
      ~required:
        [ "observation"; "usage_scope"; "basis"; "delta"; "status"; "observed_at" ]
      json
  in
  let optional_sample name =
    match List.assoc_opt name fields with
    | Some `Null -> Ok None
    | Some value -> Result.map Option.some (sample_of_json value)
    | None -> Error (name ^ " is required")
  in
  let* observation = optional_sample "observation" in
  let* basis_json =
    match List.assoc_opt "basis" fields with Some value -> Ok value | None -> Error "basis is required"
  in
  let* basis = basis_of_json basis_json in
  let* usage_scope_raw = string_field "usage_scope" fields in
  let* () =
    if
      String.equal
        usage_scope_raw
        (Runtime_usage_scope.to_string (scope_of_basis basis))
    then Ok ()
    else Error "usage_scope does not match usage basis"
  in
  let* delta = optional_sample "delta" in
  let* status_raw = string_field "status" fields in
  let* status = status_of_string status_raw in
  let* observed_at = float_field "observed_at" fields in
  let resolution = { observation; basis; delta; status; observed_at } in
  let* () = validate_resolution resolution in
  Ok resolution
;;

(* A cache count's delta is a count only when both counts were reported: a
   count the runtime did not report is not a count of zero. *)
let reported_count_delta current previous =
  match current, previous with
  | Some current, Some previous -> Some (current - previous)
  | None, (Some _ | None) | Some _, None -> None
;;

let subtract current previous =
  let input_tokens = current.input_tokens - previous.input_tokens in
  let output_tokens = current.output_tokens - previous.output_tokens in
  let cache_creation_input_tokens =
    reported_count_delta current.cache_creation_input_tokens previous.cache_creation_input_tokens
  in
  let cache_read_input_tokens =
    reported_count_delta current.cache_read_input_tokens previous.cache_read_input_tokens
  in
  let regressed = Option.exists (fun delta -> delta < 0) in
  if
    input_tokens < 0 || output_tokens < 0
    || regressed cache_creation_input_tokens || regressed cache_read_input_tokens
  then None
  else
    let cost_delta =
      match current.cost_usd, previous.cost_usd with
      | Some current, Some previous when current >= previous ->
        Some (Some (current -. previous), Exact)
      | None, _ | Some _, None -> Some (None, Exact_cost_unavailable)
      | Some _, Some _ -> None
    in
    Option.map
      (fun (cost_usd, status) ->
         ( { input_tokens
           ; output_tokens
           ; cache_creation_input_tokens
           ; cache_read_input_tokens
           ; cost_usd
           }
         , status ))
      cost_delta
;;

let exact_status sample =
  match sample.cost_usd with Some _ -> Exact | None -> Exact_cost_unavailable
;;

let resolve ~cursor ~basis ~observation ~observed_at =
  match observation, basis with
  | None, _ ->
    { observation; basis; delta = None; status = Usage_missing; observed_at }, cursor
  | Some sample, _ when not (sample_is_valid sample) ->
    ( { observation; basis; delta = None; status = Invalid_observation; observed_at }
    , cursor )
  | Some sample, (Per_request | Turn_total) ->
    ( { observation
      ; basis
      ; delta = Some sample
      ; status = exact_status sample
      ; observed_at
      }
    , cursor )
  | Some _, Unavailable ->
    { observation; basis; delta = None; status = Scope_unavailable; observed_at }, cursor
  | Some sample,
    Conversation_counter { runtime_id; conversation_id; position = Fresh } ->
    let cursor = Some { runtime_id; conversation_id; cumulative = sample } in
    ( { observation
      ; basis
      ; delta = Some sample
      ; status = exact_status sample
      ; observed_at
      }
    , cursor )
  | Some sample,
    Conversation_counter { runtime_id; conversation_id; position = Resumed } ->
    let next_cursor = Some { runtime_id; conversation_id; cumulative = sample } in
    (* A resumed client can send zeros while it initializes. Without a
       matching zero cursor, that report neither proves a counter reset
       nor restores a missing baseline. A fresh conversation and an
       explicit Count_replaced establish zero independently. *)
    let after_gap =
      if sample.input_tokens = 0 && sample.output_tokens = 0 then cursor else next_cursor
    in
    (match cursor with
     | Some previous
       when String.equal previous.runtime_id runtime_id
            && String.equal previous.conversation_id conversation_id ->
       (match subtract sample previous.cumulative with
        | Some (delta, status) ->
          { observation; basis; delta = Some delta; status; observed_at }, next_cursor
        | None ->
          (* A lower nonzero observation still re-establishes the cursor.
             Keeping the old peak for those readings previously stopped
             accounting until the session passed the peak (#32463). *)
          ( { observation; basis; delta = None; status = Counter_regressed; observed_at }
          , after_gap ))
     | Some _ | None ->
       ( { observation; basis; delta = None; status = Baseline_missing; observed_at }
       , after_gap ))
;;

let resolve_in ~cursor ~basis ~observation ~observed_at =
  let prior =
    match basis with
    | Conversation_counter { runtime_id; conversation_id; _ } ->
      find_cursor cursor ~runtime_id ~conversation_id
    | Per_request | Turn_total | Unavailable -> None
  in
  let resolution, next = resolve ~cursor:prior ~basis ~observation ~observed_at in
  let cursors =
    match next with
    | Some next -> set_cursor cursor next
    | None -> cursor
  in
  resolution, cursors
;;
