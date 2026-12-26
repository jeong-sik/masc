module Store = Workspace_verification_store

type withheld_reason =
  | Not_image_format
  | Body_not_filed
  | Body_unreadable
  | Body_identity_mismatch of Store.binary_body_identity_mismatch
  | Over_delivery_ceiling of { bytes : int; ceiling : int }
  | Over_response_budget

type preview =
  | Inline of { body_base64 : string }
  | Withheld of withheld_reason

let withheld_fields = function
  | Not_image_format -> [ "reason", `String "not_image_format" ]
  | Body_not_filed -> [ "reason", `String "body_not_filed" ]
  | Body_unreadable -> [ "reason", `String "body_unreadable" ]
  | Body_identity_mismatch { expected_bytes; actual_bytes; expected_sha256; actual_sha256 } ->
    [ "reason", `String "body_identity_mismatch"
    ; "expected_bytes", `Int expected_bytes
    ; "actual_bytes", `Int actual_bytes
    ; "expected_sha256", `String (Agent_core_sha256.to_hex expected_sha256)
    ; "actual_sha256", `String (Agent_core_sha256.to_hex actual_sha256)
    ]
  | Over_delivery_ceiling { bytes; ceiling } ->
    [ "reason", `String "over_delivery_ceiling"
    ; "bytes", `Int bytes
    ; "ceiling", `Int ceiling
    ]
  | Over_response_budget -> [ "reason", `String "over_response_budget" ]
;;

