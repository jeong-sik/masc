module Binding = Lane_webhook_binding
module Config = Lane_webhook_config
module Sha256 = Digestif.SHA256

let ( let* ) = Result.bind

type accepted = {
  delivery_id : string;
  payload : Yojson.Safe.t;
  cloud_event : Lane_webhook_cloudevent.t option;
}
type request = Slack_ssl_check | Delivery of accepted
type error = Invalid_authentication | Invalid_payload of string
type message = { body : string; headers : (string * string) list }

let accepted delivery_id payload = {delivery_id;payload;cloud_event=None}

let header_values name headers =
  List.filter_map (fun (key, value) ->
    if String.equal (String.lowercase_ascii key) name then Some value else None) headers

let one_header name headers =
  match header_values name headers with
  | [value] when value <> "" -> Ok value
  | [] | [_] | _ :: _ :: _ -> Error Invalid_authentication

let first_auth_header names headers =
  let rec find = function
    | [] -> Error Invalid_authentication
    | name :: rest ->
        (match header_values name headers with
         | [] -> find rest
         | [value] when value <> "" -> Ok (name, value)
         | [_] | _ :: _ :: _ -> Error Invalid_authentication)
  in
  find names

let valid_id id =
  id <> "" && String.for_all (fun c -> c >= '!' && c <= '~') id

let valid_standard_id id = valid_id id && not (String.contains id '.')

let first_delivery_id names headers =
  let rec find = function
    | [] -> None
    | name :: rest ->
        (match header_values name headers with
         | [] -> find rest
         | [value] when valid_id value -> Some value
         | [_] | _ :: _ :: _ -> find rest)
  in
  find names

let body_fingerprint body =
  String.sub (Sha256.to_hex (Sha256.digest_string body)) 0 24

let json_string_field json key =
  match json with
  | `Assoc fields ->
      (match List.assoc_opt key fields with
       | Some (`String value) when valid_id value -> Some value
       | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let json_int64_field json key =
  match json with
  | `Assoc fields ->
      (match List.assoc_opt key fields with
       | Some (`Int n) -> Some (Int64.of_int n)
       | Some (`Intlit s) -> Int64.of_string_opt s
       | Some (`Float f) when Float.is_finite f && f >= 0. && f < Int64.to_float Int64.max_int ->
           Some (Int64.of_float f)
       | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let parse_body = Lane_webhook_http.parse_body

let masc_envelope body =
  let* json = parse_body body in
  match json with
  | `Assoc fields ->
      (match List.sort (fun (a,_) (b,_) -> String.compare a b) fields with
       | ["delivery_id", `String delivery_id; "payload", payload] when valid_id delivery_id ->
           Ok (accepted delivery_id payload)
       | _ -> Error "expected a signed delivery_id and payload")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "expected a webhook envelope"

let slack_form ~protocol ~body =
  protocol = Config.Slack_v1 && Lane_webhook_slack.is_form body

let payload ~protocol ~body =
  match protocol with
  | Config.Cloudevents_v1 | Config.Cloudevents_hmac_v1 -> Error "retained CloudEvents context required"
  | Config.Masc_v1 -> Result.map (fun event -> event.payload) (masc_envelope body)
  | Config.Slack_v1 when Lane_webhook_slack.is_form body ->
      let* input = Lane_webhook_slack.decode_form body in
      (match input with
       | Ssl_check -> Error "Slack SSL checks have no payload"
       | Submission form -> Ok form.payload)
  | Config.Standard_v1 | Config.Github_v1 | Config.Stripe_v1 | Config.Slack_v1
  | Config.Discord_v1 | Config.Linear_v1 | Config.Hmac_sha256_v1 | Config.Vercel_v1 | Config.Bearer_v1 ->
      parse_body body

