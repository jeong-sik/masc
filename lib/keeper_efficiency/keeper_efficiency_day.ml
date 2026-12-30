(** See [.mli]. *)

type tool_timing = {
  measured : int;
  missing : int;
  invalid : int;
  subtotal_ms : float option;
  overflowed : bool;
}

type usage_coverage = {
  raw_only_turns : int;
  manual_rows : int;
  input_complete : bool;
  output_complete : bool;
}

type cost_observation = No_amount | Priced | Amount_overflow

type keeper_totals = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_pair_overflow : bool;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_observation : cost_observation;
  cost_complete : bool;
  usage_coverage : usage_coverage;
  calls : int;
  failed : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  tool_timing : tool_timing;
  tool_rows_complete : bool;
}

type gateway_row = {
  keeper : string;
  billing_source : string option;
  requests : int;
  requests_with_allowance : int;
  allowance_usd : float;
}

type turn_state = Raw_only | Has_delta
module Turn_map = Map.Make (Int)
module Keeper_map = Map.Make (String)

module Gateway_map = Map.Make (struct
    type t = string * string option

    let compare (keeper, source) (other_keeper, other_source) =
      match String.compare keeper other_keeper with
      | 0 -> Option.compare String.compare source other_source
      | order -> order
    ;;
  end)

(* One entry per named turn. A raw row cannot undo a later settlement. *)
type keeper_day = {
  by_turn : turn_state Turn_map.t;
  totals : keeper_totals;
}

type cost_coverage = {
  decoded : int;
  rejected : int;
  unattributed : int;
}

module Claims = Keeper_efficiency_claims

type t = {
  automatic : Claims.reading list;
  cost_rows : cost_coverage Keeper_map.t;
  unattributed_errors : int;
  tool_unattributed : int;
  tool_rejected : int Keeper_map.t;
  by_keeper : keeper_day Keeper_map.t;
  by_label : gateway_row Gateway_map.t;
}

let empty =
  { automatic = []; cost_rows = Keeper_map.empty; unattributed_errors = 0
  ; tool_unattributed = 0; tool_rejected = Keeper_map.empty
  ; by_keeper = Keeper_map.empty; by_label = Gateway_map.empty }

(* ------------------------------------------------------------------ *)
(* Sums. A row, a day, a month and the fleet are all [keeper_totals], and
   [add] is how each is made of the ones below it. *)

let no_timing = { measured=0; missing=0; invalid=0; subtotal_ms=None; overflowed=false }

let tool_ms (row : keeper_totals) =
  let t = row.tool_timing in
  if not row.tool_rows_complete || t.overflowed || t.measured <> row.calls
     || t.missing <> 0 || t.invalid <> 0
  then None
  else if row.calls = 0 then Some 0.
  else t.subtotal_ms
;;

let intact = { raw_only_turns = 0; manual_rows = 0; input_complete = true; output_complete = true }

let zero keeper : keeper_totals =
  { keeper
  ; turns = 0
  ; input_tokens = 0
  ; output_tokens = 0
  ; cache_read_tokens = None
  ; cache_creation_tokens = None
  ; cache_paired_read_tokens = 0
  ; cache_paired_input_tokens = 0
  ; cache_pair_overflow = false
  ; cache_hit_pct = None
  ; cost_usd = 0.0
  ; cost_observation = No_amount
  ; cost_complete = true
  ; usage_coverage = intact
  ; calls = 0
  ; failed = 0
  ; deferred = 0
  ; unsettled = 0
  ; malformed = 0
  ; tool_timing = no_timing
  ; tool_rows_complete = true
  }
;;

(* Each accepted reading is nonnegative. Coverage is tracked separately. *)
let add_int a b = if a > max_int - b then max_int else a + b
let add_float a b = Float.min Float.max_float (a +. b)

let add_timing a b =
  let observed =
    match a.subtotal_ms, b.subtotal_ms with
    | None, value | value, None -> value
    | Some x, Some y -> Some (x +. y)
  in
  let overflowed = a.overflowed || b.overflowed
    || Option.exists (fun total -> not (Float.is_finite total)) observed in
  { measured = add_int a.measured b.measured
  ; missing = add_int a.missing b.missing
  ; invalid = add_int a.invalid b.invalid
  ; subtotal_ms = if overflowed then None else observed
  ; overflowed }
;;

