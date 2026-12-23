module Digest = Agent_core_sha256
module Json = Run_registry_core.Json

type id = string
let fresh_id = Random_id.uuid_v7
let id_of_string = Random_id.parse_uuid_v7
let id_to_string id = id

type state = Unsettled | Finished of bool
type t = { id : id; input : Digest.t; state : state }
type ticket = { root : string; registration : t }
type admission = Fresh of ticket | Existing of t
type error = Different_input | Storage_unavailable

let ( let* ) = Result.bind
let matches_input receipt digest = Digest.equal receipt.input digest

let to_json receipt =
  let state = match receipt.state with
    | Unsettled -> "unsettled" | Finished true -> "succeeded" | Finished false -> "failed"
  in
  `Assoc [ "kind", `String "sample_receipt"; "request_id", `String receipt.id;
           "input_sha256", `String (Digest.to_hex receipt.input); "state", `String state ]

let of_json ~expected json =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"sample receipt"
      ~required:["kind"; "request_id"; "input_sha256"; "state"]
      json
  in
  let* kind = Json.string_field "kind" fields in
  let* id = Json.string_field "request_id" fields in
  let* digest = Json.string_field "input_sha256" fields in
  let* state = Json.string_field "state" fields in
  if kind <> "sample_receipt" || not (String.equal id expected) then Error "Unexpected sample receipt"
  else
    let* input = match Digest.consistent_of_hex_opt digest with
      | Some input when String.equal digest (Digest.to_hex input) -> Ok input
      | Some _ | None -> Error "Invalid sample input digest"
    in
    let* state = match state with
      | "unsettled" -> Ok Unsettled | "succeeded" -> Ok (Finished true)
      | "failed" -> Ok (Finished false) | _ -> Error "Unknown sample receipt state"
    in
    Ok { id; input; state }

let line receipt = Yojson.Safe.to_string (to_json receipt) ^ "\n"

let decode id contents =
  let read row =
    try Result.map_error (fun _ -> Storage_unavailable) (of_json ~expected:id (Yojson.Safe.from_string row))
    with Yojson.Json_error _ -> Error Storage_unavailable
  in
  let registration row =
    let* receipt = read row in
    match receipt.state with Unsettled -> Ok receipt | Finished _ -> Error Storage_unavailable
  in
  match String.split_on_char '\n' contents with
  | [""] -> Ok None
  | [first; ""] -> Result.map Option.some (registration first)
  | [first; last; ""] ->
    let* first = registration first in
    let* last = read last in
    (match last.state with
     | Finished _ when matches_input first last.input -> Ok (Some last)
     | Finished _ | Unsettled -> Error Storage_unavailable)
  | _ -> Error Storage_unavailable

let path ~root id = Filename.concat (Filename.concat root "runtime-sample-receipts") (id ^ ".jsonl")

let transaction f =
  try
    match f () with
    | Fs_compat.Private_file_succeeded value -> Ok value
    | Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
      Log.Server.warn "Sample receipt committed with cleanup failure: %s"
        (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
      Ok value
    | Private_file_failed _ | Private_file_failed_with_cleanup_failure _ -> Error Storage_unavailable
  with Unix.Unix_error _ | Sys_error _ -> Error Storage_unavailable

let decide id update (file : Fs_compat.owned_regular_file_contents) =
  match decode id file.content with
  | Error error -> None, Error error
  | Ok receipt -> update receipt

let existing ~root id ~missing update =
  let* result = transaction (fun () ->
    Fs_compat.update_existing_owned_private_file_durable_locked_result
      ~owner_uid:(Unix.geteuid ()) ~ownership_root:root (path ~root id) (fun file ->
        (* Only the creating transaction may initialize an empty file. *)
        if String.equal file.content "" then None, Error Storage_unavailable
        else decide id update file)) in
  match result with None -> missing | Some result -> result

let find ~root id =
  existing ~root id ~missing:(Ok None) (fun receipt -> None, Ok receipt)

let claim ~root id ~input =
  let file = path ~root id in
  match Keeper_fs_durable_directory.ensure ~ownership_root:root
          ~before_prepare:(fun () -> ()) ~before_directory_fsync:(fun _ -> ()) (Filename.dirname file) with
  | Error _ -> Error Storage_unavailable
  | Ok lease when not (Keeper_fs_durable_directory.lease_is_current lease) -> Error Storage_unavailable
  | Ok _ ->
    let* result = transaction (fun () ->
      Fs_compat.update_owned_private_file_durable_locked_result ~owner_uid:(Unix.geteuid ())
        ~ownership_root:root file (decide id (function
          | None ->
            let registration = { id; input; state = Unsettled } in
            Some (line registration), Ok (Fresh { root; registration })
          | Some receipt when matches_input receipt input -> None, Ok (Existing receipt)
          | Some _ -> None, Error Different_input))) in
    result

let admit ~root id ~input =
  let* receipt = find ~root id in
  match receipt with
  | Some receipt when matches_input receipt input -> Ok (Existing receipt)
  | Some _ -> Error Different_input
  | None -> claim ~root id ~input

let finish { root; registration } ~success =
  existing ~root registration.id ~missing:(Error Storage_unavailable) (function
    | Some receipt when matches_input receipt registration.input ->
      (match receipt.state with
       | Unsettled -> Some (line { receipt with state = Finished success }), Ok ()
       | Finished previous when Bool.equal previous success -> None, Ok ()
       | Finished _ -> None, Error Storage_unavailable)
    | Some _ | None -> None, Error Storage_unavailable)