let slack_challenge ~protocol data =
  match protocol, data with
  | Config.Slack_v1, `Assoc fields ->
      (match List.assoc_opt "type" fields, List.assoc_opt "challenge" fields with
       | Some (`String "url_verification"), Some (`String challenge)
         when String.trim challenge <> "" -> Some challenge
       | _ -> None)
  | Config.Slack_v1, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)
  | (Config.Masc_v1 | Config.Standard_v1 | Config.Github_v1 | Config.Stripe_v1
     | Config.Discord_v1 | Config.Linear_v1 | Config.Hmac_sha256_v1 | Config.Vercel_v1 | Config.Bearer_v1
     | Config.Cloudevents_v1 | Config.Cloudevents_hmac_v1), _ ->
      None

let payload_result result = Result.map_error (fun why -> Invalid_payload why) result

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
     | Some _ | None -> false

let timestamp_ms_in_window ~now ~tolerance ms =
  Float.is_finite now && ms >= 0L
  && Float.abs (Float.floor now -. (Int64.to_float ms /. 1000.)) <= float_of_int tolerance

(* Svix delivers either its branded names or the Standard Webhooks names.
   A single delivery must use one complete family. Do not splice them. *)
let standard_headers headers =
  let present prefix =
    List.exists (fun field -> header_values (prefix ^ field) headers <> [])
      ["id"; "timestamp"; "signature"]
  in
  let* prefix = match present "webhook-", present "svix-" with
    | true, false -> Ok "webhook-"
    | false, true -> Ok "svix-"
    | false, false | true, true -> Error Invalid_authentication
  in
  let* id = one_header (prefix ^ "id") headers in
  let* timestamp = one_header (prefix ^ "timestamp") headers in
  let* signatures = one_header (prefix ^ "signature") headers in
  Ok (id, timestamp, signatures)

let verify_standard inbound ~now ~tolerance headers body =
  let* delivery_id, timestamp, signatures = standard_headers headers in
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
      let* data = payload_result (parse_body body) in Ok (accepted delivery_id data)
    else Error Invalid_authentication

let strip_prefix_ci ~prefix value =
  let plen = String.length prefix in
  if String.length value >= plen
     && String.equal (String.lowercase_ascii (String.sub value 0 plen)) prefix
  then Some (String.sub value plen (String.length value - plen))
  else None

let verify_github inbound headers body =
  let* raw_sig = one_header "x-hub-signature-256" headers in
  match strip_prefix_ci ~prefix:"sha256=" raw_sig with
  | Some hex when Binding.verify_hex_mac inbound ~message:body ~hex ->
      let* data = payload_result (parse_body body) in
      let delivery_id =
        match first_delivery_id ["x-github-delivery"; "x-gitea-delivery"; "x-forgejo-delivery"; "x-request-id"] headers with
        | Some id -> id
        | None -> "github:" ^ body_fingerprint body
      in
      Ok (accepted delivery_id data)
  | Some _ | None -> Error Invalid_authentication

let verify_stripe inbound ~now ~tolerance headers body =
  let* raw_sig = one_header "stripe-signature" headers in
  let timestamps, v1s =
    List.fold_left (fun (ts_acc, v1_acc) part ->
      let trimmed = String.trim part in
      match String.index_opt trimmed '=' with
      | None -> ts_acc, v1_acc
      | Some idx ->
          let k = String.trim (String.sub trimmed 0 idx) in
          let v = String.trim (String.sub trimmed (idx + 1) (String.length trimmed - idx - 1)) in
          if String.equal k "t" then (v :: ts_acc), v1_acc
          else if String.equal k "v1" && v <> "" then ts_acc, (v :: v1_acc)
          else ts_acc, v1_acc)
      ([], []) (String.split_on_char ',' raw_sig)
  in
  match timestamps with
  | [ts] when ts <> "" && v1s <> [] && timestamp_in_window ~now ~tolerance ts ->
      let message = ts ^ "." ^ body in
      if List.exists (fun hex -> Binding.verify_hex_mac inbound ~message ~hex) v1s then
        let* data = payload_result (parse_body body) in
        let delivery_id =
          match json_string_field data "id" with
          | Some id -> id
          | None -> "stripe:" ^ ts ^ ":" ^ body_fingerprint body
        in
        Ok (accepted delivery_id data)
      else Error Invalid_authentication
  | [] | [_] | _ :: _ :: _ -> Error Invalid_authentication

let slack_signed_body ~ts headers body =
  match header_values "content-type" headers with
  | [kind] when Lane_webhook_http.media_type kind = "application/x-www-form-urlencoded" ->
      let* input = payload_result (Lane_webhook_slack.decode_form body) in
      (match input with
       | Ssl_check -> Ok Slack_ssl_check
       | Submission form ->
           (* A retry may carry a newly signed timestamp. An original
              trigger or action time already distinguishes separate clicks. *)
           let prefix = if form.has_occurrence then "slack-form:" else "slack-form:" ^ ts ^ ":" in
           Ok (Delivery (accepted (prefix ^ body_fingerprint body) form.payload)))
  | [] | [_] ->
      let* data = payload_result (parse_body body) in
      let delivery_id = match json_string_field data "event_id" with
        | Some id -> id
        | None -> "slack:" ^ ts ^ ":" ^ body_fingerprint body in
      Ok (Delivery (accepted delivery_id data))
  | _ -> Error (Invalid_payload "ambiguous Slack content type")

let verify_slack inbound ~now ~tolerance headers body =
  let* ts = one_header "x-slack-request-timestamp" headers in
  let* raw_sig = one_header "x-slack-signature" headers in
  if not (timestamp_in_window ~now ~tolerance ts) then Error Invalid_authentication
  else
    match strip_prefix_ci ~prefix:"v0=" raw_sig with
    | Some hex when Binding.verify_hex_mac inbound ~message:("v0:" ^ ts ^ ":" ^ body) ~hex ->
        slack_signed_body ~ts headers body
    | Some _ | None -> Error Invalid_authentication

let verify_linear inbound ~now ~tolerance headers body =
  let* raw_sig = one_header "linear-signature" headers in
  if not (Binding.verify_hex_mac inbound ~message:body ~hex:raw_sig) then
    Error Invalid_authentication
  else
    let* data = payload_result (parse_body body) in
    let* () =
      match tolerance with
      | None -> Ok ()
      | Some seconds ->
          (match json_int64_field data "webhookTimestamp" with
           | Some ms when timestamp_ms_in_window ~now ~tolerance:seconds ms -> Ok ()
           | Some _ | None -> Error Invalid_authentication)
    in
    let delivery_id =
      match first_delivery_id ["linear-delivery"] headers with
      | Some id -> id
      | None -> "linear:" ^ body_fingerprint body
    in
    Ok (accepted delivery_id data)

(* The Vercel profile signs the raw body. Only the recorded JSON event
   can supply its identity. Older entries without an id use the body digest. *)
let verify_vercel inbound headers body =
  let* signature = one_header "x-vercel-signature" headers in
  if not (Binding.verify_vercel inbound ~message:body ~hex:signature) then Error Invalid_authentication
  else
    let* data = payload_result (parse_body body) in
    let delivery_id = match json_string_field data "id" with
      | Some id -> id
      | None -> "vercel:" ^ body_fingerprint body
    in
    Ok (accepted delivery_id data)

let verify_body_sha256 inbound body raw_sig =
  let candidate =
    match strip_prefix_ci ~prefix:"sha256=" raw_sig with
    | Some stripped -> stripped
    | None -> raw_sig
  in
  let verified =
    if Binding.verify_hex_mac inbound ~message:body ~hex:candidate then true
    else
      match Base64.decode ~pad:true candidate with
      | Ok mac when String.length mac = Sha256.digest_size
                && String.equal candidate (Base64.encode_string mac) ->
          Binding.verify_mac inbound ~message:body ~mac
      | Ok _ | Error _ -> false
  in
  if verified then Ok () else Error Invalid_authentication

let verify_hmac_sha256 inbound headers body =
  let* header, raw_sig =
    match header_values "sentry-hook-signature" headers, header_values "x-sentry-hook-signature" headers with
    | _ :: _, _ :: _ -> Error Invalid_authentication
    | _ :: _, [] | [], _ ->
        (* Keep the existing custom SHA256 header aliases. Native Vercel
           deliveries have their own explicitly selected inbound profile. *)
        first_auth_header
          ["x-signature-256"; "x-hub-signature-256"; "x-webhook-signature";
           "x-shopify-hmac-sha256"; "x-vercel-signature"; "sentry-hook-signature";
           "x-sentry-hook-signature"; "linear-signature"; "x-signature"]
          headers
  in
  let* () = verify_body_sha256 inbound body raw_sig in
  let* data = payload_result (parse_body body) in
  let delivery_id =
    match header with
    | "sentry-hook-signature" | "x-sentry-hook-signature" ->
        (* A proxy may allocate a fresh request id on every retry. The
           same issue can also generate several different actions. *)
        "hmac:" ^ body_fingerprint body
    | _ ->
        match first_delivery_id
          ["idempotency-key"; "x-delivery-id"; "x-github-delivery"; "linear-delivery";
           "x-shopify-webhook-id"; "x-request-id"; "x-webhook-id"] headers with
        | Some id -> id
        | None ->
            (match json_string_field data "id" with
             | Some id -> id
             | None -> "hmac:" ^ body_fingerprint body)
  in
  Ok (accepted delivery_id data)

let authenticate_token ~aliases inbound headers =
  let* candidate =
    match header_values "authorization" headers with
    | [raw] ->
        (match strip_prefix_ci ~prefix:"bearer " raw with
         | Some token when token <> "" -> Ok token
         | Some _ | None -> Error Invalid_authentication)
    | _ :: _ :: _ -> Error Invalid_authentication
    | [] when not aliases -> Error Invalid_authentication
    | [] ->
        first_auth_header ["x-webhook-token"; "x-gitlab-token"; "x-api-key"] headers |> Result.map snd
  in
  if Binding.verify_token inbound ~candidate then Ok () else Error Invalid_authentication

let verify_bearer inbound headers body =
  let* () = authenticate_token ~aliases:true inbound headers in
  let* data = payload_result (parse_body body) in
  let delivery_id =
    match first_delivery_id
      ["idempotency-key"; "x-gitlab-event-uuid"; "x-delivery-id"; "x-request-id"; "x-webhook-id"] headers with
    | Some id -> id
    | None ->
        (match json_string_field data "id" with
         | Some id -> id
         | None -> "bearer:" ^ body_fingerprint body)
  in
  Ok (accepted delivery_id data)

let verify_cloudevent ~allow_binary inbound headers body =
  let* () =
    if allow_binary then authenticate_token ~aliases:false inbound headers
    else
      let* signature = one_header "x-signature-256" headers in
      verify_body_sha256 inbound body signature in
  let* context, payload = payload_result (Lane_webhook_cloudevent.decode ~allow_binary ~headers ~body) in
  Ok { delivery_id=Lane_webhook_cloudevent.delivery_id context; payload; cloud_event=Some context }

let authenticate_http ~inbound ~now ~headers ~body =
  let delivery result = Result.map (fun accepted -> Delivery accepted) result in
  let connection = Binding.inbound_connection inbound in
  match connection.protocol, connection.timestamp_tolerance_seconds with
  | Config.Masc_v1, None -> delivery (verify_masc inbound headers body)
  | Config.Standard_v1, Some tolerance -> delivery (verify_standard inbound ~now ~tolerance headers body)
  | Config.Github_v1, None -> delivery (verify_github inbound headers body)
  | Config.Stripe_v1, Some tolerance -> delivery (verify_stripe inbound ~now ~tolerance headers body)
  | Config.Slack_v1, Some tolerance -> verify_slack inbound ~now ~tolerance headers body
  | Config.Linear_v1, tolerance -> delivery (verify_linear inbound ~now ~tolerance headers body)
  | Config.Vercel_v1, None -> delivery (verify_vercel inbound headers body)
  | Config.Hmac_sha256_v1, None -> delivery (verify_hmac_sha256 inbound headers body)
  | Config.Bearer_v1, None -> delivery (verify_bearer inbound headers body)
  | Config.Cloudevents_v1, None -> delivery (verify_cloudevent ~allow_binary:true inbound headers body)
  | Config.Cloudevents_hmac_v1, None -> delivery (verify_cloudevent ~allow_binary:false inbound headers body)
  | Config.Discord_v1, (None | Some _)
  | (Config.Masc_v1 | Config.Github_v1 | Config.Hmac_sha256_v1 | Config.Vercel_v1 | Config.Bearer_v1
     | Config.Cloudevents_v1 | Config.Cloudevents_hmac_v1), Some _
  | (Config.Standard_v1 | Config.Stripe_v1 | Config.Slack_v1), None ->
      Error Invalid_authentication

let authenticate ~inbound ~now ~headers ~body =
  let* request = authenticate_http ~inbound ~now ~headers ~body in
  match request with
  | Delivery event -> Ok event
  | Slack_ssl_check -> Error (Invalid_payload "Slack SSL checks have no event")

let json_body value =
  let bytes = Yojson.Safe.to_string value in
  if String.is_valid_utf_8 bytes then Ok bytes
  else Error "webhook payload contains invalid UTF-8"

let unix_timestamp now =
  if not (Float.is_finite now && now >= 0. && now < Int64.to_float Int64.max_int)
  then Error "webhook delivery has no valid attempt timestamp"
  else Ok (Int64.to_string (Int64.of_float (Float.floor now)))

let truncate_text max_len s =
  if String.length s <= max_len then s
  else
    let rec safe i =
      if i <= 0 then 0
      else if (Char.code s.[i] land 0xC0) <> 0x80 then i
      else safe (i - 1)
    in
    String.sub s 0 (safe max_len) ^ "..."

let assoc_text fields key =
  match List.assoc_opt key fields with
  | Some (`String v) when String.trim v <> "" -> Some v
  | Some _ | None -> None