let add_reported a b =
  match a, b with
  | None, other | other, None -> other
  | Some a, Some b -> Some (add_int a b)
;;

let cache_hit_pct ~paired_read_tokens ~paired_input_tokens =
  let pair = Prompt_cache_counts.make ~input:paired_input_tokens
      ~read:(Some paired_read_tokens) ~write:None in
  Option.bind pair Prompt_cache_counts.percent
;;

let combine ~amount (a : keeper_totals) (b : keeper_totals) : keeper_totals =
  let cost_observation =
    match a.cost_observation, b.cost_observation with
    | Amount_overflow, _ | _, Amount_overflow -> Amount_overflow
    | No_amount, other | other, No_amount -> other
    | Priced, Priced -> if Float.is_finite amount then Priced else Amount_overflow
  in
  (* Clipping either side can manufacture a perfect hit. Once an
     aggregate overflows, a later sample cannot repair its denominator. *)
  let cache_pair_overflow =
    a.cache_pair_overflow || b.cache_pair_overflow
    || a.cache_paired_input_tokens > max_int - b.cache_paired_input_tokens
  in
  let paired_read_tokens, paired_input_tokens =
    if cache_pair_overflow then 0, 0
    else a.cache_paired_read_tokens + b.cache_paired_read_tokens,
         a.cache_paired_input_tokens + b.cache_paired_input_tokens
  in
  { keeper = b.keeper
  ; turns = add_int a.turns b.turns
  ; input_tokens = add_int a.input_tokens b.input_tokens
  ; output_tokens = add_int a.output_tokens b.output_tokens
  ; cache_read_tokens = add_reported a.cache_read_tokens b.cache_read_tokens
  ; cache_creation_tokens = add_reported a.cache_creation_tokens b.cache_creation_tokens
  ; cache_paired_read_tokens = paired_read_tokens
  ; cache_paired_input_tokens = paired_input_tokens
  ; cache_pair_overflow
  ; cache_hit_pct = cache_hit_pct ~paired_read_tokens ~paired_input_tokens
  ; cost_usd = Float.min Float.max_float amount
  ; cost_observation
  ; cost_complete = a.cost_complete && b.cost_complete && cost_observation <> Amount_overflow
  ; usage_coverage =
      { raw_only_turns = add_int a.usage_coverage.raw_only_turns b.usage_coverage.raw_only_turns
      ; manual_rows = add_int a.usage_coverage.manual_rows b.usage_coverage.manual_rows
      ; input_complete = a.usage_coverage.input_complete && b.usage_coverage.input_complete
                         && a.input_tokens <= max_int - b.input_tokens
      ; output_complete = a.usage_coverage.output_complete && b.usage_coverage.output_complete
                          && a.output_tokens <= max_int - b.output_tokens }
  ; calls = add_int a.calls b.calls
  ; failed = add_int a.failed b.failed
  ; deferred = add_int a.deferred b.deferred
  ; unsettled = add_int a.unsettled b.unsettled
  ; malformed = add_int a.malformed b.malformed
  ; tool_timing = add_timing a.tool_timing b.tool_timing
  ; tool_rows_complete = a.tool_rows_complete && b.tool_rows_complete
  }
;;

let add (a : keeper_totals) (b : keeper_totals) =
  combine ~amount:(a.cost_usd +. b.cost_usd) a b
;;

let total rows = List.fold_left add (zero "") rows

let accumulate totals (row : keeper_totals) =
  Keeper_map.update row.keeper
    (function None -> Some row | Some sum -> Some (add sum row)) totals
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

let gateway day = labels day.by_label

(* ------------------------------------------------------------------ *)
(* Rows *)

let change_keeper day name change =
  let keeper =
    match Keeper_map.find_opt name day.by_keeper with
    | Some keeper -> keeper
    | None -> { by_turn = Turn_map.empty; totals = zero name }
  in
  { day with by_keeper = Keeper_map.add name (change keeper) day.by_keeper }
;;

let add_totals day (row : keeper_totals) =
  change_keeper day row.keeper (fun keeper -> { keeper with totals = add keeper.totals row })
;;

(* The denominator is one daily turn per Keeper. Update its settlement
   state as rows arrive so a warm monthly read never scans the turn map. *)
