type delivery_id = string
type meth = Post
type request = { meth : meth; headers : (string * string) list; body : string }

let delivery_id text =
  let allowed = function 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' -> true | _ -> false in
  if text <> "" && String.for_all allowed text then Ok text
  else Error "a delivery id is one or more ASCII letters, digits, '-' and '_'"

let github_event = "masc.signal-trigger"
let cloudevents_source = "urn:masc:signal-triggers"
let event_type = "masc.signal"
let json_media = "application/json"
let cloudevents_media = "application/cloudevents+json"
let linear_timestamp_key = "webhookTimestamp"

let hex_sha256 key message = Digestif.SHA256.(to_hex (hmac_string ~key message))
let base64_sha256 key message = Base64.encode_string Digestif.SHA256.(to_raw_string (hmac_string ~key message))
let hex_sha1 key message = Digestif.SHA1.(to_hex (hmac_string ~key message))

(* JSON text put together as json.dumps writes it with separators
   (",", ":"): a delivery id and the fixed names need no escaping, and the
   payload's text is already written. *)
let quoted text = "\"" ^ text ^ "\""
let member name value = quoted name ^ ":" ^ value
let json_object members = "{" ^ String.concat "," members ^ "}"

(* {"...","webhookTimestamp":ms}: the payload text always ends with the
   closing brace of an object that has members. *)
let with_linear_timestamp payload ~now =
  let text = Signal_payload.text payload in
  if List.mem_assoc linear_timestamp_key (Signal_payload.fields payload) then text
  else
    let milliseconds = Float.to_int (Signal_time.seconds now *. 1000.) in
    String.sub text 0 (String.length text - 1) ^ "," ^ member linear_timestamp_key (string_of_int milliseconds) ^ "}"

let cloud_event ~delivery_id payload =
  json_object
    [ member "specversion" (quoted "1.0");
      member "source" (quoted cloudevents_source);
      member "id" (quoted delivery_id);
      member "type" (quoted (event_type ^ "." ^ Signal_kind.to_string (Signal_payload.kind payload)));
      member "data" (Signal_payload.text payload);
      member "time" (quoted (Signal_time.isoformat_utc (Signal_payload.observed_at payload))) ]

let request ?(media = json_media) body headers = { meth = Post; headers = ("Content-Type", media) :: headers; body }

let build secret ~delivery_id ~now payload =
  let key = Signal_secret.key secret in
  let text = Signal_payload.text payload in
  let timestamp = string_of_int (Float.to_int (Signal_time.seconds now)) in
  match Signal_secret.protocol secret with
  | Masc_v1 ->
    let body = json_object [ member "delivery_id" (quoted delivery_id); member "payload" text ] in
    request body [ ("X-MASC-Signature", "sha256=" ^ hex_sha256 key body) ]
  | Standard_v1 ->
    let signature = base64_sha256 key (delivery_id ^ "." ^ timestamp ^ "." ^ text) in
    request text
      [ ("webhook-id", delivery_id); ("webhook-timestamp", timestamp); ("webhook-signature", "v1," ^ signature) ]
  | Github_v1 ->
    request text
      [ ("X-Hub-Signature-256", "sha256=" ^ hex_sha256 key text);
        ("X-GitHub-Delivery", delivery_id);
        ("X-GitHub-Event", github_event) ]
  | Stripe_v1 ->
    request text [ ("Stripe-Signature", "t=" ^ timestamp ^ ",v1=" ^ hex_sha256 key (timestamp ^ "." ^ text)) ]
  | Slack_v1 ->
    request text
      [ ("X-Slack-Request-Timestamp", timestamp);
        ("X-Slack-Signature", "v0=" ^ hex_sha256 key ("v0:" ^ timestamp ^ ":" ^ text)) ]
  | Linear_v1 ->
    let body = with_linear_timestamp payload ~now in
    request body [ ("Linear-Signature", hex_sha256 key body); ("Linear-Delivery", delivery_id) ]
  | Vercel_v1 ->
    let body =
      json_object [ member "id" (quoted delivery_id); member "type" (quoted event_type); member "payload" text ] in
    request body [ ("X-Vercel-Signature", hex_sha1 key body) ]
  | Hmac_sha256_v1 ->
    request text [ ("X-Signature-256", "sha256=" ^ hex_sha256 key text); ("X-Delivery-Id", delivery_id) ]
  | Bearer_v1 -> request text [ ("Authorization", "Bearer " ^ key); ("Idempotency-Key", delivery_id) ]
  | Cloudevents_v1 ->
    request ~media:cloudevents_media (cloud_event ~delivery_id payload) [ ("Authorization", "Bearer " ^ key) ]
  | Cloudevents_hmac_v1 ->
    let body = cloud_event ~delivery_id payload in
    request ~media:cloudevents_media body [ ("X-Signature-256", "sha256=" ^ hex_sha256 key body) ]
