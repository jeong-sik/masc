(** See [.mli]. *)

type keeper_totals = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  tool_ms : float;
}

type gateway_row = {
  keeper : string;
  billing_source : string option;
  requests : int;
  requests_with_allowance : int;
  allowance_usd : float;
}

module Int_set = Set.Make (Int)
module Keeper_map = Map.Make (String)

module Gateway_map = Map.Make (struct
    type t = string * string option

    let compare (keeper, source) (other_keeper, other_source) =
      match String.compare keeper other_keeper with
      | 0 -> Option.compare String.compare source other_source
      | order -> order
    ;;
  end)

(* [totals.turns] is the size of [turn_ids]. The ids stay because a later row
   can name a turn again, and a turn counts once. *)
type keeper_day = {
  turn_ids : Int_set.t;
  totals : keeper_totals;
}

type cost_coverage = {
  decoded : int;
  rejected : int;
  unattributed : int;
}

type t = {
  cost_rows : cost_coverage Keeper_map.t;
  unattributed_errors : int;
  by_keeper : keeper_day Keeper_map.t;
  by_label : gateway_row Gateway_map.t;
}

let empty = { cost_rows = Keeper_map.empty; unattributed_errors = 0; by_keeper = Keeper_map.empty; by_label = Gateway_map.empty }

(* ------------------------------------------------------------------ *)
(* Sums. A row, a day, a month and the fleet are all [keeper_totals], and
   [add] is how each is made of the ones below it. *)

let zero keeper : keeper_totals =
  { keeper
  ; turns = 0
  ; input_tokens = 0
  ; output_tokens = 0
  ; cache_read_tokens = None
  ; cache_creation_tokens = None
  ; cache_paired_read_tokens = 0
  ; cache_paired_input_tokens = 0
  ; cache_hit_pct = None
  ; cost_usd = 0.0
  ; cost_complete = true
  ; calls = 0
  ; failed = 0
  ; deferred = 0
  ; unsettled = 0
  ; malformed = 0
  ; tool_ms = 0.0
  }
;;

(* The amounts are never negative: every one is read through [amount] or
   [count] below, or comes from a sum of such. *)
let add_int a b = if a > max_int - b then max_int else a + b
let add_float a b = Float.min Float.max_float (a +. b)

let add_reported a b =
  match a, b with
  | None, other | other, None -> other
  | Some a, Some b -> Some (add_int a b)
;;

let cache_hit_pct ~paired_read_tokens ~paired_input_tokens =
  if paired_input_tokens = 0 then None
  else
    Some
      (Float.min 100.0
         (100.0 *. float_of_int paired_read_tokens /. float_of_int paired_input_tokens))
;;

let add (a : keeper_totals) (b : keeper_totals) : keeper_totals =
  let paired_read_tokens = add_int a.cache_paired_read_tokens b.cache_paired_read_tokens in
  let paired_input_tokens =
    add_int a.cache_paired_input_tokens b.cache_paired_input_tokens
  in
  { keeper = b.keeper
  ; turns = add_int a.turns b.turns
  ; input_tokens = add_int a.input_tokens b.input_tokens
  ; output_tokens = add_int a.output_tokens b.output_tokens
  ; cache_read_tokens = add_reported a.cache_read_tokens b.cache_read_tokens
  ; cache_creation_tokens = add_reported a.cache_creation_tokens b.cache_creation_tokens
  ; cache_paired_read_tokens = paired_read_tokens
  ; cache_paired_input_tokens = paired_input_tokens
  ; cache_hit_pct = cache_hit_pct ~paired_read_tokens ~paired_input_tokens
  ; cost_usd = add_float a.cost_usd b.cost_usd
  ; cost_complete = a.cost_complete && b.cost_complete
  ; calls = add_int a.calls b.calls
  ; failed = add_int a.failed b.failed
  ; deferred = add_int a.deferred b.deferred
  ; unsettled = add_int a.unsettled b.unsettled
  ; malformed = add_int a.malformed b.malformed
  ; tool_ms = add_float a.tool_ms b.tool_ms
  }
;;

let total rows = List.fold_left add (zero "") rows

let sum_keepers rows =
  List.fold_left
    (fun sums (row : keeper_totals) ->
       Keeper_map.update row.keeper
         (function
           | None -> Some row
           | Some sum -> Some (add sum row))
         sums)
    Keeper_map.empty rows
  |> Keeper_map.bindings
  |> List.map snd
;;

