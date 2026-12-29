type 'a reading = Missing | Invalid | Reported of 'a

type turn =
  { input_tokens : int reading
  ; output_tokens : int reading
  ; cost_usd : float reading
  }

let tokens = function
  | `Int n when n >= 0 -> Reported n
  | _ -> Invalid
;;

let price = function
  | `Int n when n >= 0 -> Reported (float_of_int n)
  | `Float n when Float.is_finite n && n >= 0. -> Reported n
  | _ -> Invalid
;;

let read json =
  let members key =
    match json with
    | `Assoc fields -> List.filter_map (fun (k, v) -> if String.equal k key then Some v else None) fields
    | _ -> []
  in
  let trust = members "usage_trust" in
  let reading ?(independent = false) key decode =
    match members key, trust with
    | ([] | [ `Null ]), _ | _, [ `String "missing" ] -> Missing
    | [ value ], ([] | [ `String "trusted" ]) -> decode value
    | [ value ], [ `String "untrusted" ] when independent -> decode value
    | _ -> Invalid
  in
  { input_tokens = reading "input_tokens" tokens
  ; output_tokens = reading "output_tokens" tokens
  (* The activity producer keeps a reported charge even for anomalous
     tokens. A missing report remains missing, including old zero fill. *)
  ; cost_usd = reading ~independent:true "cost_usd" price
  }
;;

let fields turn =
  let value encode = function
    | Missing | Invalid -> `Null
    | Reported n -> encode n
  in
  [ "input_tokens", value (fun n -> `Int n) turn.input_tokens
  ; "output_tokens", value (fun n -> `Int n) turn.output_tokens
  ; "cost_usd", value (fun n -> `Float n) turn.cost_usd
  ]
;;

(* The accumulator starts with a representable sum. Once a sum stops fitting,
   a later value cannot make it a valid subtotal again. *)
type 'a measure =
  { sum : 'a option
  ; reported : int
  ; missing : int
  ; invalid : int
  }

module Cost = Keeper_cost_coverage

type t =
  { input : int measure
  ; output : int measure
  ; cost : Cost.t measure
  }

let initial zero = { sum = Some zero; reported = 0; missing = 0; invalid = 0 }
let empty = { input = initial 0; output = initial 0; cost = initial Cost.empty }

let observe plus acc = function
  | Missing -> { acc with missing = acc.missing + 1 }
  | Invalid -> { acc with invalid = acc.invalid + 1 }
  | Reported n ->
    { acc with reported = acc.reported + 1; sum = Option.bind acc.sum (fun sum -> plus sum n) }
;;

let add state turn =
  let add_tokens a b = if a > max_int - b then None else Some (a + b) in
  let add_price sum n = Cost.observe sum (Cost.Priced n) |> Result.to_option in
  { input = observe add_tokens state.input turn.input_tokens
  ; output = observe add_tokens state.output turn.output_tokens
  ; cost = observe add_price state.cost turn.cost_usd
  }
;;

let summary state =
  let describe encode field =
    let overflow = Option.is_none field.sum in
    let complete = field.reported > 0 && field.missing = 0 && field.invalid = 0 && not overflow in
    let subtotal =
      match field.sum with
      | Some sum when field.reported > 0 -> encode sum
      | Some _ | None -> `Null
    in
    ( (if complete then subtotal else `Null)
    , `Assoc
        [ "reported_turns", `Int field.reported
        ; "missing_turns", `Int field.missing
        ; "invalid_turns", `Int field.invalid
        ; "observed_sum", subtotal
        ; "overflow", `Bool overflow
        ; "complete", `Bool complete
        ] )
  in
  let input, input_coverage = describe (fun n -> `Int n) state.input in
  let output, output_coverage = describe (fun n -> `Int n) state.output in
  let cost, cost_coverage = describe (fun c -> `Float c.Cost.known_cost_usd) state.cost in
  [ "total_input_tokens", input
  ; "total_output_tokens", output
  ; "total_cost_usd", cost
  ; "usage_coverage",
    `Assoc
      [ "scope", `String "returned_completed_turns"
      ; "input_tokens", input_coverage
      ; "output_tokens", output_coverage
      ; "cost_usd", cost_coverage
      ]
  ]
;;
