module Status = Responses_stop_reason

type member = Missing | One of Yojson.Safe.t | Duplicate

let member key fields =
  List.fold_left (fun found (name, value) ->
    if not (String.equal name key) then found else
      match found with Missing -> One value | One _ | Duplicate -> Duplicate) Missing fields
;;

type response = {
  id : string option;
  status : Status.status;
  documented : bool;
}

let optional_id = function
  | Missing -> Ok None
  | One (`String id) when not (Api_common.string_is_blank id) -> Ok (Some id)
  | One _ | Duplicate -> Error "malformed_responses_lifecycle:response_id"
;;

let response_object fields =
  match member "object" fields with
  | Missing -> Ok false
  | One (`String "response") -> Ok true
  | One _ | Duplicate -> Error "malformed_responses_lifecycle:object"
;;

let response = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* id = optional_id (member "id" fields) in
    let* object_seen = response_object fields in
    let* raw = match member "status" fields with
      | One (`String raw) -> Ok raw
      | Missing | One _ | Duplicate -> Error "malformed_responses_lifecycle:status" in
    let status = Status.status_of_wire raw in
    (match member "error" fields with
     | One (`Assoc _) when status = Status.Failed ->
       Ok { id; status; documented = object_seen && Option.is_some id && raw = "failed" }
     | Missing | One `Null ->
       Ok { id; status; documented = object_seen && Option.is_some id && raw = String.lowercase_ascii raw }
     | One _ | Duplicate -> Error "malformed_responses_lifecycle:error")
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Null ->
    Error "malformed_responses_lifecycle:response"
;;

let terminal response = match response.status with
  | Status.Completed | Failed | Cancelled | Incomplete -> response.documented
  | Queued | In_progress | Other _ -> false
;;

let event_identity ~event fields =
  match member "type" fields with
  | Missing -> Ok false
  | One (`String kind) when String.equal kind event -> Ok true
  | One _ | Duplicate -> Error "malformed_responses_lifecycle:event_type"
;;

let standalone_failure = function
  | `Assoc fields ->
    Result.is_ok (event_identity ~event:"response.failed" fields)
    && member "response" fields = Missing
    && (match member "error" fields with
        | One (`Assoc _) -> true
        | Missing | Duplicate
        | One (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) -> false)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Null -> false
;;

let event_payload ~event json =
  let open Result.Syntax in
  match json with
  | `Assoc fields ->
    let* named = event_identity ~event fields in
    let* raw = match member "response" fields with
      | One raw -> Ok raw
      | Missing | Duplicate -> Error "malformed_responses_lifecycle:event_response" in
    Ok (raw, named)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Null ->
    Error "malformed_responses_lifecycle:event"
;;

let same_id prior current = match prior, current with
  | Some a, Some b -> String.equal a b
  | None, _ | Some _, None -> true
;;

let created_id ~prior_id json =
  let open Result.Syntax in
  let* raw, _ = event_payload ~event:"response.created" json in
  match raw with
  | `Assoc fields ->
    let* _ = response_object fields in
    let* id = optional_id (member "id" fields) in
    if same_id prior_id id then Ok (match prior_id with Some _ -> prior_id | None -> id)
    else Error "malformed_responses_lifecycle:changed_response_id"
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Null ->
    Error "malformed_responses_lifecycle:response"
;;

let event_response ~event ~prior_id json =
  let open Result.Syntax in
  let* raw, named = event_payload ~event json in
  let* observed = response raw in
  if same_id prior_id observed.id then Ok (raw, observed, named)
  else Error "malformed_responses_lifecycle:changed_response_id"
;;