let add_label sums (row : gateway_row) =
  Gateway_map.update (row.keeper, row.billing_source)
    (function
      | None -> Some row
      | Some (sum : gateway_row) ->
        Some
          { row with
            requests = add_int sum.requests row.requests
          ; requests_with_allowance =
              add_int sum.requests_with_allowance row.requests_with_allowance
          ; allowance_usd = add_float sum.allowance_usd row.allowance_usd
          })
    sums
;;

let labels sums = List.map snd (Gateway_map.bindings sums)
let sum_gateway rows = labels (List.fold_left add_label Gateway_map.empty rows)

let keepers day =
  List.map (fun (_name, keeper) -> keeper.totals) (Keeper_map.bindings day.by_keeper)
;;

let gateway day = labels day.by_label

(* ------------------------------------------------------------------ *)
(* Rows *)

let count n = Int.max 0 n
let amount v = if Float.is_finite v && v > 0.0 then v else 0.0

let change_keeper day name change =
  let keeper =
    match Keeper_map.find_opt name day.by_keeper with
    | Some keeper -> keeper
    | None -> { turn_ids = Int_set.empty; totals = zero name }
  in
  { day with by_keeper = Keeper_map.add name (change keeper) day.by_keeper }
;;

let add_totals day (row : keeper_totals) =
  change_keeper day row.keeper (fun keeper -> { keeper with totals = add keeper.totals row })
;;

let add_turn day name turn =
  change_keeper day name (fun keeper ->
      if Int_set.mem turn keeper.turn_ids then keeper
      else
        { turn_ids = Int_set.add turn keeper.turn_ids
        ; totals = add keeper.totals { (zero name) with turns = 1 }
        })
;;

(* A damaged value skips the row, as a malformed row is skipped everywhere. *)
let add_gateway_spend day keeper json =
  match Gateway_spend_fields.of_json json with
  | Error _ | Ok None -> day
  | Ok (Some { Gateway_spend_fields.billing_source; allowance_usd; list_cost_usd = _ }) ->
    let requests_with_allowance, allowance_usd =
      match allowance_usd with
      | Some allowance -> 1, allowance
      | None -> 0, 0.0
    in
    let row =
      { keeper; billing_source; requests = 1; requests_with_allowance; allowance_usd }
    in
    { day with by_label = add_label day.by_label row }
;;

let cost_is_complete json =
  match Cost_ledger.cost_reporting_of_json json with
  | Cost_ledger.Cost_complete -> true
  | Cost_ledger.Cost_incomplete -> false
;;

let reported_tokens json name =
  match Json_util.get_int json name with
  | Some tokens when tokens >= 0 -> Some tokens
  | Some _ | None -> None
;;

let no_cost_rows = { decoded=0; rejected=0; unattributed=0 }

let reject_cost_row day =
  { day with unattributed_errors = add_int day.unattributed_errors 1 }

let record_cost day keeper ~decoded =
  let update prior =
    let rows = Option.value prior ~default:no_cost_rows in
    if decoded then Some {rows with decoded=add_int rows.decoded 1}
    else Some {rows with rejected=add_int rows.rejected 1} in
  { day with cost_rows = Keeper_map.update keeper update day.cost_rows }

let coverage ~reads_keeper days =
  List.fold_left (fun total day ->
    let total =
      { total with rejected=add_int total.rejected day.unattributed_errors
                 ; unattributed=add_int total.unattributed day.unattributed_errors } in
    Keeper_map.fold (fun keeper rows acc ->
      if reads_keeper keeper then
        { acc with decoded=add_int acc.decoded rows.decoded; rejected=add_int acc.rejected rows.rejected }
      else acc) day.cost_rows total) no_cost_rows days

let cost_gap_for day keeper =
  day.unattributed_errors > 0 ||
  Option.exists (fun rows -> rows.rejected > 0) (Keeper_map.find_opt keeper day.cost_rows)

