open Result.Syntax

(* In declaration order, never empty, no pointer twice. *)
type t = Json_pointer.t list

let takes_key : Webhook_protocol.t -> bool = function
  | Hmac_sha256_v1 | Bearer_v1 -> true
  | Masc_v1 | Standard_v1 | Github_v1 | Stripe_v1 | Slack_v1 | Discord_v1 | Linear_v1
  | Vercel_v1 | Cloudevents_v1 | Cloudevents_hmac_v1 -> false

let not_a_list = Error "webhook event_key must be a list of JSON Pointers"

let pointer = function
  | `String text ->
      Json_pointer.parse text |> Result.map_error (fun reason -> "webhook event_key: " ^ reason)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> not_a_list

let parse ~protocol ~deliver_when json =
  let* () =
    if takes_key protocol then Ok ()
    else Error ("webhook event_key is not for " ^ Webhook_protocol.to_string protocol
                ^ ", whose sender names its own deliveries") in
  let* key = match json with
    | `List [] -> Error "webhook event_key must name at least one field"
    | `List (_ :: _ as items) -> Masc_result_list.map pointer items
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> not_a_list in
  if List.compare_lengths key (List.sort_uniq Json_pointer.compare key) <> 0
  then Error "webhook event_key names a JSON Pointer twice"
  else
    let named wanted = List.exists (Json_pointer.equal wanted) key in
    match List.find_opt (fun read -> not (named read)) (Lane_webhook_condition.pointers deliver_when) with
    | None -> Ok key
    | Some left_out ->
        Error (Printf.sprintf "webhook event_key must also name '%s', which deliver_when reads"
                 (Json_pointer.to_string left_out))

let to_json key = `List (List.map (fun pointer -> `String (Json_pointer.to_string pointer)) key)

(* A string and an integer read back as they were sent. A number with a
   fraction or an exponent may not: two long ones can round to the same float,
   and two events would then share a name. *)
let is_value : Yojson.Safe.t -> bool = function
  | `Int _ | `Intlit _ -> true
  | `String text -> not (String_util.is_blank text)
  | `Null | `Bool _ | `Float _ | `List _ | `Assoc _ -> false

let name key payload =
  let values =
    List.sort Json_pointer.compare key
    |> List.filter_map (fun pointer ->
      match Json_pointer.find pointer payload with
      | Some value when is_value value -> Some (`List [ `String (Json_pointer.to_string pointer); value ])
      | Some _ | None -> None) in
  if List.compare_lengths values key = 0
  then Some ("event_key " ^ Agent_core_sha256.hex (Yojson.Safe.to_string (`List values)))
  else None
