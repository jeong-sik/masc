module Answer = Server_model_answer
module Connection = Server_model_connection
module Fields = Json_decode_fields
module Listing = Runtime_model_listing_result
module Projection = Runtime_config_projection
module Setup = Server_runtime_setup_actions
open Result.Syntax

type pin =
  { listing_id : string
  ; expected_revision : Projection.config_source_revision
  }

type request =
  { account : string
  ; pin : pin option
  }

let request_of_body body =
  let* fields = Server_json_object_body.fields body in
  let request = `Assoc fields in
  let* _ =
    Fields.object_fields
      ~context:"the request"
      ~required:[ "account" ]
      ~optional:[ "listing_id"; "expected_revision" ]
      request
  in
  let* account = Fields.required_nonempty_string_field request "account" in
  let+ pin =
    if List.mem_assoc "listing_id" fields || List.mem_assoc "expected_revision" fields
    then (
      let* listing_id = Fields.required_string_field request "listing_id" in
      match Random_id.parse_uuid_v7 listing_id with
      | Ok canonical when String.equal canonical listing_id ->
        let+ expected_revision = Connection.expected_revision request in
        Some { listing_id; expected_revision }
      | Ok _ | Error _ -> Error "listing_id must be a canonical UUIDv7")
    else Ok None
  in
  { account; pin }
;;

let identity ~account ~listing_id revision : Listing.identity =
  { account; listing_id; source_revision = Projection.config_source_revision_to_string revision }
;;

let run ~base_path { account; pin } =
  let refused reason = Answer.not_connected (Refused reason) in
  let* config, revision =
    Setup.config_with_revision ~base_path
    |> Result.map_error (fun error -> refused (Unavailable (Setup.error_message error)))
  in
  let* receipt =
    match pin with
    | None -> Ok []
    | Some { listing_id; expected_revision } ->
      if Projection.equal_config_source_revision expected_revision revision
      then Ok (Listing.receipt (identity ~account ~listing_id revision))
      else Error Answer.revision_conflict
  in
  let+ models = Connection.listed ~config account |> Result.map_error refused in
  ("models", Answer.listed_by_account models) :: receipt
;;

let confirm { account; pin } answer =
  match pin with
  | None -> Ok ()
  | Some { listing_id; expected_revision } ->
    let+ _ = Listing.read (identity ~account ~listing_id expected_revision) answer in
    ()
;;