let preview_to_yojson = function
  | Inline { body_base64 } ->
    `Assoc [ "state", `String "inline"; "body_base64", `String body_base64 ]
  | Withheld reason -> `Assoc (("state", `String "withheld") :: withheld_fields reason)
;;

(* Base64 writes every 3 bytes as 4 characters and pads the last group with
   one or two [=], so the raw size of a body is known exactly from its encoded
   text without decoding it a second time. *)
let base64_group_chars = 4
let base64_group_bytes = 3

let raw_bytes_of_base64 encoded =
  let length = String.length encoded in
  let padding =
    if String.ends_with ~suffix:"==" encoded then 2
    else if String.ends_with ~suffix:"=" encoded then 1
    else 0
  in
  (length / base64_group_chars * base64_group_bytes) - padding
;;

(* One binary item's preview, given how much of the response budget is left.
   The order of the checks is the order of the causes an operator can act on:
   a format that never shows, a body that is too large, a body that is not
   there, and only then the budget, so a missing body is not reported as a
   full response. *)
let preview_of_binary ~base_path ~remaining item ~format ~bytes =
  match Store.image_media_type_of_binary_format format with
  | None -> Withheld Not_image_format
  | Some _media_type ->
    let ceiling = Store.verification_evidence_max_bytes in
    if bytes > ceiling
    then Withheld (Over_delivery_ceiling { bytes; ceiling })
    else (
      match Store.read_binary_body_base64 ~base_path item with
      | Error Store.Not_binary -> Withheld Not_image_format
      | Error Store.Body_not_filed -> Withheld Body_not_filed
      | Error (Store.Body_unreadable _) -> Withheld Body_unreadable
      | Error (Store.Body_identity_mismatch mismatch) -> Withheld (Body_identity_mismatch mismatch)
      | Error (Store.Over_delivery_ceiling { bytes; ceiling }) ->
        Withheld (Over_delivery_ceiling { bytes; ceiling })
      | Ok body_base64 ->
        if raw_bytes_of_base64 body_base64 > remaining
        then Withheld Over_response_budget
        else Inline { body_base64 })
;;

let previewed ~base_path items =
  let _remaining, rev =
    List.fold_left
      (fun (remaining, acc) (item : Store.submitted_evidence_item) ->
         match item with
         | Store.Evidence_artifact_binary { format; bytes; _ } ->
           let preview = preview_of_binary ~base_path ~remaining item ~format ~bytes in
           let remaining =
             match preview with
             | Inline { body_base64; _ } -> remaining - raw_bytes_of_base64 body_base64
             | Withheld _ -> remaining
           in
           remaining, (item, Some preview) :: acc
         | Store.Evidence_collaboration _
         | Store.Evidence_check _
         | Store.Evidence_note _
         | Store.Evidence_artifact _
         | Store.Evidence_artifact_body _
         | Store.Evidence_invalid_reference
         | Store.Evidence_artifact_unreadable _ -> remaining, (item, None) :: acc)
      (Tool_shard_limits.verification_operator_preview_budget_bytes, [])
      items
  in
  List.rev rev
;;

let previews ~base_path items = List.map snd (previewed ~base_path items)

let item_to_yojson (item, preview) =
  let persisted = Store.submitted_evidence_item_fields item in
  match preview with
  | Some preview -> `Assoc (persisted @ [ "preview", preview_to_yojson preview ])
  | None -> `Assoc persisted
;;

let access_to_yojson ~base_path = function
  | Store.Evidence_available { request; items } ->
    `Assoc
      [ "access", `String "available"
      ; "request", Store.request_header_to_yojson request
      ; "items", `List (List.map item_to_yojson (previewed ~base_path items))
      ]
  | Store.Evidence_unavailable _ as access -> Store.submitted_evidence_access_to_yojson access
;;

let file_to_yojson ~base_path ~index = function
  | Store.Evidence_unavailable _ -> Error "The retained evidence is unavailable"
  | Store.Evidence_available { request; items } ->
    let open Result.Syntax in
    let text ~name content =
      Ok (name, Base64.encode_string content, String.length content,
        Agent_core_sha256.digest_string content) in
    let artifact_name reference =
      match Store.classify_evidence_reference reference with
      | Store.Artifact_reference relative when Store.valid_producer_relative_path relative ->
        Ok (Filename.basename relative)
      | Store.Artifact_reference _ | Store.Note_reference _
      | Store.Collaboration_reference _ | Store.Check_reference _
      | Store.Unresolvable_reference ->
        Error "The artifact does not name a valid producer-relative file" in
    let* name, body_base64, bytes, sha256 =
      match if index < 0 then None else List.nth_opt items index with
      | None -> Error "The selected evidence item does not exist"
      | Some (Store.Evidence_note content) -> text ~name:"note.txt" content
      | Some (Store.Evidence_collaboration { content; sha256; _ }) ->
        if not (Agent_core_sha256.equal sha256 (Agent_core_sha256.digest_string content))
        then Error "The collaboration snapshot does not match its submitted SHA-256"
        else text ~name:"source.json" content
      | Some (Store.Evidence_check _ as item) ->
        text ~name:"check.json" (Yojson.Safe.to_string (Store.submitted_evidence_item_to_yojson item))
      | Some (Store.Evidence_artifact_body { reference; blob }) ->
        (* A text too large for the record was stored whole in the blob
           store. It is served as captured, after its bytes are checked
           against the record. The store checks the bytes against their own
           content address first: an address that names nothing comes back as
           [Ok None], and bytes that differ from their address as a typed
           failure. The refusal names which of those it was. *)
        let* name = artifact_name reference in
        let stored =
          Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256:blob.Tool_output.sha256 in
        (match stored with
         | Ok (Some body)
           when String.length body = blob.Tool_output.bytes
                && Agent_core_sha256.equal
                     (Agent_core_sha256.digest_string body)
                     blob.Tool_output.sha256 ->
           text ~name body
         | Ok (Some _) | Error (Tool_blob_store.Integrity_mismatch _) ->
           Error "The stored text does not match its recorded size or SHA-256"
         | Ok None -> Error "The stored text is no longer in the blob store"
         | Error (Tool_blob_store.Owned_read_failed error) ->
           Error
             ("The stored text cannot be read from the blob store: "
              ^ Fs_compat.owned_regular_file_read_error_to_string error)
         | Error (Tool_blob_store.Too_large _ | Tool_blob_store.Invalid_max_bytes _) ->
           Error "The stored text cannot be read from the blob store")
      | Some (Store.Evidence_artifact { reference; content; bytes }) ->
        if String.length content <> bytes then Error "The text snapshot does not contain the complete recorded file"
        else let* name = artifact_name reference in text ~name content
      | Some (Store.Evidence_artifact_binary { reference; bytes; sha256; _ } as item) ->
        let* name = artifact_name reference in
        (match Store.read_binary_body_for_operator_base64 ~base_path item with
         | Ok body -> Ok (name, body, bytes, sha256)
         | Error Store.Not_binary -> Error "The evidence is not a binary file"
         | Error Store.Body_not_filed -> Error "No copy of this file was retained"
         | Error (Store.Body_unreadable detail) -> Error ("The retained file cannot be read: " ^ detail)
         | Error (Store.Body_identity_mismatch _) -> Error "The retained file does not match its submitted size or SHA-256"
         | Error (Store.Over_delivery_ceiling { bytes; ceiling }) ->
           Error (Printf.sprintf "This file is %d bytes; the delivery ceiling is %d bytes" bytes ceiling))
      | Some Store.Evidence_invalid_reference -> Error "The submitted reference is invalid"
      | Some (Store.Evidence_artifact_unreadable _) -> Error "No readable file snapshot was retained"
    in
    Ok (`Assoc [ "task_id", `String request.task_id;
      "verification_id", `String request.id; "item_index", `Int index;
      "name", `String name; "body_base64", `String body_base64;
      "bytes", `Int bytes; "sha256", `String (Agent_core_sha256.to_hex sha256) ])

type inspection =
  { task_id : string
  ; verification_id : string
  ; producer : string option
  ; authority_kind : string
  ; authority_actor : string
  ; access : Store.submitted_evidence_access
  }

(* The ids name one directory entry and one task record, so a blank, padded
   or path-bearing id is refused before the store is asked: [verification_id]
   becomes a file name. *)
let inspect ~base_path ~operator_id ~task_id ~verification_id =
  if task_id = "" || task_id <> String.trim task_id || verification_id = ""
     || verification_id <> String.trim verification_id
     || Filename.basename verification_id <> verification_id
  then Error "exact task_id and verification_id are required"
  else (
    let authority = Masc_domain.Human_operator { operator_id } in
    let access =
      Store.inspect_submitted_evidence_for_operator
        ~base_path ~request_id:verification_id ~task_id ~operator_id
    in
    let producer =
      match access with
      | Store.Evidence_available { request; _ } -> Some request.Store.worker
      | Store.Evidence_unavailable _ -> None
    in
    Ok
      { task_id
      ; verification_id
      ; producer
      ; authority_kind = Masc_domain.completion_authority_kind authority
      ; authority_actor = Masc_domain.completion_authority_actor authority
      ; access
      })
;;