let add_turn day name turn projection =
  let incoming =
    match projection with
    | Cost_ledger.Raw_observation _ -> Raw_only
    | Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _ -> Has_delta
  in
  change_keeper day name (fun keeper ->
    let update ~new_turn ~raw_delta =
      let totals = keeper.totals in
      let coverage = totals.usage_coverage in
      let usage_coverage =
        { coverage with raw_only_turns = coverage.raw_only_turns + raw_delta }
      in
      { by_turn = Turn_map.add turn incoming keeper.by_turn
      ; totals = { totals with turns = totals.turns + new_turn; usage_coverage } }
    in
    match Turn_map.find_opt turn keeper.by_turn, incoming with
    | None, Raw_only -> update ~new_turn:1 ~raw_delta:1
    | None, Has_delta -> update ~new_turn:1 ~raw_delta:0
    | Some Raw_only, Has_delta -> update ~new_turn:0 ~raw_delta:(-1)
    | Some Raw_only, Raw_only | Some Has_delta, (Raw_only | Has_delta) -> keeper)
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

let contribution ~manual_rows keeper (measured : Cost_ledger.observed_usage)
    cache_read_tokens cache_creation_tokens =
  let input_tokens = Option.value ~default:0 measured.input in
  let paired_read, paired_input =
    match Prompt_cache_counts.make ~input:input_tokens ~read:cache_read_tokens
            ~write:cache_creation_tokens with
    | Some pair -> pair.read, pair.input
    | None -> 0, 0
  in
  { (zero keeper) with
    input_tokens
  ; output_tokens = Option.value ~default:0 measured.output
  ; cache_read_tokens
  ; cache_creation_tokens
  ; cache_paired_read_tokens = paired_read
  ; cache_paired_input_tokens = paired_input
  ; cache_hit_pct = cache_hit_pct ~paired_read_tokens:paired_read ~paired_input_tokens:paired_input
  ; usage_coverage =
      { raw_only_turns = 0; manual_rows; input_complete = Option.is_some measured.input
      ; output_complete = Option.is_some measured.output }
  ; cost_usd = Option.value ~default:0. measured.price
  ; cost_observation = (match measured.price with None -> No_amount | Some _ -> Priced)
  ; cost_complete = Option.is_some measured.price
  }
;;

type month = {
  days : t list;
  settlements : (Q.t * keeper_totals) Keeper_map.t Claims.index;
}

(* Keep one exact price accumulator per owner, only in memory. A late
   append, the recount that follows a conflicting key, and a restored
   cache may visit the same automatic charges in different orders. *)
let credit totals (row : Claims.reading) =
  let item =
    contribution ~manual_rows:0 row.keeper row.measured row.cache_read row.cache_creation
  in
  let update prior =
    let sum, previous = match prior with
      | None -> Q.zero, zero row.keeper
      | Some pair -> pair
    in
    let sum = match row.measured.price with
      | Some price -> Q.add sum (Q.of_float price)
      | None -> sum
    in
    Some (sum, combine ~amount:(Q.to_float sum) previous item)
  in
  Keeper_map.update row.keeper update totals
;;

let collect ~previous days =
  let settlements =
    Claims.update ~empty:Keeper_map.empty ~credit
      ~previous:(Option.map (fun m -> m.settlements) previous)
      (List.map (fun (date, day) -> date, day.automatic) days)
  in
  { days = List.map snd days; settlements }
;;

let monthly_keepers ~reads_keeper { days; settlements } =
  let reject totals keeper =
    let gap =
      { (zero keeper) with cost_complete = false
      ; usage_coverage = { intact with input_complete = false; output_complete = false } }
    in
    Keeper_map.update keeper (function
      | None -> Some (Q.zero, gap)
      | Some (sum, previous) -> Some (sum, add previous gap)) totals
  in
  let credits, conflicts = Claims.visible ~reads_keeper ~credit ~reject settlements in
  let totals = Keeper_map.map snd credits in
  let totals, days_covered =
    List.fold_left (fun (totals, count) day ->
      let sums, observed =
        Keeper_map.fold (fun keeper { totals = row; by_turn = _ } (sums, observed) ->
          if reads_keeper keeper then accumulate sums row, true else sums, observed)
          day.by_keeper (totals, false)
      in
      sums, count + Bool.to_int observed)
      (totals, 0) days
  in
  let visible = Keeper_map.filter (fun keeper _ -> reads_keeper keeper) totals in
  List.map snd (Keeper_map.bindings visible), days_covered, conflicts
;;