let slack_outbound_payload ~delivery_id payload =
  match payload with
  | `Assoc fields when List.mem_assoc "text" fields -> payload
  | `Assoc fields ->
      let patch_id = Option.value ~default:"patchbay" (assoc_text fields "patch_id") in
      let cable_id = Option.value ~default:"cable" (assoc_text fields "cable_id") in
      let action_id = Option.value ~default:"send" (assoc_text fields "action_id") in
      let subject = Option.value ~default:"event" (assoc_text fields "subject_key") in
      let source_event = Option.value ~default:delivery_id (assoc_text fields "source_event_id") in
      let summary = truncate_text 240 (Printf.sprintf "[MASC] %s · %s (%s)" patch_id action_id subject) in
      let header_title = truncate_text 140 (Printf.sprintf "MASC Webhook · %s" action_id) in
      let fusion_blocks =
        match List.assoc_opt "fusion_result" fields with
        | None -> []
        | Some fusion ->
            let rendered = truncate_text 1800 (Yojson.Safe.to_string fusion) in
            [`Assoc [
              "type", `String "section";
              "text", `Assoc ["type", `String "mrkdwn"; "text", `String ("*Fusion Result*\n```" ^ rendered ^ "```")];
            ]]
      in
      let blocks = [
        `Assoc ["type", `String "header";
                "text", `Assoc ["type", `String "plain_text"; "text", `String header_title]];
        `Assoc ["type", `String "section";
                "fields", `List [
                  `Assoc ["type", `String "mrkdwn"; "text", `String (Printf.sprintf "*Patch / Cable*\n`%s` / `%s`" patch_id cable_id)];
                  `Assoc ["type", `String "mrkdwn"; "text", `String (Printf.sprintf "*Subject*\n`%s`" (truncate_text 200 subject))];
                ]];
      ] @ fusion_blocks @ [
        `Assoc ["type", `String "context";
                "elements", `List [
                  `Assoc ["type", `String "mrkdwn"; "text", `String (Printf.sprintf "Event `%s` · Delivery `%s`" (truncate_text 80 source_event) (truncate_text 80 delivery_id))];
                ]];
      ] in
      `Assoc [
        "text", `String summary;
        "blocks", `List blocks;
        "masc_payload", payload;
      ]
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      `Assoc [
        "text", `String (truncate_text 240 (Yojson.Safe.to_string payload));
        "masc_payload", payload;
      ]

let discord_outbound_payload ~delivery_id payload =
  match payload with
  | `Assoc fields when List.mem_assoc "content" fields || List.mem_assoc "embeds" fields -> payload
  | `Assoc fields ->
      let patch_id = Option.value ~default:"patchbay" (assoc_text fields "patch_id") in
      let cable_id = Option.value ~default:"cable" (assoc_text fields "cable_id") in
      let action_id = Option.value ~default:"send" (assoc_text fields "action_id") in
      let subject = Option.value ~default:"event" (assoc_text fields "subject_key") in
      let source_event = Option.value ~default:delivery_id (assoc_text fields "source_event_id") in
      let content = truncate_text 300 (Printf.sprintf "**[MASC Patchbay]** `%s` — `%s`" action_id subject) in
      let fusion_fields =
        match List.assoc_opt "fusion_result" fields with
        | None -> []
        | Some fusion ->
            let rendered = truncate_text 900 (Yojson.Safe.to_string fusion) in
            [`Assoc ["name", `String "Fusion Result"; "value", `String ("```json\n" ^ rendered ^ "\n```"); "inline", `Bool false]]
      in
      let embed_fields = [
        `Assoc ["name", `String "Patch / Cable"; "value", `String (Printf.sprintf "`%s` / `%s`" patch_id cable_id); "inline", `Bool true];
        `Assoc ["name", `String "Subject"; "value", `String (Printf.sprintf "`%s`" (truncate_text 200 subject)); "inline", `Bool true];
        `Assoc ["name", `String "Event"; "value", `String (Printf.sprintf "`%s`" (truncate_text 120 source_event)); "inline", `Bool false];
      ] @ fusion_fields in
      `Assoc [
        "content", `String content;
        "embeds", `List [
          `Assoc [
            "title", `String (truncate_text 200 (Printf.sprintf "MASC Webhook · %s" action_id));
            "color", `Int 5793266;
            "fields", `List embed_fields;
            "footer", `Assoc ["text", `String ("Delivery " ^ truncate_text 80 delivery_id)];
          ];
        ];
      ]
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      `Assoc ["content", `String (truncate_text 1800 (Yojson.Safe.to_string payload))]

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
      let* timestamp = unix_timestamp now in
      let* body = json_body payload in
      let mac = Binding.mac outbound ~message:(signed_message delivery_id timestamp body) in
      Ok {body; headers=[
        "webhook-id", delivery_id; "webhook-timestamp", timestamp;
        "webhook-signature", "v1," ^ Base64.encode_string mac] @ headers}
  | Config.Github_v1 when valid_id delivery_id ->
      let* body = json_body payload in
      let sig_hex = Binding.hex_mac outbound ~message:body in
      Ok {body; headers=[
        "X-Hub-Signature-256", "sha256=" ^ sig_hex;
        "X-GitHub-Delivery", delivery_id;
        "X-GitHub-Event", "masc.patchbay"] @ headers}
  | Config.Stripe_v1 when valid_id delivery_id ->
      let* timestamp = unix_timestamp now in
      let* body = json_body payload in
      let sig_hex = Binding.hex_mac outbound ~message:(timestamp ^ "." ^ body) in
      Ok {body; headers=("Stripe-Signature", Printf.sprintf "t=%s,v1=%s" timestamp sig_hex) :: headers}
  | Config.Slack_v1 when valid_id delivery_id ->
      let* timestamp = unix_timestamp now in
      let* body = json_body (slack_outbound_payload ~delivery_id payload) in
      let sig_hex = Binding.hex_mac outbound ~message:("v0:" ^ timestamp ^ ":" ^ body) in
      Ok {body; headers=[
        "X-Slack-Request-Timestamp", timestamp;
        "X-Slack-Signature", "v0=" ^ sig_hex] @ headers}
  | Config.Discord_v1 when valid_id delivery_id ->
      let* body = json_body (discord_outbound_payload ~delivery_id payload) in
      Ok {body; headers}
  | Config.Linear_v1 when valid_id delivery_id ->
      (* Linear signs the millisecond timestamp inside the JSON object. Keep
         a sender-supplied timestamp so replay does not refresh its age. *)
      let* value =
        match payload with
        | `Assoc fields when not (List.mem_assoc "webhookTimestamp" fields) ->
            let* ms = unix_timestamp (now *. 1000.) in
            Ok (`Assoc (("webhookTimestamp", `Intlit ms) :: fields))
        | _ -> Ok payload
      in
      let* body = json_body value in
      let sig_hex = Binding.hex_mac outbound ~message:body in
      Ok {body; headers=["Linear-Signature", sig_hex; "Linear-Delivery", delivery_id] @ headers}
  | (Config.Cloudevents_v1 | Config.Cloudevents_hmac_v1 | Config.Vercel_v1) as proto ->
      Error (Config.protocol_to_string proto ^ " is inbound-only")
  | Config.Hmac_sha256_v1 when valid_id delivery_id ->
      let* body = json_body payload in
      let sig_hex = Binding.hex_mac outbound ~message:body in
      Ok {body; headers=["X-Signature-256", "sha256=" ^ sig_hex; "X-Delivery-Id", delivery_id] @ headers}
  | Config.Bearer_v1 when valid_id delivery_id ->
      let* body = json_body payload in
      let* auth_headers = Result.map_error Binding.error_to_string (Binding.bearer_headers outbound) in
      Ok {body; headers=auth_headers @ headers}
  | Config.Masc_v1 | Config.Standard_v1 | Config.Github_v1 | Config.Stripe_v1
  | Config.Slack_v1 | Config.Discord_v1 | Config.Linear_v1 | Config.Hmac_sha256_v1
  | Config.Bearer_v1 ->
      Error "invalid webhook delivery identifier"