let add_cost_row day json =
  match Cost_ledger.of_json json with
  | Error _ ->
    (match Json_util.get_string_nonempty json "agent" with
     | None -> reject_cost_row day
     | Some keeper -> record_cost day keeper ~decoded:false)
  | Ok row ->
    let keeper = row.Cost_ledger.agent in
    let day = record_cost day keeper ~decoded:true in
    let day =
      match Cost_ledger.inference_key row with
      | Some
          ( Cost_ledger.Turn_inference turn
          | Cost_ledger.Attempt_inference { turn; attempt = _ } ) ->
        add_turn day keeper turn.Cost_ledger.keeper_turn_id
      | None -> day
    in
    (match row.Cost_ledger.usage_projection with
     | Cost_ledger.Raw_observation Runtime_usage_scope.Per_request ->
       add_gateway_spend day keeper json
     | Cost_ledger.Raw_observation
         ( Runtime_usage_scope.Turn_total
         | Runtime_usage_scope.Conversation_cumulative
         | Runtime_usage_scope.Usage_scope_unavailable ) -> day
     | Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _ ->
       let cost_complete = cost_is_complete json in
       (match row.Cost_ledger.usage with
        | Cost_ledger.Usage_missing ->
          if cost_complete then day
          else add_totals day { (zero keeper) with cost_complete }
        | Cost_ledger.Usage_reported { input_tokens; output_tokens; cost_usd } ->
          let input_tokens = count input_tokens in
          let cache_read_tokens = reported_tokens json "cache_read_tokens" in
          let paired_read, paired_input =
            match cache_read_tokens with
            | Some read when input_tokens > 0 && read <= input_tokens -> read, input_tokens
            | Some _ | None -> 0, 0
          in
          add_totals day
            { (zero keeper) with
              input_tokens
            ; output_tokens = count output_tokens
            ; cache_read_tokens
            ; cache_creation_tokens = reported_tokens json "cache_creation_tokens"
            ; cache_paired_read_tokens = paired_read
            ; cache_paired_input_tokens = paired_input
            ; cost_usd = amount cost_usd
            ; cost_complete
            }))
;;

(* [record_kind] mirrors {!Keeper_tool_call_row.record_kind}'s wire strings.
   This library reads the ledger without depending on the whole [masc]
   library, so the string lives here and a test pins it against
   {!Keeper_tool_call_row.record_kind_of_string}. *)
let tool_call_record_kind = "tool_call"

let is_tool_call json =
  match Json_util.get_string json "record_kind" with
  | Some kind -> String.equal kind tool_call_record_kind
  | None -> false
;;

let keeper_of_tool_row json =
  match Json_util.get_string json "keeper" with
  | Some _ as keeper -> keeper
  | None -> Json_util.get_string json "agent_name"
;;

let counts json =
  match Tool_result.recorded_call_outcome json with
  | Recorded_succeeded -> 0, 0, 0, 0
  | Recorded_failed -> 1, 0, 0, 0
  | Recorded_deferred -> 0, 1, 0, 0
  | Recorded_unsettled -> 0, 0, 1, 0
  | Recorded_malformed -> 0, 0, 0, 1
;;

let add_tool_row day json =
  match keeper_of_tool_row json with
  | Some keeper when is_tool_call json ->
    let failed, deferred, unsettled, malformed = counts json in
    let tool_ms =
      match Json_util.get_float json "duration_ms" with
      | Some ms -> amount ms
      | None -> 0.0
    in
    add_totals day { (zero keeper) with calls = 1; failed; deferred; unsettled; malformed; tool_ms }
  | Some _ | None -> day
;;

(* ------------------------------------------------------------------ *)
(* Stored form *)

let keeper_to_json (_name, { turn_ids; totals }) =
  `Assoc
    [ "keeper", `String totals.keeper
    ; "turn_ids", `List (List.map (fun id -> `Int id) (Int_set.elements turn_ids))
    ; "input_tokens", `Int totals.input_tokens
    ; "output_tokens", `Int totals.output_tokens
    ; "cache_read_tokens", Json_encode.int_opt totals.cache_read_tokens
    ; "cache_creation_tokens", Json_encode.int_opt totals.cache_creation_tokens
    ; "cache_paired_read_tokens", `Int totals.cache_paired_read_tokens
    ; "cache_paired_input_tokens", `Int totals.cache_paired_input_tokens
    ; "cost_usd", `Float totals.cost_usd
    ; "cost_complete", `Bool totals.cost_complete
    ; "calls", `Int totals.calls
    ; "failed", `Int totals.failed
    ; "deferred", `Int totals.deferred
    ; "unsettled", `Int totals.unsettled
    ; "malformed", `Int totals.malformed
    ; "tool_ms", `Float totals.tool_ms
    ]
;;