let keepers day =
  let rows, _, _ =
    monthly_keepers ~reads_keeper:(Fun.const true) (collect ~previous:None ["day", day])
  in
  rows
;;

let add_cost_row day json =
  match Cost_ledger.of_json json with
  | Error _ ->
    (match Json_util.get_string_nonempty json "agent" with
     | None -> reject_cost_row day
     | Some keeper -> record_cost day keeper ~decoded:false)
  | Ok row ->
    let keeper = row.Cost_ledger.agent in
    let day = record_cost day keeper ~decoded:true in
    let key = Cost_ledger.inference_key row in
    let day =
      match key with
      | Some
          ( Cost_ledger.Turn_inference turn
          | Cost_ledger.Attempt_inference { turn; attempt = _ } ) ->
        add_turn day keeper turn.Cost_ledger.keeper_turn_id row.usage_projection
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
       let measured = Cost_ledger.observed_usage row json in
       let cache_read, cache_creation = Cost_ledger.observed_cache_tokens json in
       match key with
       | None ->
         add_totals day (contribution ~manual_rows:1 keeper measured cache_read cache_creation)
       | Some key ->
         let claim = { Claims.keeper; key; measured; cache_read; cache_creation } in
         { day with automatic = claim :: day.automatic })
;;

(* [record_kind] mirrors {!Keeper_tool_call_row.record_kind}'s wire strings.
   This library reads the ledger without depending on the whole [masc]
   library, so the string lives here and a test pins it against
   {!Keeper_tool_call_row.record_kind_of_string}. *)
let tool_call_record_kind = "tool_call"

let reject_tool_row day =
  { day with tool_unattributed = add_int day.tool_unattributed 1 }
;;

let reject_for day = function
  | None -> reject_tool_row day
  | Some keeper ->
    let increment n = Some (add_int (Option.value ~default:0 n) 1) in
    { day with tool_rejected = Keeper_map.update keeper increment day.tool_rejected }
;;

let tool_rows_rejected ~reads_keeper days =
  List.fold_left (fun total day ->
    Keeper_map.fold (fun keeper count acc ->
      if reads_keeper keeper then add_int acc count else acc)
      day.tool_rejected (add_int total day.tool_unattributed)) 0 days
;;

let tool_gap_for day keeper =
  day.tool_unattributed > 0 || Keeper_map.mem keeper day.tool_rejected
;;

(* [agent_name] names the caller and can differ from the ledger owner.
   Never infer a missing owner or choose between duplicate declarations. *)
let unique_text key = function
  | `Assoc fields ->
    (match List.filter (fun (field, _) -> String.equal key field) fields with
     | [_, `String text] when String.trim text <> "" -> Some text
     | _ -> None)
  | _ -> None
;;

