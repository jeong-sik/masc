type inference_identity =
  { trace_id : string
  ; keeper_turn_id : int
  ; agent_core_turn_ordinal : int
  }

type source =
  | Manual_cli
  | Auto_trajectory of inference_identity

type attempt_reading =
  { routing_run_id : string
  ; lane_attempt_index : int
  ; runtime_id : string
  ; reading_index : int
  }

type usage_projection =
  | Raw_observation of Runtime_usage_scope.t
  | Resolved_delta
  | Resolved_attempt_delta of attempt_reading

type observed_usage = {
  input : int option;
  output : int option;
  price : float option;
}

type usage =
  | Usage_missing
  | Usage_partial of observed_usage
  | Usage_reported of
      { input_tokens : int
      ; output_tokens : int
      ; cost_usd : float
      }

type t =
  { agent : string
  ; task_id : string option
  ; model : string
  ; usage : usage
  ; usage_projection : usage_projection
  ; timestamp : string
  ; ts_unix : float
  ; source : source
  }

type decode_error =
  { field : string
  ; expectation : string
  }

open Result.Syntax

let decode_error_to_string error =
  Printf.sprintf "%s %s" error.field error.expectation
;;

let invalid field expectation = Error { field; expectation }

;;

let required_string fields key =
  match List.assoc_opt key fields with
  | Some (`String value) ->
    (match String_util.trim_nonempty value with
     | Some value -> Ok value
     | None -> invalid key "must be a non-empty string")
  | _ -> invalid key "must be a non-empty string"
;;

let required_nullable_string fields key =
  match List.assoc_opt key fields with
  | Some `Null -> Ok None
  | Some (`String value) ->
    (match String_util.trim_nonempty value with
     | Some value -> Ok (Some value)
     | None -> invalid key "must be null or a non-empty string")
  | _ -> invalid key "must be null or a non-empty string"
;;

let required_bool fields key =
  match List.assoc_opt key fields with
  | Some (`Bool value) -> Ok value
  | _ -> invalid key "must be a boolean"
;;

let required_int fields key =
  match List.assoc_opt key fields with
  | Some (`Int value) -> Ok value
  | _ -> invalid key "must be an integer"
;;

let required_positive_int fields key =
  let* value = required_int fields key in
  if value > 0 then Ok value else invalid key "must be a positive integer"
;;

let required_nonnegative_int fields key =
  let* value = required_int fields key in
  if value >= 0 then Ok value else invalid key "must be a non-negative integer"
;;

let required_finite_float fields key =
  let value =
    match List.assoc_opt key fields with
    | Some (`Float value) -> Some value
    | Some (`Int value) -> Some (Float.of_int value)
    | _ -> None
  in
  match value with
  | Some value when Float.is_finite value -> Ok value
  | _ -> invalid key "must be a finite number"
;;

let required_null fields key =
  match List.assoc_opt key fields with
  | Some `Null -> Ok ()
  | _ -> invalid key "must be null"
;;

let source_to_string = function
  | Manual_cli -> "manual_cli"
  | Auto_trajectory _ -> "auto_trajectory"
;;

let usage_projection_to_string = function
  | Raw_observation _ -> "raw_observation"
  | Resolved_delta -> "resolved_delta"
  | Resolved_attempt_delta _ -> "resolved_attempt_delta"
;;

let routing_run_id_field = "routing_run_id"
let lane_attempt_index_field = "lane_attempt_index"
let runtime_id_field = "runtime_id"
let reading_index_field = "reading_index"

let usage_scope_field = "usage_scope"

(* A raw row carries the scope of its counts; without it the counts cannot
   be read, so a row that lacks it, or names a scope this build does not
   know, is a decode error. *)
let raw_observation_scope_of_fields fields =
  match List.assoc_opt usage_scope_field fields with
  | None -> invalid usage_scope_field "is required on a raw_observation row"
  | Some (`String wire) ->
    (match Runtime_usage_scope.of_string wire with
     | Some scope -> Ok scope
     | None -> invalid usage_scope_field "must name a runtime usage scope")
  | Some _ -> invalid usage_scope_field "must be a string"
;;

let required_index fields key =
  match List.assoc_opt key fields with
  | Some (`Int value) when value >= 0 -> Ok value
  | _ -> invalid key "must be a non-negative integer"
;;

let usage_projection_of_fields fields source =
  let* projection = required_string fields "usage_projection" in
  let resolved_scope_null projection =
    match List.assoc_opt usage_scope_field fields with
    | None | Some `Null -> Ok ()
    | Some _ -> invalid usage_scope_field ("must be null for " ^ projection)
  in
  match projection with
  | "resolved_delta" ->
    let* () = resolved_scope_null projection in
    Ok Resolved_delta
  | "resolved_attempt_delta" ->
    (match source with
     | Auto_trajectory _ ->
       let* () = resolved_scope_null projection in
       let* routing_run_id = required_string fields routing_run_id_field in
       let* lane_attempt_index = required_index fields lane_attempt_index_field in
       let* runtime_id = required_string fields runtime_id_field in
       let* reading_index = required_index fields reading_index_field in
       Ok
         (Resolved_attempt_delta
            { routing_run_id; lane_attempt_index; runtime_id; reading_index })
     | Manual_cli ->
       invalid "usage_projection" "must be resolved_delta for manual_cli")
  | "raw_observation" ->
    (match source with
     | Auto_trajectory _ ->
       let* scope = raw_observation_scope_of_fields fields in
       Ok (Raw_observation scope)
     | Manual_cli ->
       invalid "usage_projection" "must be resolved_delta for manual_cli")
  | _ ->
    invalid
      "usage_projection"
      "must be raw_observation, resolved_delta or resolved_attempt_delta"
;;

let compare_inference_identity left right =
  let by_trace = String.compare left.trace_id right.trace_id in
  if by_trace <> 0
  then by_trace
  else (
    let by_keeper_turn = Int.compare left.keeper_turn_id right.keeper_turn_id in
    if by_keeper_turn <> 0
    then by_keeper_turn
    else Int.compare left.agent_core_turn_ordinal right.agent_core_turn_ordinal)
;;

type inference_key =
  | Turn_inference of inference_identity
  | Attempt_inference of
      { turn : inference_identity
      ; attempt : attempt_reading
      }

let compare_attempt_reading left right =
  let by_run = String.compare left.routing_run_id right.routing_run_id in
  if by_run <> 0
  then by_run
  else (
    let by_lane = Int.compare left.lane_attempt_index right.lane_attempt_index in
    if by_lane <> 0 then by_lane else Int.compare left.reading_index right.reading_index)
;;

let compare_inference_key left right =
  match left, right with
  | Turn_inference left, Turn_inference right -> compare_inference_identity left right
  | Turn_inference _, Attempt_inference _ -> -1
  | Attempt_inference _, Turn_inference _ -> 1
  | Attempt_inference left, Attempt_inference right ->
    let by_turn = compare_inference_identity left.turn right.turn in
    if by_turn <> 0 then by_turn else compare_attempt_reading left.attempt right.attempt
;;

let inference_key row =
  match row.source, row.usage_projection with
  | Manual_cli, (Raw_observation _ | Resolved_delta | Resolved_attempt_delta _) -> None
  | Auto_trajectory turn, (Raw_observation _ | Resolved_delta) -> Some (Turn_inference turn)
  | Auto_trajectory turn, Resolved_attempt_delta attempt ->
    Some (Attempt_inference { turn; attempt })
;;

let source_of_fields fields =
  let* source = required_string fields "source" in
  match source with
  | "manual_cli" ->
    let* () = required_null fields "trace_id" in
    let* () = required_null fields "keeper_turn_id" in
    let* () = required_null fields "agent_core_turn_ordinal" in
    Ok Manual_cli
  | "auto_trajectory" ->
    let* trace_id = required_string fields "trace_id" in
    let* keeper_turn_id = required_positive_int fields "keeper_turn_id" in
    let* agent_core_turn_ordinal =
      required_nonnegative_int fields "agent_core_turn_ordinal"
    in
    Ok (Auto_trajectory { trace_id; keeper_turn_id; agent_core_turn_ordinal })
  | _ -> invalid "source" "must be manual_cli or auto_trajectory"
;;

let occurrences fields key =
  List.filter_map (fun (name, value) ->
    if String.equal key name then Some value else None) fields
;;

(* Older readers require a gap's three top-level amounts to be null.
   Only a raw row can add this independently observed evidence. Reject
   malformed or contradictory parts before any reader sees a number. *)
let partial_of_fields fields =
  let nullable key read =
    match occurrences fields key with
    | [ `Null ] -> Ok None
    | [ _ ] -> Result.map Option.some (read fields key)
    | [] | _ :: _ :: _ -> invalid key "must occur once in partial_usage"
  in
  let* input = nullable "input_tokens" required_nonnegative_int in
  let* output = nullable "output_tokens" required_nonnegative_int in
  let* price = nullable "cost_usd" required_finite_float in
  if List.length fields <> 3 || Option.exists (fun amount -> amount < 0.) price
  then invalid "partial_usage" "unexpected field or negative price"
  else
    match input, output, price with
    | Some _, Some _, _ | None, None, None ->
      invalid "partial_usage" "expected an incomplete report with at least one measurement"
    | Some _, None, _ | None, Some _, _ | None, None, Some _ ->
      Ok (Usage_partial { input; output; price })
;;

let usage_of_fields fields source projection =
  let* usage_missing = required_bool fields "usage_missing" in
  let partial = occurrences fields "partial_usage" in
  if usage_missing
  then (
    match source with
    | Manual_cli -> invalid "usage_missing" "must be false for manual_cli"
    | Auto_trajectory _ ->
      let* () = required_null fields "input_tokens" in
      let* () = required_null fields "output_tokens" in
      let* () = required_null fields "cost_usd" in
      (match projection, partial with
       | _, [] -> Ok Usage_missing
       | Raw_observation _, [ `Assoc counts ] -> partial_of_fields counts
       | (Raw_observation _ | Resolved_delta | Resolved_attempt_delta _), _ :: _ ->
         invalid "partial_usage" "expected one object on a raw observation"))
  else if partial <> [] then invalid "partial_usage" "cannot accompany complete usage"
  else (
    let* input_tokens = required_int fields "input_tokens" in
    let* output_tokens = required_int fields "output_tokens" in
    let* cost_usd = required_finite_float fields "cost_usd" in
    match source with
    | Manual_cli
      when input_tokens < 0 || output_tokens < 0 || Float.compare cost_usd 0.0 < 0 ->
      invalid
        "manual_cli usage"
        "must contain non-negative token counts and cost_usd"
    | Manual_cli | Auto_trajectory _ ->
      Ok (Usage_reported { input_tokens; output_tokens; cost_usd }))
;;

let of_json = function
  | `Assoc fields ->
    let* agent = required_string fields "agent" in
    let* task_id = required_nullable_string fields "task_id" in
    let* model = required_string fields "model" in
    let* timestamp = required_string fields "timestamp" in
    let* ts_unix =
      match Masc_domain.parse_iso8601_opt timestamp with
      | Some value -> Ok value
      | None -> invalid "timestamp" "must be a valid ISO-8601 value"
    in
    let* source = source_of_fields fields in
    let* usage_projection = usage_projection_of_fields fields source in
    let* usage = usage_of_fields fields source usage_projection in
    Ok { agent; task_id; model; usage; usage_projection; timestamp; ts_unix; source }
  | _ -> invalid "cost row" "must be a JSON object"
;;

type cost_reporting =
  | Cost_complete
  | Cost_incomplete

let manual_input = "manual_input_tokens_reported"
let manual_output = "manual_output_tokens_reported"
let manual_cost = "manual_cost_reported"

let usable_counters fields =
  Usage_counter_evidence.permits_counters (Usage_counter_evidence.declaration fields)
;;

let observed_cache_tokens json =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  let read key =
    match occurrences fields key with
    | [] | [`Null] -> Ok None
    | [`Int n] when n >= 0 -> Ok (Some n)
    | _ -> Error ()
  in
  if occurrences fields "usage_missing" = [`Bool false] && usable_counters fields
  then
    match read "cache_read_tokens", read "cache_creation_tokens" with
    | Ok reads, Ok writes -> reads, writes
    | Error (), _ | Ok _, Error () -> None, None
  else None, None
;;

(* This predicate also reads earlier ledger rows. A label describes the
   amount on that row. It cannot turn a rejected amount into a charge. *)
let cost_reporting_of_json json =
  let fields = match json with `Assoc fields -> fields | _ -> [] in
  let field = occurrences fields in
  let amount =
    match field "cost_usd" with
    | [`Float n] when n >= 0. && Float.is_finite n -> Some n
    | [`Int n] when n >= 0 -> Some (Float.of_int n)
    | _ -> None
  in
  match amount, field "usage_missing" with
  | Some cost, [`Bool false] ->
    let source = field "cost_usd_source" in
    let status = field "cost_status" in
    let complete condition = if condition then Cost_complete else Cost_incomplete in
    (match field manual_cost, field "cost_status_reason" with
     | [`Bool true], [] when field "source" = [`String "manual_cli"]
                              && source = [] && status = [] -> Cost_complete
     | _ :: _, _ -> Cost_incomplete
     | [], reason when field "source" = [`String "manual_cli"] ->
       complete (source = [] && status = [] && reason = [] && cost > 0.)
     | [], [`String "no_billable_tokens"] ->
       let zero key = match field key with [`Int 0] -> true | _ -> false in
       let no_cache key =
         match field key with [] | [`Null] | [`Int 0] -> true | _ -> false
       in
       complete
         (cost = 0. && usable_counters fields && zero "input_tokens" && zero "output_tokens"
          && no_cache "cache_read_tokens" && no_cache "cache_creation_tokens"
          && (match source with
              | [] | [`String "reported_zero"] | [`String "agent_core_cost_unreported"] -> true
              | _ -> false)
          && (match status with [] | [`String "no_tokens"] -> true | _ -> false)
          && (match field "pricing_issues" with [] | [`List []] -> true | _ -> false))
     | [], (([] | [`String "agent_core_reported_cost"]) as reason) ->
       let reported =
         match source with
         | [`String "computed"] -> cost > 0.
         | [`String "reported_zero"] -> cost = 0.
         | [] -> cost > 0. || reason <> []
         | _ -> false
       in
       complete (reported && (match status with [] | [`String "reported"] -> true | _ -> false))
     | _ -> Cost_incomplete)
  | _ -> Cost_incomplete
;;

let observed_usage row json =
  match row.usage with
  | Usage_missing -> { input = None; output = None; price = None }
  | Usage_partial reading -> reading
  | Usage_reported { input_tokens; output_tokens; cost_usd } ->
    let fields = match json with `Assoc fields -> fields | _ -> [] in
    let usable = usable_counters fields in
    let tokens key name value =
      if not usable || value < 0 || occurrences fields name <> [`Int value] then None
      else
        match row.source with
        | Auto_trajectory _ -> Some value
        | Manual_cli ->
          match occurrences fields key with
          | [`Bool true] -> Some value
          | [] when value > 0 -> Some value
          | _ -> None
    in
    let price =
      match cost_reporting_of_json json with
      | Cost_complete -> Some cost_usd
      | Cost_incomplete -> None
    in
    { input = tokens manual_input "input_tokens" input_tokens
    ; output = tokens manual_output "output_tokens" output_tokens
    ; price }
;;

let reserved_fields =
  [ "agent"
  ; "task_id"
  ; "model"
  ; "input_tokens"
  ; "output_tokens"
  ; "cost_usd"
  ; "usage_missing"
  ; "partial_usage"
  ; "usage_projection"
  ; "usage_scope"
  ; "timestamp"
  ; "ts_unix"
  ; "source"
  ; "trace_id"
  ; "keeper_turn_id"
  ; "agent_core_turn_ordinal"
  ]
;;

let to_json ?(extra_fields = []) row =
  let input_tokens, output_tokens, cost_usd, usage_missing, partial =
    match row.usage with
    | Usage_missing -> `Null, `Null, `Null, true, []
    | Usage_partial { input; output; price } ->
      let measured =
        `Assoc
          [ "input_tokens", Json_encode.int_opt input
          ; "output_tokens", Json_encode.int_opt output
          ; "cost_usd", Json_encode.float_opt price ]
      in
      `Null, `Null, `Null, true, [ "partial_usage", measured ]
    | Usage_reported { input_tokens; output_tokens; cost_usd } ->
      `Int input_tokens, `Int output_tokens, `Float cost_usd, false, []
  in
  let trace_id, keeper_turn_id, agent_core_turn_ordinal =
    match row.source with
    | Manual_cli -> `Null, `Null, `Null
    | Auto_trajectory identity ->
      ( `String identity.trace_id
      , `Int identity.keeper_turn_id
      , `Int identity.agent_core_turn_ordinal )
  in
  (* An attempt row's reading is part of its identity, so the row writes it
     and a caller's field of the same name cannot replace it. *)
  let attempt_fields =
    match row.usage_projection with
    | Resolved_attempt_delta attempt ->
      [ routing_run_id_field, `String attempt.routing_run_id
      ; lane_attempt_index_field, `Int attempt.lane_attempt_index
      ; runtime_id_field, `String attempt.runtime_id
      ; reading_index_field, `Int attempt.reading_index
      ]
    | Raw_observation _ | Resolved_delta -> []
  in
  let extra_fields =
    List.filter
      (fun (key, _) ->
         not (List.mem key reserved_fields || List.mem_assoc key attempt_fields))
      extra_fields
  in
  `Assoc
    ([ "agent", `String row.agent
     ; "task_id", Json_encode.string_opt row.task_id
     ; "model", `String row.model
     ; "input_tokens", input_tokens
     ; "output_tokens", output_tokens
     ; "cost_usd", cost_usd
     ; "usage_missing", `Bool usage_missing
     ; "usage_projection", `String (usage_projection_to_string row.usage_projection)
     ; ( usage_scope_field
       , match row.usage_projection with
         | Raw_observation scope -> `String (Runtime_usage_scope.to_string scope)
         | Resolved_delta | Resolved_attempt_delta _ -> `Null )
     ; "timestamp", `String row.timestamp
     ; "source", `String (source_to_string row.source)
     ; "trace_id", trace_id
     ; "keeper_turn_id", keeper_turn_id
     ; "agent_core_turn_ordinal", agent_core_turn_ordinal
     ]
     @ attempt_fields
     @ partial
     @ extra_fields)
;;

let manual_json ~agent ~task_id ~model ~ts_unix reading =
  let agent = String.trim agent and model = String.trim model in
  if agent = "" then Error "--agent is required for --log"
  else if model = "" then Error "--model is required for --log"
  else if Option.is_none reading.input && Option.is_none reading.output && Option.is_none reading.price
  then Error "--log requires at least one token count or charge"
  else if not (Float.is_finite ts_unix) then Error "manual cost timestamp must be finite"
  else if Option.exists (fun n -> n < 0) reading.input then Error "--input-tokens must be non-negative"
  else if Option.exists (fun n -> n < 0) reading.output then Error "--output-tokens must be non-negative"
  else if Option.exists (fun n -> not (Float.is_finite n) || n < 0.) reading.price
  then Error "--cost must be a finite non-negative number"
  else
    let usage = Usage_reported
      { input_tokens = Option.value ~default:0 reading.input
      ; output_tokens = Option.value ~default:0 reading.output
      ; cost_usd = Option.value ~default:0. reading.price }
    in
    let row =
      { agent; task_id; model; usage; usage_projection = Resolved_delta
      ; timestamp = Masc_domain.iso8601_of_unix_seconds ts_unix
      ; ts_unix; source = Manual_cli }
    in
    let provided v = `Bool (Option.is_some v) in
    Ok (to_json ~extra_fields:
      [ manual_input, provided reading.input
      ; manual_output, provided reading.output
      ; manual_cost, provided reading.price ] row)
;;

let store_of_masc_root masc_root =
  Dated_jsonl.open_store
    Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Costs)
;;

let store_of_base_path ~base_path =
  store_of_masc_root (Common.masc_dir_from_base_path ~base_path)
;;
