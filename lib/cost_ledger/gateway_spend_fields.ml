type t =
  { billing_source : string option
  ; list_cost_usd : float option
  ; allowance_usd : float option
  }

let billing_source_key = "gateway_billing_source"
let list_cost_usd_key = "gateway_list_cost_usd"
let allowance_usd_key = "gateway_allowance_usd"

let label_or_null = function
  | Some label -> `String label
  | None -> `Null
;;

let amount_or_null = function
  | Some amount -> `Float amount
  | None -> `Null
;;

let to_fields = function
  | Some { billing_source; list_cost_usd; allowance_usd } ->
    [ billing_source_key, label_or_null billing_source
    ; list_cost_usd_key, amount_or_null list_cost_usd
    ; allowance_usd_key, amount_or_null allowance_usd
    ]
  | None ->
    [ billing_source_key, `Null
    ; list_cost_usd_key, `Null
    ; allowance_usd_key, `Null
    ]
;;

let of_json (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    let ( let* ) = Result.bind in
    let invalid key expected =
      Error (Printf.sprintf "cost row field %s must be %s" key expected)
    in
    let amount key =
      match List.assoc_opt key fields with
      | None | Some `Null -> Ok None
      | Some (`Float value) when Float.is_finite value && value >= 0.0 -> Ok (Some value)
      | Some (`Int value) when value >= 0 -> Ok (Some (float_of_int value))
      | Some _ -> invalid key "a non-negative number or null"
    in
    let* billing_source =
      match List.assoc_opt billing_source_key fields with
      | None | Some `Null -> Ok None
      | Some (`String label) when not (String.equal label "") -> Ok (Some label)
      | Some _ -> invalid billing_source_key "a non-empty string or null"
    in
    let* list_cost_usd = amount list_cost_usd_key in
    let* allowance_usd = amount allowance_usd_key in
    if Option.is_none billing_source
       && Option.is_none list_cost_usd
       && Option.is_none allowance_usd
    then Ok None
    else Ok (Some { billing_source; list_cost_usd; allowance_usd })
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error "cost row must be a JSON object"
;;