let timing json =
  let invalid = { no_timing with invalid = 1 } in
  let observed ms =
    if Tool_measurement.valid_duration ms
    then { no_timing with measured = 1; subtotal_ms = Some ms }
    else invalid
  in
  match json with
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "duration_ms") fields with
     | [] | [_, `Null] -> { no_timing with missing = 1 }
     | [_, `Float ms] -> observed ms
     | [_, `Int ms] -> observed (float_of_int ms)
     | _ -> invalid)
  | _ -> invalid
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
  let keeper = unique_text "keeper" json in
  match unique_text "record_kind" json, keeper with
  | Some "lifecycle_event", _ -> day
  | Some kind, Some keeper when String.equal kind tool_call_record_kind ->
    let failed, deferred, unsettled, malformed = counts json in
    let tool_timing = timing json in
    add_totals day { (zero keeper) with calls = 1; failed; deferred; unsettled; malformed; tool_timing }
  | (Some _ | None), _ -> reject_for day keeper
;;

(* ------------------------------------------------------------------ *)
(* Stored form *)

let keeper_to_json (_name, { by_turn; totals }) =
  let raw, settled =
    Turn_map.fold (fun id state (raw, settled) ->
      match state with
      | Raw_only -> `Int id :: raw, settled
      | Has_delta -> raw, `Int id :: settled) by_turn ([], [])
  in
  `Assoc
    [ "keeper", `String totals.keeper
    ; "raw_only_turn_ids", `List (List.rev raw)
    ; "resolved_turn_ids", `List (List.rev settled)
    ; "manual_rows", `Int totals.usage_coverage.manual_rows
    ; "input_complete", `Bool totals.usage_coverage.input_complete
    ; "output_complete", `Bool totals.usage_coverage.output_complete
    ; "input_tokens", `Int totals.input_tokens
    ; "output_tokens", `Int totals.output_tokens
    ; "cache_read_tokens", Json_encode.int_opt totals.cache_read_tokens
    ; "cache_creation_tokens", Json_encode.int_opt totals.cache_creation_tokens
    ; "cache_paired_read_tokens", `Int totals.cache_paired_read_tokens
    ; "cache_paired_input_tokens", `Int totals.cache_paired_input_tokens
    ; "cache_pair_overflow", `Bool totals.cache_pair_overflow
    ; "cost_usd", `Float totals.cost_usd
    ; "cost_observation", `String (match totals.cost_observation with
        | No_amount -> "none" | Priced -> "priced" | Amount_overflow -> "overflow")
    ; "cost_complete", `Bool totals.cost_complete
    ; "calls", `Int totals.calls
    ; "failed", `Int totals.failed
    ; "deferred", `Int totals.deferred
    ; "unsettled", `Int totals.unsettled
    ; "malformed", `Int totals.malformed
    ; "duration_measured", `Int totals.tool_timing.measured
    ; "duration_missing", `Int totals.tool_timing.missing
    ; "duration_invalid", `Int totals.tool_timing.invalid
    ; "duration_overflowed", `Bool totals.tool_timing.overflowed
    ; "duration_subtotal_ms", Json_encode.float_opt totals.tool_timing.subtotal_ms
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
  let rejected (keeper, count) =
    `Assoc ["keeper", `String keeper; "count", `Int count] in
  [ "settlement_count", `Int (List.length day.automatic)
  ; "automatic", `List (List.map Claims.to_json day.automatic)
  ; "tool_unattributed", `Int day.tool_unattributed
  ; "tool_rejected", `List (List.map rejected (Keeper_map.bindings day.tool_rejected))
  ; "cost_rows", `List (List.map source (Keeper_map.bindings day.cost_rows))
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
  let read_turns field =
    let* entries = Decode.required_list_field json field in
    Decode.decode_list field turn_id_of_json entries
  in
  let* raw = read_turns "raw_only_turn_ids" in
  let* settled = read_turns "resolved_turn_ids" in
  let add_ids state acc ids =
    List.fold_left (fun map id -> Turn_map.add id state map) acc ids
  in
  let by_turn = add_ids Has_delta (add_ids Raw_only Turn_map.empty raw) settled in
  let raw_only_turns = List.length raw in
  let turns = raw_only_turns + List.length settled in
  let* () =
    if Turn_map.cardinal by_turn = turns && Turn_map.for_all (fun id _ -> id > 0) by_turn
    then Ok () else Error "duplicate or nonpositive turn"
  in
  let* manual_rows = int "manual_rows" in
  let* input_complete = Decode.required_bool_field json "input_complete" in
  let* output_complete = Decode.required_bool_field json "output_complete" in
  let* input_tokens = int "input_tokens" in
  let* output_tokens = int "output_tokens" in
  let* cache_read_tokens = Decode.required_nullable_int_field json "cache_read_tokens" in
  let* cache_creation_tokens =
    Decode.required_nullable_int_field json "cache_creation_tokens"
  in
  let* cache_paired_read_tokens = int "cache_paired_read_tokens" in
  let* cache_paired_input_tokens = int "cache_paired_input_tokens" in
  let* cache_pair_overflow = Decode.required_bool_field json "cache_pair_overflow" in
  let* () =
    if cache_paired_read_tokens > cache_paired_input_tokens
       || cache_paired_input_tokens > input_tokens
       || (cache_pair_overflow && cache_paired_input_tokens <> 0)
       || (match cache_read_tokens with
           | None -> cache_paired_read_tokens > 0
           | Some reads -> cache_paired_read_tokens > reads)
    then Error "inconsistent saved cache counters"
    else Ok ()
  in
  let* cost_usd = required_amount json "cost_usd" in
  let* cost_complete = Decode.required_bool_field json "cost_complete" in
  let* observation = Decode.required_string_field json "cost_observation" in
  let* cost_observation =
    match observation with
    | "none" when cost_usd = 0. -> Ok No_amount
    | "priced" -> Ok Priced
    | "overflow" when not cost_complete && cost_usd = Float.max_float -> Ok Amount_overflow
    | _ -> Error "invalid saved cost observation"
  in
  let* calls = int "calls" in
  let* failed = int "failed" in
  let* deferred = int "deferred" in
  let* unsettled = int "unsettled" in
  let* malformed = int "malformed" in
  let* () =
    if List.fold_left add_int 0 [failed; deferred; unsettled; malformed] > calls then
      Error "tool outcome counts exceed recorded calls" else Ok () in
  let* measured = int "duration_measured" in
  let* missing = int "duration_missing" in
  let* invalid = int "duration_invalid" in
  let* overflowed = Decode.required_bool_field json "duration_overflowed" in
  let* subtotal_ms =
    match Json_util.assoc_member_opt "duration_subtotal_ms" json with
    | Some `Null -> Ok None
    | Some _ -> Result.map Option.some (required_amount json "duration_subtotal_ms")
    | None -> Error "missing duration subtotal"
  in
  let* () =
    if measured > calls || missing > calls - measured || invalid <> calls - measured - missing
       || (overflowed && measured < 2)
       || (Option.is_some subtotal_ms <> (measured > 0 && not overflowed))
    then Error "duration coverage disagrees with tool calls"
    else Ok ()
  in
  let tool_timing = { measured; missing; invalid; subtotal_ms; overflowed } in
  let totals : keeper_totals =
    { keeper
    ; turns
    ; usage_coverage = { raw_only_turns; manual_rows; input_complete; output_complete }
    ; input_tokens
    ; output_tokens
    ; cache_read_tokens
    ; cache_creation_tokens
    ; cache_paired_read_tokens
    ; cache_paired_input_tokens
    ; cache_pair_overflow
    ; cache_hit_pct =
        cache_hit_pct
          ~paired_read_tokens:cache_paired_read_tokens
          ~paired_input_tokens:cache_paired_input_tokens
    ; cost_usd
    ; cost_observation
    ; cost_complete
    ; calls
    ; failed
    ; deferred
    ; unsettled
    ; malformed
    ; tool_timing
    ; tool_rows_complete = true
    }
  in
  Ok (keeper, { by_turn; totals })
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
  let* tool_unattributed = Decode.required_nonnegative_int_field json "tool_unattributed" in
  let* tool_rejected = Decode.required_list_field json "tool_rejected" in
  let* tool_rejected = Decode.decode_list "tool_rejected" (fun row ->
    let* keeper = Decode.required_string_field row "keeper" in
    let* count = Decode.required_nonnegative_int_field row "count" in
    if count = 0 || String.trim keeper = "" then Error "invalid tool rejection"
    else Ok (keeper, count)) tool_rejected in
  let* () =
    if Keeper_map.cardinal (Keeper_map.of_list tool_rejected) = List.length tool_rejected
    then Ok () else Error "duplicate keeper tool rejection"
  in
  let* rows = Decode.required_list_field json "automatic" in
  let* count = Decode.required_nonnegative_int_field json "settlement_count" in
  let* automatic = Decode.decode_list "automatic" Claims.of_json rows in
  let by_keeper = Keeper_map.of_list keepers in
  let marked =
    Keeper_map.fold (fun keeper owner map ->
      let resolved = Turn_map.filter (fun _ state -> state = Has_delta) owner.by_turn in
      if Turn_map.is_empty resolved then map else Keeper_map.add keeper resolved map)
      by_keeper Keeper_map.empty
  in
  let seen =
    List.fold_left (fun map (row : Claims.reading) ->
      let turn = match row.key with
        | Cost_ledger.Turn_inference turn | Cost_ledger.Attempt_inference { turn; _ } ->
          turn.keeper_turn_id in
      Keeper_map.update row.keeper (fun prior ->
        Some (Turn_map.add turn Has_delta (Option.value prior ~default:Turn_map.empty))) map)
      Keeper_map.empty automatic
  in
  let* () =
    if Keeper_map.cardinal by_keeper <> List.length keepers then Error "duplicate saved keeper"
    else if count <> List.length automatic || not (Keeper_map.equal (Turn_map.equal ( = )) marked seen)
    then Error "saved settlements and resolved turns disagree"
    else Ok ()
  in
  Ok { automatic; by_keeper; by_label = Gateway_map.of_list gateway
     ; tool_rejected = Keeper_map.of_list tool_rejected; tool_unattributed
     ; cost_rows = Keeper_map.of_list cost_rows; unattributed_errors }
;;