let gateway_row_to_json (row : gateway_row) =
  `Assoc
    [ "keeper", `String row.keeper
    ; "billing_source", Json_encode.string_opt row.billing_source
    ; "requests", `Int row.requests
    ; "requests_with_allowance", `Int row.requests_with_allowance
    ; "allowance_usd", `Float row.allowance_usd
    ]
;;

let to_fields day =
  let source (keeper, rows) =
    `Assoc ["keeper", `String keeper; "decoded", `Int rows.decoded; "rejected", `Int rows.rejected] in
  [ "cost_rows", `List (List.map source (Keeper_map.bindings day.cost_rows))
  ; "unattributed_errors", `Int day.unattributed_errors
  ; "keepers", `List (List.map keeper_to_json (Keeper_map.bindings day.by_keeper))
  ; "gateway", `List (List.map gateway_row_to_json (gateway day))
  ]
;;

module Decode = Json_decode_fields

let required_amount json name =
  match Json_util.get_float json name with
  | Some value when Float.is_finite value && value >= 0.0 -> Ok value
  | Some _ | None -> Error (Printf.sprintf "field '%s' must be an amount" name)
;;

let turn_id_of_json = function
  | `Int id -> Ok id
  | _ -> Error "a turn id must be an int"
;;

let keeper_of_json json =
  let open Result.Syntax in
  let int = Decode.required_nonnegative_int_field json in
  let* keeper = Decode.required_string_field json "keeper" in
  let* turn_ids = Decode.required_list_field json "turn_ids" in
  let* turn_ids = Decode.decode_list "turn_ids" turn_id_of_json turn_ids in
  let turn_ids = Int_set.of_list turn_ids in
  let* input_tokens = int "input_tokens" in
  let* output_tokens = int "output_tokens" in
  let* cache_read_tokens = Decode.required_nullable_int_field json "cache_read_tokens" in
  let* cache_creation_tokens =
    Decode.required_nullable_int_field json "cache_creation_tokens"
  in
  let* cache_paired_read_tokens = int "cache_paired_read_tokens" in
  let* cache_paired_input_tokens = int "cache_paired_input_tokens" in
  let* cost_usd = required_amount json "cost_usd" in
  let* cost_complete = Decode.required_bool_field json "cost_complete" in
  let* calls = int "calls" in
  let* failed = int "failed" in
  let* deferred = int "deferred" in
  let* unsettled = int "unsettled" in
  let* malformed = int "malformed" in
  let* () =
    if List.fold_left add_int 0 [failed; deferred; unsettled; malformed] > calls then
      Error "tool outcome counts exceed recorded calls" else Ok () in
  let* tool_ms = required_amount json "tool_ms" in
  let totals : keeper_totals =
    { keeper
    ; turns = Int_set.cardinal turn_ids
    ; input_tokens
    ; output_tokens
    ; cache_read_tokens
    ; cache_creation_tokens
    ; cache_paired_read_tokens
    ; cache_paired_input_tokens
    ; cache_hit_pct =
        cache_hit_pct
          ~paired_read_tokens:cache_paired_read_tokens
          ~paired_input_tokens:cache_paired_input_tokens
    ; cost_usd
    ; cost_complete
    ; calls
    ; failed
    ; deferred
    ; unsettled
    ; malformed
    ; tool_ms
    }
  in
  Ok (keeper, { turn_ids; totals })
;;

let gateway_row_of_json json =
  let open Result.Syntax in
  let* keeper = Decode.required_string_field json "keeper" in
  let* billing_source = Decode.required_nullable_string_field json "billing_source" in
  let* requests = Decode.required_nonnegative_int_field json "requests" in
  let* requests_with_allowance =
    Decode.required_nonnegative_int_field json "requests_with_allowance"
  in
  let* allowance_usd = required_amount json "allowance_usd" in
  Ok
    ( (keeper, billing_source)
    , { keeper; billing_source; requests; requests_with_allowance; allowance_usd } )
;;

let of_json json =
  let open Result.Syntax in
  let* keepers = Decode.required_list_field json "keepers" in
  let* keepers = Decode.decode_list "keepers" keeper_of_json keepers in
  let* gateway = Decode.required_list_field json "gateway" in
  let* gateway = Decode.decode_list "gateway" gateway_row_of_json gateway in
  let decode_rows json =
    let* keeper = Decode.required_string_field json "keeper" in
    let* decoded = Decode.required_nonnegative_int_field json "decoded" in
    let* rejected = Decode.required_nonnegative_int_field json "rejected" in
    Ok (keeper, {decoded; rejected; unattributed=0}) in
  let* cost_rows = Decode.required_list_field json "cost_rows" in
  let* cost_rows = Decode.decode_list "cost_rows" decode_rows cost_rows in
  let* unattributed_errors = Decode.required_nonnegative_int_field json "unattributed_errors" in
  Ok { by_keeper = Keeper_map.of_list keepers; by_label = Gateway_map.of_list gateway
     ; cost_rows = Keeper_map.of_list cost_rows; unattributed_errors }
;;
