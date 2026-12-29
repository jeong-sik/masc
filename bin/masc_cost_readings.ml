open Result.Syntax

module Inferences = Map.Make (struct
  type t = Cost_ledger.inference_key
  let compare = Cost_ledger.compare_inference_key
end)

type 'a claim =
  | Outside
  | Selected of 'a
  | Conflict

type 'a t = {
  automatic : 'a claim Inferences.t;
  manual : 'a list;
}

let empty = { automatic = Inferences.empty; manual = [] }

let claim key value readings =
  let update = function
    | None -> Some (match value with Some x -> Selected x | None -> Outside)
    | Some Outside ->
        Some (match value with None -> Outside | Some _ -> Conflict)
    | Some (Conflict | Selected _) -> Some Conflict
  in
  { readings with automatic = Inferences.update key update readings.automatic }

let selected readings =
  Inferences.fold (fun _ claim (rows, conflicts) ->
      match claim with
      | Outside -> rows, conflicts
      | Conflict -> rows, conflicts + 1
      | Selected reading -> reading :: rows, conflicts)
    readings.automatic (readings.manual, 0)

let fields = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names = List.length (List.sort_uniq String.compare names)
    then Ok fields
    else Error "Duplicate field in a cost row in the queried day files"
  | _ -> Error "Expected a cost row object in the queried day files"

let has_padded_identity fields =
  List.exists (fun name ->
    match List.assoc_opt name fields with
    | Some (`String value) -> not (String.equal value (String.trim value))
    | _ -> false) ["agent"; "task_id"; "trace_id"; "routing_run_id"]

let outside window time =
  match window with
  | None -> false
  | Some (since, until) -> time < since || time > until

let outside_window window = function
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "timestamp") fields with
     | [_, `String timestamp] ->
         Option.exists (outside window) (Masc_domain.parse_iso8601_opt (String.trim timestamp))
     | _ -> false)
  | _ -> false

let add ~window ~include_manual ~select readings json =
  let decoded =
    let* extra = fields json in
    let* row = Result.map_error Cost_ledger.decode_error_to_string (Cost_ledger.of_json json) in
    Ok (extra, row)
  in
  match decoded with
  | Error detail -> if outside_window window json then Ok readings else Error detail
  | Ok (_, row) when outside window row.ts_unix -> Ok readings
  | Ok (extra, row) ->
    match row.usage_projection, Cost_ledger.inference_key row with
    | Raw_observation _, _ -> Ok readings
    | (Resolved_delta | Resolved_attempt_delta _), None when not include_manual -> Ok readings
    | (Resolved_delta | Resolved_attempt_delta _), key ->
      if has_padded_identity extra then Error "A settled inference has an ambiguous padded identity"
      else
        let value = select row (Cost_ledger.observed_usage row json) in
        match key, value with
        | Some id, value -> Ok (claim id value readings)
        | None, None -> Ok readings
        | None, Some item -> Ok { readings with manual = item :: readings.manual }
