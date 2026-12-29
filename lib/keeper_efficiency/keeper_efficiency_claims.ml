(** See [.mli]. *)

module Ledger = Cost_ledger

type reading = {
  key : Ledger.inference_key;
  keeper : string;
  measured : Ledger.observed_usage;
  cache_read : int option;
  cache_creation : int option;
}

(* This derived cache holds neither the whole cost row nor its raw telemetry.
   Use the ledger's own identity and comparison, including attempt ordinals. *)
let identity (turn : Ledger.inference_identity) =
  [ `String turn.trace_id; `Int turn.keeper_turn_id; `Int turn.agent_core_turn_ordinal ]
;;

let key_fields = function
  | Ledger.Turn_inference turn -> identity turn
  | Ledger.Attempt_inference { turn; attempt } ->
    identity turn @
      [ `String attempt.routing_run_id; `Int attempt.lane_attempt_index
      ; `String attempt.runtime_id; `Int attempt.reading_index ]
;;

let to_json row =
  let count = Json_encode.int_opt in
  `List
    [ `String row.keeper; `List (key_fields row.key)
    ; count row.measured.input; count row.measured.output; Json_encode.float_opt row.measured.price
    ; count row.cache_read; count row.cache_creation ]
;;

let name s = String.length s > 0 && String.equal (String.trim s) s

let key_of_fields = function
  | `String trace_id :: `Int keeper_turn_id :: `Int agent_core_turn_ordinal :: tail
    when name trace_id && keeper_turn_id > 0 && agent_core_turn_ordinal >= 0 ->
    let turn = { Ledger.trace_id; keeper_turn_id; agent_core_turn_ordinal } in
    (match tail with
     | [] -> Ok (Ledger.Turn_inference turn)
     | [ `String routing_run_id; `Int lane_attempt_index; `String runtime_id; `Int reading_index ]
       when name routing_run_id && name runtime_id && lane_attempt_index >= 0 && reading_index >= 0 ->
       let attempt = { Ledger.routing_run_id; lane_attempt_index; runtime_id; reading_index } in
       Ok (Ledger.Attempt_inference { turn; attempt })
     | _ -> Error "invalid saved attempt identity")
  | _ -> Error "invalid saved inference identity"
;;

let count = function
  | `Null -> Ok None
  | `Int n when n >= 0 -> Ok (Some n)
  | _ -> Error "invalid saved counter"
;;

let amount = function
  | `Null -> Ok None
  | `Int n when n >= 0 -> Ok (Some (float_of_int n))
  | `Float x when Float.is_finite x && x >= 0. -> Ok (Some x)
  | _ -> Error "invalid saved price"
;;

let of_json = function
  | `List [ `String keeper; `List fields; i; o; p; r; c ] when name keeper ->
    let open Result.Syntax in
    let* key = key_of_fields fields in
    let* input = count i in
    let* output = count o in
    let* price = amount p in
    let* cache_read = count r in
    let+ cache_creation = count c in
    { keeper; key; measured = { input; output; price }; cache_read; cache_creation }
  | _ -> Error "invalid saved automatic settlement"
;;

module Keys = Map.Make (struct
    type t = Ledger.inference_key
    let compare = Ledger.compare_inference_key
  end)
module Dates = Map.Make (String)

type 'a index = {
  batches : reading list Dates.t;
  unique : reading Keys.t;
  shared : reading list Keys.t;
  subtotal : 'a;
}

let fresh empty =
  { batches = Dates.empty; unique = Keys.empty; shared = Keys.empty; subtotal = empty }
;;

(* [newer] shares a tail with [older] precisely when this is an append.
   Physical identity is used only to avoid work: a copied list rebuilds. *)
let additions older newer rows =
  let rec loop acc rest =
    if rest == older then Some acc
    else
      match rest with
      | [] -> None
      | row :: rest -> loop (row :: acc) rest
  in
  loop rows newer
;;

let appended previous batches =
  if Dates.exists (fun date _ -> not (Dates.mem date batches)) previous then None
  else
    Dates.bindings batches |> List.rev |> List.fold_left (fun pending (date, newer) ->
      let open Option.Syntax in
      let* rows = pending in
      let older = Option.value (Dates.find_opt date previous) ~default:[] in
      additions older newer rows)
      (Some [])
;;

let update ~empty ~credit ~previous days =
  let batches = Dates.of_list days in
  let start = Option.value previous ~default:(fresh empty) in
  let start, incoming =
    match appended start.batches batches with
    | Some rows -> start, rows
    | None ->
      fresh empty, List.concat_map (fun (_, batch) -> List.rev batch) (Dates.bindings batches)
  in
  let register (index, recount) row =
    let key = row.key in
    match Keys.find_opt key index.shared with
    | Some others ->
      { index with shared = Keys.add key (row :: others) index.shared }, recount
    | None ->
      match Keys.find_opt key index.unique with
      | None ->
        { index with unique = Keys.add key row index.unique
                   ; subtotal = if recount then index.subtotal else credit index.subtotal row }, recount
      | Some first ->
        { index with unique = Keys.remove key index.unique
                   ; shared = Keys.add key [first; row] index.shared }, true
  in
  let index, recount = List.fold_left register (start, false) incoming in
  let subtotal =
    if recount then Keys.fold (fun _ row sums -> credit sums row) index.unique empty
    else index.subtotal
  in
  { index with batches; subtotal }
;;

let visible ~reads_keeper ~credit ~reject index =
  Keys.fold (fun _ claims (sum, n) ->
    match List.filter (fun row -> reads_keeper row.keeper) claims with
    | [] -> sum, n
    | [row] -> credit sum row, n
    | conflicting ->
      List.fold_left (fun (sum, n) row -> reject sum row.keeper, n + 1)
        (sum, n) conflicting)
    index.shared (index.subtotal, 0)
;;
