module Fingerprint = Keeper_approval_request_fingerprint
let ( let* ) = Result.bind

type intent =
  { request_id : string
  ; request_digest : Agent_core_sha256.t
  ; request : Fingerprint.exact_request
  ; digest : Agent_core_sha256.t
  ; json : Yojson.Safe.t
  }
type wait =
  { bound_intent_digest : Agent_core_sha256.t
  ; approval_id : string
  ; input_hash : Agent_core_sha256.t
  ; json : Yojson.Safe.t
  }

let intent_schema = "lane.addon.request-approval-intent.v1"
let wait_schema = "lane.addon.request-approval-wait.v1"

let identity label value =
  if String.trim value = "" || String.contains value '\000'
  then Error (label ^ " must be nonblank text without NUL") else Ok ()

let sha256 label value =
  Agent_core_sha256.of_hex value
  |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) -> label ^ " must be a lowercase SHA-256")

let intent ~request_id ~request_digest ~request =
  let* () = identity "original request_id" request_id in
  let fields =
    ["schema", `String intent_schema; "original_request_id", `String request_id;
     "original_request_digest", `String (Agent_core_sha256.to_hex request_digest);
     "exact_request", Fingerprint.exact_request_to_json request] in
  let* capture = Lane_addon_json.canonical (`Assoc fields) in
  let digest = Fingerprint.request_digest capture in
  let* json = Lane_addon_json.canonical
    (`Assoc (("intent_digest", `String (Agent_core_sha256.to_hex digest)) :: fields)) in
  Ok {request_id; request_digest; request; digest; json}

let original_request_id (intent : intent) = intent.request_id
let original_request_digest (intent : intent) = intent.request_digest
let request (intent : intent) = intent.request
let intent_digest (intent : intent) = intent.digest
let intent_to_json (intent : intent) = intent.json
let equal_intent (left : intent) (right : intent) = Yojson.Safe.equal left.json right.json

let fields label keys = function
  | `Assoc values ->
    let* () = Json_util.reject_unknown_fields ~surface:label ~allowed:keys values in
    if List.length keys = List.length values then Ok values else Error (label ^ " has missing fields")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (label ^ " must be an object")

let text values key =
  let* value = Json_util.require_field_string ~surface:"request approval" key values in
  let* () = identity key value in
  Ok value

let intent_of_json json =
  let* json = Lane_addon_json.canonical json in
  let* values = fields intent_schema
    ["schema"; "original_request_id"; "original_request_digest"; "exact_request"; "intent_digest"] json in
  let* schema = text values "schema" in
  let* () = if String.equal schema intent_schema then Ok () else Error "unknown approval intent schema" in
  let* request_id = text values "original_request_id" in
  let* request_digest = text values "original_request_digest" in
  let* request_digest = sha256 "original request_digest" request_digest in
  let* request = Fingerprint.exact_request_of_json (List.assoc "exact_request" values) in
  let* recorded_digest = text values "intent_digest" in
  let* recorded_digest = sha256 "intent_digest" recorded_digest in
  let* value = intent ~request_id ~request_digest ~request in
  if Agent_core_sha256.equal value.digest recorded_digest && Yojson.Safe.equal value.json json then Ok value
  else Error "approval intent digest or canonical capture mismatch"

let make_wait ~intent_digest ~approval_id ~input_hash =
  let* () = identity "approval_id" approval_id in
  let* json = Lane_addon_json.canonical (`Assoc
    ["schema", `String wait_schema;
     "intent_digest", `String (Agent_core_sha256.to_hex intent_digest);
     "approval_id", `String approval_id;
     "input_hash", `String (Agent_core_sha256.to_hex input_hash)]) in
  Ok {bound_intent_digest=intent_digest; approval_id; input_hash; json}

let wait (intent : intent) ~approval_id ~input_hash =
  if Agent_core_sha256.equal input_hash (Fingerprint.input_hash intent.request)
  then make_wait ~intent_digest:intent.digest ~approval_id ~input_hash
  else Error "approval wait input hash differs from its exact intent"

let approval_id (wait : wait) = wait.approval_id
let wait_input_hash (wait : wait) = wait.input_hash
let wait_intent_digest (wait : wait) = wait.bound_intent_digest
let wait_to_json (wait : wait) = wait.json
let equal_wait (left : wait) (right : wait) = Yojson.Safe.equal left.json right.json
let wait_matches_intent (intent : intent) (wait : wait) =
  Agent_core_sha256.equal wait.bound_intent_digest intent.digest
  && Agent_core_sha256.equal wait.input_hash (Fingerprint.input_hash intent.request)

let wait_of_json json =
  let* json = Lane_addon_json.canonical json in
  let* values = fields wait_schema ["schema"; "intent_digest"; "approval_id"; "input_hash"] json in
  let* schema = text values "schema" in
  let* () = if String.equal schema wait_schema then Ok () else Error "unknown approval wait schema" in
  let* intent_digest = text values "intent_digest" in
  let* intent_digest = sha256 "intent_digest" intent_digest in
  let* approval_id = text values "approval_id" in
  let* input_hash = text values "input_hash" in
  let* input_hash = sha256 "input_hash" input_hash in
  let* value = make_wait ~intent_digest ~approval_id ~input_hash in
  if Yojson.Safe.equal value.json json then Ok value else Error "approval wait is not canonical"
