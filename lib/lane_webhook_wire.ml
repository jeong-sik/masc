module Binding = Lane_webhook_binding
module Config = Lane_webhook_config
module Sha256 = Digestif.SHA256

let ( let* ) = Result.bind

type accepted = { delivery_id : string; payload : Yojson.Safe.t }
type error = Invalid_authentication | Invalid_payload of string
type message = { body : string; headers : (string * string) list }

let header_values name headers =
  List.filter_map (fun (key, value) ->
    if String.equal (String.lowercase_ascii key) name then Some value else None) headers

let one_header name headers =
  match header_values name headers with
  | [value] when value <> "" -> Ok value
  | _ -> Error Invalid_authentication

let valid_id id =
  id <> "" && String.for_all (fun c -> c >= '!' && c <= '~') id

let valid_standard_id id = valid_id id && not (String.contains id '.')

let parse_body body =
  if not (String.is_valid_utf_8 body) then Error "webhook body is not UTF-8"
  else
    try
      let json = Yojson.Safe.from_string body in
      let* _ = Lane_addon_json.canonical json in
      Ok json
    with Yojson.Json_error _ -> Error "webhook body is not valid JSON"

let masc_envelope body =
  let* json = parse_body body in
  match json with
  | `Assoc fields ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) fields with
       | ["delivery_id", `String delivery_id; "payload", payload] when valid_id delivery_id ->
           Ok {delivery_id; payload}
       | _ -> Error "expected a signed delivery_id and payload")
  | _ -> Error "expected a webhook envelope"

let payload ~protocol ~body =
  match protocol with
  | Config.Masc_v1 -> Result.map (fun event -> event.payload) (masc_envelope body)
  | Config.Standard_v1 -> parse_body body

let payload_result result = Result.map_error (fun why -> Invalid_payload why) result

let check_idempotency_header headers event =
  match header_values "idempotency-key" headers with
  | [] -> Ok event
  | [value] when String.equal value event.delivery_id -> Ok event
  | _ -> Error (Invalid_payload "Idempotency-Key disagrees with the signed delivery identifier")

let verify_masc inbound headers body =
  let* signature = one_header "x-masc-signature" headers in
  match Binding.authenticate inbound ~body ~signature with
  | Error _ -> Error Invalid_authentication
  | Ok () -> payload_result (masc_envelope body)

let signed_message id timestamp body = String.concat "." [id; timestamp; body]

let timestamp_in_window ~now ~tolerance value =
  value <> "" && Float.is_finite now && String.for_all (function '0'..'9' -> true | _ -> false) value
  && match Int64.of_string_opt value with
     | Some timestamp when timestamp >= 0L ->
         Float.abs (Float.floor now -. Int64.to_float timestamp) <= float_of_int tolerance
     | _ -> false

let verify_standard inbound ~now ~tolerance headers body =
  let* delivery_id = one_header "webhook-id" headers in
  let* timestamp = one_header "webhook-timestamp" headers in
  let* signatures = one_header "webhook-signature" headers in
  if not (valid_standard_id delivery_id && timestamp_in_window ~now ~tolerance timestamp)
  then Error Invalid_authentication
  else
    let message = signed_message delivery_id timestamp body in
    let verifies signature =
      match String.split_on_char ',' signature with
      | ["v1"; encoded] ->
          (match Base64.decode ~pad:true encoded with
           | Ok mac when String.length mac = Sha256.digest_size
                     && String.equal encoded (Base64.encode_string mac) ->
               Binding.verify_mac inbound ~message ~mac
           | Ok _ | Error _ -> false)
      | _ -> false in
    if List.exists verifies (String.split_on_char ' ' signatures) then
      let* data = payload_result (parse_body body) in Ok {delivery_id; payload=data}
    else Error Invalid_authentication

let authenticate ~inbound ~now ~headers ~body =
  let connection = Binding.inbound_connection inbound in
  let* accepted = match connection.protocol, connection.timestamp_tolerance_seconds with
    | Config.Masc_v1, None -> verify_masc inbound headers body
    | Config.Standard_v1, Some tolerance -> verify_standard inbound ~now ~tolerance headers body
    | Config.Masc_v1, Some _ | Config.Standard_v1, None -> Error Invalid_authentication in
  check_idempotency_header headers accepted

let json_body value =
  let bytes = Yojson.Safe.to_string value in
  if String.is_valid_utf_8 bytes then Ok bytes
  else Error "webhook payload contains invalid UTF-8"

let encode ~outbound ~now ~delivery_id ~payload =
  let* _ = Lane_addon_json.canonical payload in
  let connection = Binding.outbound_connection outbound in
  let headers = ["Content-Type", "application/json"; "Idempotency-Key", delivery_id] in
  match connection.protocol with
  | Config.Masc_v1 when valid_id delivery_id ->
      let* body = json_body (`Assoc ["delivery_id", `String delivery_id; "payload", payload]) in
      let* signature = Result.map_error Binding.error_to_string (Binding.sign outbound ~body) in
      Ok {body; headers=("X-MASC-Signature", signature) :: headers}
  | Config.Standard_v1 when valid_standard_id delivery_id ->
      if not (Float.is_finite now && now >= 0. && now < Int64.to_float Int64.max_int)
      then Error "webhook delivery has no valid attempt timestamp"
      else
        let timestamp = Int64.to_string (Int64.of_float (Float.floor now)) in
        let* body = json_body payload in
        let mac = Binding.mac outbound ~message:(signed_message delivery_id timestamp body) in
        Ok {body; headers=[
          "webhook-id", delivery_id; "webhook-timestamp", timestamp;
          "webhook-signature", "v1," ^ Base64.encode_string mac] @ headers}
  | Config.Masc_v1 | Config.Standard_v1 -> Error "invalid webhook delivery identifier"
