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

type cursors = cursor Cursor_map.t

let empty_cursors = Cursor_map.empty
let find_cursor cursors ~runtime_id ~conversation_id =
  Cursor_map.find_opt (runtime_id, conversation_id) cursors
;;
let set_cursor cursors (cursor : cursor) =
  Cursor_map.add (cursor.runtime_id, cursor.conversation_id) cursor cursors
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
     none, and the ledger row says so in cost_usd_source. *)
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
    ; "cache_creation_input_tokens", Json_util.int_opt_to_json sample.cache_creation_input_tokens
    ; "cache_read_input_tokens", Json_util.int_opt_to_json sample.cache_read_input_tokens
    ; "cost_usd", Json_util.float_opt_to_json sample.cost_usd
    ]
;;

open Result.Syntax

let exact_fields expected fields =
  let names = List.map fst fields in
  List.length names = List.length expected
  && List.for_all (fun name -> List.mem name expected) names
  && List.length names = List.length (List.sort_uniq String.compare names)
;;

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

let sample_of_json = function
  | `Assoc fields
    when exact_fields
           [ "input_tokens"
           ; "output_tokens"
           ; "cache_creation_input_tokens"
           ; "cache_read_input_tokens"
           ; "cost_usd"
           ]
           fields ->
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
  | _ -> Error "usage sample fields are not exact"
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
  | `Assoc fields
    when exact_fields [ "kind"; "runtime_id"; "conversation_id"; "position" ] fields ->
    let* kind = string_field "kind" fields in
    if not (String.equal kind "conversation_counter")
    then Error (Printf.sprintf "unknown usage basis %S" kind)
    else
      let* runtime_id = string_field "runtime_id" fields in
      let* conversation_id = string_field "conversation_id" fields in
      let* position_raw = string_field "position" fields in
      let* position = position_of_string position_raw in
      Ok (Conversation_counter { runtime_id; conversation_id; position })
  | _ -> Error "usage basis fields are not exact"
;;

let cursor_to_json cursor =
  `Assoc
    [ "runtime_id", `String cursor.runtime_id
    ; "conversation_id", `String cursor.conversation_id
    ; "cumulative", sample_to_json cursor.cumulative
    ]
;;

let cursor_of_json = function
  | `Assoc fields when exact_fields [ "runtime_id"; "conversation_id"; "cumulative" ] fields ->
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
    else Ok { runtime_id; conversation_id; cumulative }
  | _ -> Error "usage cursor fields are not exact"
;;

let cursors_to_json cursors =
  match Cursor_map.bindings cursors with
  | [] -> `Null
  | [_, cursor] -> cursor_to_json cursor
  | bindings -> `List (List.map (fun (_, cursor) -> cursor_to_json cursor) bindings)
;;

let cursors_of_json = function
  | `Null -> Ok empty_cursors
  | `List entries ->
    List.fold_left
      (fun result entry ->
         let* cursors = result in
         let* cursor = cursor_of_json entry in
         let key = cursor.runtime_id, cursor.conversation_id in
         if Cursor_map.mem key cursors
         then Error "duplicate usage cursor identity"
         else Ok (set_cursor cursors cursor))
      (Ok empty_cursors)
      entries
  | json -> Result.map (set_cursor empty_cursors) (cursor_of_json json)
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

let of_json = function
  | `Assoc fields
    when exact_fields
           [ "observation"; "usage_scope"; "basis"; "delta"; "status"; "observed_at" ]
           fields ->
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
  | _ -> Error "usage resolution fields are not exact"
;;

(* A cache count's delta is a count only when both counts were reported: a
   count the runtime did not report is not a count of zero. *)
let reported_count_delta current previous =
  match current, previous with
  | Some current, Some previous -> Some (current - previous)
  | None, (Some _ | None) | Some _, None -> None
;;

let subtract current previous =
  (* Whether the counter went back decides the status and the cost delta, and
     spend reads those. Spend's reading answers it, so a cache count that only
     one side reported changes neither. *)
  let spend_current = spend_usage current in
  let spend_previous = spend_usage previous in
  let nonnegative a b = a >= b in
  if
    not
      (nonnegative spend_current.input_tokens spend_previous.input_tokens
       && nonnegative spend_current.output_tokens spend_previous.output_tokens
       && nonnegative
            spend_current.cache_creation_input_tokens
            spend_previous.cache_creation_input_tokens
       && nonnegative
            spend_current.cache_read_input_tokens
            spend_previous.cache_read_input_tokens)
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
         ( { input_tokens = current.input_tokens - previous.input_tokens
           ; output_tokens = current.output_tokens - previous.output_tokens
           ; cache_creation_input_tokens =
               reported_count_delta
                 current.cache_creation_input_tokens
                 previous.cache_creation_input_tokens
           ; cache_read_input_tokens =
               reported_count_delta
                 current.cache_read_input_tokens
                 previous.cache_read_input_tokens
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
    (match cursor with
     | Some previous
       when String.equal previous.runtime_id runtime_id
            && String.equal previous.conversation_id conversation_id ->
       (match subtract sample previous.cumulative with
        | Some (delta, status) ->
          { observation; basis; delta = Some delta; status; observed_at }, next_cursor
        | None ->
          (* The counter went backwards inside the same conversation. The
             delta is still not guessed -- this turn is reported as
             [Counter_regressed] with no delta, never as a reset that would
             charge the whole observation. But the cursor moves to what was
             observed, the same way [Baseline_missing] re-establishes one:
             keeping the old peak made every later turn [Counter_regressed]
             until the counter climbed past it, so one regression stopped
             the keeper's totals for many turns instead of losing one
             (#32463). Observations reach [resolve] one settled turn at a
             time (keeper_unified_turn_success.ml), so we trust a lower value
             as the counter's new position. If it was a transient frame, the
             next turn over-counts by at most (old peak - observed), once;
             keeping the old peak instead under-counted without bound. *)
          ( { observation; basis; delta = None; status = Counter_regressed; observed_at }
          , next_cursor ))
     | Some _ | None ->
       ( { observation; basis; delta = None; status = Baseline_missing; observed_at }
       , next_cursor ))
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
