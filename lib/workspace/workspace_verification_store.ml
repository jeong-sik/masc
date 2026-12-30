include Workspace_verification_snapshot

type artifact_payload =
  | Text_payload of
      { content : string  (** the whole text; no reader cuts it *)
      ; bytes : int
      }
  | Binary_payload of
      { data : string  (** the raw bytes as read; the store persists them as the evidence body *)
      ; bytes : int  (** the byte count, measured on the original *)
      ; sha256 : Agent_core_sha256.t
      ; format : binary_format  (** derived from the reference's extension *)
      }

type artifact_read_result = (artifact_payload, evidence_read_failure) result

let project_root_of_base_path base_path =
  if Filename.basename base_path = Common.masc_dirname then
    Filename.dirname base_path
  else
    base_path

let producer_host_root ~base_path ~producer =
  let base_path = project_root_of_base_path base_path in
  let declaration_path =
    Config_dir_resolver.keeper_toml_path_for_base_path ~base_path
      (Playground_paths.sanitize_keeper_name producer)
  in
  Keeper_sandbox_config.host_root_abs_of_producer
    ~base_path ~agent_name:producer ~declaration_path

(* The two directories under the masc directory this store writes. The sweep
   scope names them: a request record is scanned for the content addresses it
   holds, and the evidence bodies are files that reference no blob. *)
let verifications_dirname = Masc_entry.(name Verifications)

let active_verifications_dir base_path =
  let base_path = project_root_of_base_path base_path in
  Filename.concat (Common.masc_dir_from_base_path ~base_path) verifications_dirname

let verifications_dir base_path =
  active_verifications_dir base_path

let request_path base_path req_id =
  Filename.concat (verifications_dir base_path) (req_id ^ ".json")

let load_request_for_evidence base_path req_id =
  let path = request_path base_path req_id in
  if req_id="" || req_id<>String.trim req_id || Filename.basename req_id<>req_id then
    Error Request_scope_mismatch
  else if not (Sys.file_exists path) then
    Error Request_not_found
  else
    try
      let json = Safe_ops.read_json_eio path in
      match request_header_of_yojson json with
      | Error detail -> Error (Request_header_invalid detail)
      | Ok request when request.id<>req_id -> Error Request_scope_mismatch
      | Ok request ->
        (match submitted_evidence_snapshot_of_request_json json with
         | Error detail -> Error (Evidence_snapshot_invalid detail)
         | Ok snapshot -> Ok (request, snapshot))
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Error (Request_load_error (Printexc.to_string exn))

type utf8_scan =
  | Utf8_valid
  | Utf8_incomplete_at of int
  | Utf8_invalid

let scan_utf8 bytes =
  let length = String.length bytes in
  let byte index = Char.code bytes.[index] in
  let continuation index =
    index < length && byte index land 0xC0 = 0x80
  in
  let rec loop index =
    if index = length then Utf8_valid
    else
      let first = byte index in
      if first <= 0x7F then loop (index + 1)
      else
        let required, second_min, second_max =
          if first >= 0xC2 && first <= 0xDF then 2, 0x80, 0xBF
          else if first = 0xE0 then 3, 0xA0, 0xBF
          else if (first >= 0xE1 && first <= 0xEC) || (first >= 0xEE && first <= 0xEF)
          then 3, 0x80, 0xBF
          else if first = 0xED then 3, 0x80, 0x9F
          else if first = 0xF0 then 4, 0x90, 0xBF
          else if first >= 0xF1 && first <= 0xF3 then 4, 0x80, 0xBF
          else if first = 0xF4 then 4, 0x80, 0x8F
          else 0, 0, 0
        in
        if required = 0 then Utf8_invalid
        else if index + required > length then Utf8_incomplete_at index
        else
          let second = byte (index + 1) in
          if
            second < second_min
            || second > second_max
            || (required >= 3 && not (continuation (index + 2)))
            || (required = 4 && not (continuation (index + 3)))
          then Utf8_invalid
          else loop (index + required)
  in
  loop 0

let evidence_read_failure_of_owned_read_failure = function
  | Fs_compat.Ownership_boundary_rejected _ ->
    Evidence_outside_worker_playground
  | Path_is_not_regular_file { kind; _ } ->
    if kind = Unix.S_LNK then Evidence_symbolic_link else Evidence_not_regular_file
  | Owned_path_owner_mismatch _ -> Evidence_read_error "file ownership does not match requested UID"
  | Owned_path_writable_by_others _ -> Evidence_read_error "file parent is writable by other users"
  | Filesystem_identity_changed _ ->
    Evidence_changed_during_read
  | Owned_file_operation_failed { cause; _ } ->
    Evidence_read_error (Printexc.to_string cause)

let binary_format_of_path path =
  let extension = String.lowercase_ascii (Filename.extension path) in
  if extension = ""
  then None
  else
    binary_format_of_string
      (String.sub extension 1 (String.length extension - 1))

let image_media_type_of_binary_format = function
  | Bmp_png -> Some "image/png"
  | Bmp_jpeg | Bmp_jpg -> Some "image/jpeg"
  | Bmp_gif -> Some "image/gif"
  | Bmp_webp -> Some "image/webp"
  | Bmp_pdf | Bmp_wav | Bmp_mp3 | Bmp_ogg | Bmp_flac | Bmp_mp4 | Bmp_zip
  | Bmp_avif | Bmp_ico | Bmp_woff | Bmp_woff2 | Bmp_ttf | Bmp_otf | Bmp_webm
  | Bmp_raw _ ->
      None

(* Whether a reference names a format the store adopts as binary. *)
let is_binary_artifact_path path = Option.is_some (binary_format_of_path path)

let payload_of_complete_bytes ~path content =
  match binary_format_of_path path with
  | Some format ->
      Ok
        (Binary_payload
           { data = content
           ; bytes = String.length content
           ; format
           ; sha256 = Agent_core_sha256.digest_string content
           })
  | None ->
      (match scan_utf8 content with
       | Utf8_valid -> Ok (Text_payload { content; bytes = String.length content })
       | Utf8_incomplete_at _ | Utf8_invalid -> Error Evidence_invalid_utf8)

(* The ceiling on one text artifact. A file under it is read whole: inline up
   to {!verification_evidence_max_bytes}, above that as a stored body. A text
   file over it is not read: the reader stops one byte past the ceiling and
   the item records [Too_large] with the size. The number is the media
   inspection's, named here for text because the reason it bounds is the same
   one string held in memory while the record is written. *)
let text_artifact_max_bytes = 64 * 1024 * 1024

(* The direct host read, bounded before it allocates. At most one byte past
   the text ceiling is read. A file that fits is classified whole. A text file
   over the ceiling is [Too_large] and nothing more of it is read. A binary
   file keeps the whole read whatever its size: the store adopts known binary
   formats whole and files them as the evidence body. *)
let read_host_artifact ~ownership_root path =
  let failure (error : Fs_compat.owned_regular_file_read_error) =
    evidence_read_failure_of_owned_read_failure error.failure
  in
  if is_binary_artifact_path path then
    match Fs_compat.load_owned_regular_file ~ownership_root path with
    | Error error -> Error (failure error)
    | Ok None -> Error Evidence_missing
    | Ok (Some content) -> payload_of_complete_bytes ~path content
  else
    match
      Fs_compat.load_owned_regular_file_prefix ~ownership_root
        ~max_bytes:(text_artifact_max_bytes + 1) path
    with
    | Error error -> Error (failure error)
    | Ok None -> Error Evidence_missing
    | Ok (Some { content; file_size; _ }) ->
      (* One byte past the ceiling came back, so a longer file shows it in
         the length: a file of exactly the ceiling is under it and one byte
         more is not. *)
      if String.length content > text_artifact_max_bytes
      then Error (Too_large { cap = text_artifact_max_bytes; at_least = file_size })
      else payload_of_complete_bytes ~path content

let artifact_reference_prefix = "artifact:"

let strip_prefix ~prefix value =
  if String.starts_with ~prefix value
  then
    Some
      (String.sub
         value
         (String.length prefix)
         (String.length value - String.length prefix))
  else None

(* The shared reference grammar. Artifact/note capture lives here;
   collaboration capture lives above Workspace so Board dependencies
   do not form a cycle. Both persist the same closed evidence-item type. *)
type reference_form =
  | Artifact_reference of string
  | Note_reference of string
  | Collaboration_reference of collaboration_kind * string
  | Check_reference of string
  | Unresolvable_reference

let classify_evidence_reference reference =
  match collaboration_reference reference with
  | Some (kind, id) -> Collaboration_reference (kind, id)
  | None ->
  match check_reference reference with
  | Some run_id -> Check_reference run_id
  | None -> match strip_prefix ~prefix:artifact_reference_prefix reference with
  | Some relative_path -> Artifact_reference relative_path
  | None ->
    (match strip_prefix ~prefix:note_reference_prefix reference with
     | Some note when not (String.equal (String.trim note) "") ->
       Note_reference note
     | Some _ | None -> Unresolvable_reference)
;;

let artifact_reference_form =
  artifact_reference_prefix ^ "<producer-root-relative-path>"
;;

let note_reference_form = note_reference_prefix ^ "<text>"
let resolvable_reference_forms =
  [ artifact_reference_form; note_reference_form ]
  @ List.map collaboration_reference_form all_collaboration_kinds

let submission_reference_forms = resolvable_reference_forms @ [ check_reference_form ]

let valid_producer_relative_path path =
  Filename.is_relative path
  && not (String.equal path "")
  && (String.split_on_char '/' path
      |> List.for_all (fun segment ->
        not
          (String.equal segment ""
           || String.equal segment "."
           || String.equal segment "..")))

type host_tree = Agent_bundle | Docker_mount
type producer_host = { producer : Keeper_id.Keeper_name.t; root : string }

let bind_producer_host ~base_path ~producer tree =
  let name = Keeper_id.Keeper_name.to_string producer in
  let relative_root = match tree with
    | Agent_bundle -> Playground_paths.bundle_root name
    | Docker_mount -> Keeper_sandbox_config.host_root_rel_of_profile Docker name in
  let root =
    Filename.concat (project_root_of_base_path base_path) relative_root
    |> Env_config_core.strip_trailing_slashes in
  { producer; root }

let bound_host_root host = host.root

let producer_host_reader {producer; root} ~worker ~relative =
  if String.equal worker (Keeper_id.Keeper_name.to_string producer)
     && valid_producer_relative_path relative then
    read_host_artifact ~ownership_root:root (Filename.concat root relative)
  else Error Evidence_outside_worker_playground

(* A producer-relative artifact path resolves against the producer's sandbox
   root and nowhere else.

   A submitter often writes the path relative to the checkout it worked in
   ([lib/foo.ml] rather than [masc/lib/foo.ml]), and the direct concat then
   misses. This store used to guess the rest: it enumerated [repos/*] and
   accepted the read when exactly one entry held the file. That guess was
   wrong twice over. It hardcoded a [repos/] segment, which
   {!Keeper_playground_checkouts} exists to remove — a keeper puts its
   checkouts where it likes, and the ones at the top level were invisible to
   it. And where a keeper holds the same repository several times, the file
   sits in several checkouts with different content, so the arm that reads
   "exactly one match" is the arm that never fires for the layout that most
   needs it.

   Reading a file the submitter did not name is worse than not reading one:
   the judge receives content without knowing which checkout produced it.
   So the miss stays a typed [Evidence_artifact_unreadable] and travels to
   the judge, which holds Read/Grep on this same root and a [root_layout]
   naming every checkout under it. Resolving a checkout-relative path is the
   judge's call, and [verification.lookup.producer_tree] already tells it to
   make that call. *)

(* The reader is injected because where an artifact lives depends on the
   producer's sandbox profile, and that policy sits above this library: a
   Docker keeper's files sit on the host playground this code can reach, while
   a microvm/remote-ssh keeper's files sit inside the guest's work volume,
   which only the sandbox backend can read. Without a reader the direct host
   read stands (tests, host-profile keepers); with one, every artifact read --
   snapshot and size pre-check alike -- goes through it, so the two can never
   disagree about where a file is. *)
let evidence_body_directory = Masc_entry.(name Evidence)

let is_plain_segment segment =
  not (String.equal segment "")
  && not (String.equal segment ".")
  && not (String.equal segment "..")
  && not (String.contains segment '/')
  && not (String.contains segment '\\')
  && not (String.contains segment '\000')

(* Where a binary artifact's bytes are filed: the
   verification-owned evidence directory, one file per item index. The path
   recorded on the item is spelled relative to the workspace's masc
   directory so the judge's side resolves it under any base_path. Returns
   [None] when no request id was given -- the hash still stands, the body
   is simply not filed. *)
let persist_binary_body ~base_path ?request_id ?index data =
  match (request_id, index) with
  | Some request_id, Some index
    when is_plain_segment request_id && index >= 0 ->
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let dir = Filename.concat (Filename.concat masc_dir evidence_body_directory) request_id in
    Fs_compat.mkdir_p dir;
    let file = Printf.sprintf "%d.bin" index in
    let target = Filename.concat dir file in
    (match Fs_compat.save_file_atomic_strict target data with
     | Ok () ->
       Some (Filename.concat (Filename.concat evidence_body_directory request_id) file)
     | Error msg -> raise (Sys_error msg))
  | _ -> None

let delete_filed_bodies ~base_path ~request_id =
  if not (is_plain_segment request_id)
  then Error (Printf.sprintf "%S is not a verification id" request_id)
  else (
    let masc_dir = Common.masc_dir_from_base_path ~base_path in
    let dir = Filename.concat (Filename.concat masc_dir evidence_body_directory) request_id in
    match Fs_compat.remove_tree dir with
    | () -> Ok ()
    | exception ((Sys_error _ | Unix.Unix_error _) as error) ->
      Error (Printf.sprintf "delete %s: %s" dir (Printexc.to_string error)))

(* Why a filed body did not come back as base64. Each case is a different
   posture for the judge: the item was never an image
   block candidate, the body was never filed (decoded from persistence, not
   captured), the file is gone or unreadable, or the body is above the
   delivery ceiling and is judged on its recorded hash and size. A caller
   that reads only a string cannot tell these apart, so the sum is closed
   and carries the numbers the ceiling case is decided on. *)
type binary_body_identity_mismatch =
  { expected_bytes : int
  ; actual_bytes : int
  ; expected_sha256 : Agent_core_sha256.t
  ; actual_sha256 : Agent_core_sha256.t
  }

type read_binary_error =
  | Not_binary
  | Body_not_filed
  | Body_unreadable of string
  | Body_identity_mismatch of binary_body_identity_mismatch
  | Over_delivery_ceiling of { bytes : int; ceiling : int }

(* Read the request-owned body back as base64, including after the snapshot
   was decoded from persistence. Missing bodies and bodies above the capture
   ceiling are not delivered as images; their recorded references remain in
   the review evidence. The runtime still owns model capability selection. *)
(* The shape [persist_binary_body] writes: evidence/<request id>/<n>.bin. The
   persisted snapshot is a JSON document anyone with write access to the store
   can change, and the operator route sends a body's bytes to its caller, so a
   path of any other shape is refused rather than joined to the data
   directory. *)
let filed_body_path ?expected_request_id relative =
  match String.split_on_char '/' relative with
  | [ directory; request_id; file ]
    when String.equal directory evidence_body_directory
         && is_plain_segment request_id
         && Option.fold ~none:true ~some:(String.equal request_id) expected_request_id
         && is_plain_segment file
         && String.ends_with ~suffix:".bin" file -> true
  | _ -> false

let read_binary_body_at_limit ?expected_request_id ~max_bytes ~base_path (item : submitted_evidence_item) =
  match item with
  | Evidence_artifact_binary { body = Some relative; bytes = expected_bytes; sha256 = expected_sha256; _ } ->
    if not (filed_body_path ?expected_request_id relative)
    then Error (Body_unreadable "body path is not under the evidence directory")
    else
    let ownership_root = Common.masc_dir_from_base_path ~base_path in
    let path = Filename.concat ownership_root relative in
    (match Fs_compat.load_owned_regular_file_prefix ~ownership_root
             ~max_bytes path with
     | Error error ->
       Error (Body_unreadable (Fs_compat.owned_regular_file_read_error_to_string error))
     | Ok None -> Error (Body_unreadable "filed binary body is missing")
     | Ok (Some body) when body.truncated ->
       Error (Over_delivery_ceiling
         { bytes = body.file_size; ceiling = max_bytes })
     | Ok (Some body) ->
       let actual_bytes = String.length body.content in
       let actual_sha256 = Agent_core_sha256.digest_string body.content in
       if actual_bytes <> expected_bytes
          || not (Agent_core_sha256.equal actual_sha256 expected_sha256)
       then Error (Body_identity_mismatch
         { expected_bytes; actual_bytes; expected_sha256; actual_sha256 })
       else Ok body.content)
  | Evidence_artifact_binary { body = None; _ } -> Error Body_not_filed
  | Evidence_collaboration _ -> Error Not_binary
  | Evidence_check _ -> Error Not_binary
  | Evidence_note _ -> Error Not_binary
  | Evidence_artifact _ -> Error Not_binary
  | Evidence_artifact_body _ -> Error Not_binary
  | Evidence_invalid_reference -> Error Not_binary
  | Evidence_artifact_unreadable _ -> Error Not_binary

let read_request_binary_body ~base_path ~request_id item =
  read_binary_body_at_limit ~expected_request_id:request_id
    ~max_bytes:verification_evidence_max_bytes ~base_path item

let read_binary_body_base64 ~base_path item =
  read_binary_body_at_limit ~max_bytes:verification_evidence_max_bytes ~base_path item
  |> Result.map Base64.encode_string

(* The whole filed body, bounded by the size its item records. *)
let read_whole_binary_body ~base_path item =
  match item with
  | Evidence_artifact_binary { bytes; _ } when bytes >= 0 ->
    (match read_binary_body_at_limit ~max_bytes:bytes ~base_path item with
     | Error (Over_delivery_ceiling _) ->
       Error (Body_unreadable "filed body exceeds its recorded size")
     | Error ((Not_binary | Body_not_filed | Body_unreadable _
              | Body_identity_mismatch _) as error) -> Error error
     | Ok body -> Ok body)
  | Evidence_artifact_binary _ -> Error (Body_unreadable "negative recorded file size")
  | Evidence_collaboration _ | Evidence_check _ | Evidence_note _ | Evidence_artifact _
  | Evidence_artifact_body _
  | Evidence_invalid_reference | Evidence_artifact_unreadable _ -> Error Not_binary

let read_binary_body_for_operator_base64 ~base_path item =
  read_whole_binary_body ~base_path item |> Result.map Base64.encode_string

(* A copy taken at submission, read back from where the capture put it: the
   record, the blob store or the evidence directory. *)
type captured_copy =
  { bytes : int
  ; read : unit -> (string, string) result
  }

type captured_file =
  { reference : string
  ; path : string
  ; copy : (captured_copy, string) result
  }

let stored_text ~base_path blob =
  match
    Tool_blob_store.fetch (Tool_blob_store.create ~base_path)
      ~sha256:blob.Tool_output.sha256
  with
  | Ok (Some body) when String.length body = blob.Tool_output.bytes -> Ok body
  | Ok (Some _) -> Error "the stored text is not the size the submission recorded"
  | Ok None -> Error "the stored text is no longer in the blob store"
  | Error error -> Error (Tool_blob_store.fetch_error_to_string error)

let filed_body ~base_path item =
  match read_whole_binary_body ~base_path item with
  | Ok body -> Ok body
  | Error Not_binary -> Error "the item is not a binary file"
  | Error Body_not_filed -> Error "no copy of the file was filed"
  | Error (Body_unreadable detail) -> Error ("the filed copy does not read: " ^ detail)
  | Error (Body_identity_mismatch _) ->
    Error "the filed copy is not the size or SHA-256 the submission recorded"
  | Error (Over_delivery_ceiling _) -> Error "the filed copy exceeds its recorded size"

let captured_files ~base_path items =
  List.filter_map
    (fun (item : submitted_evidence_item) ->
      let file reference copy =
        match classify_evidence_reference reference with
        | Artifact_reference path -> Some { reference; path; copy }
        | Note_reference _ | Collaboration_reference _ | Check_reference _
        | Unresolvable_reference -> None
      in
      match item with
      | Evidence_artifact { reference; content; bytes } ->
        file reference (Ok { bytes; read = (fun () -> Ok content) })
      | Evidence_artifact_body { reference; blob } ->
        file reference
          (Ok { bytes = blob.Tool_output.bytes; read = (fun () -> stored_text ~base_path blob) })
      | Evidence_artifact_binary { reference; bytes; _ } ->
        file reference (Ok { bytes; read = (fun () -> filed_body ~base_path item) })
      | Evidence_artifact_unreadable { reference; reason } ->
        file reference (Error (evidence_read_failure_code reason))
      | Evidence_collaboration _ | Evidence_check _ | Evidence_note _
      | Evidence_invalid_reference -> None)
    items

(* Where a text artifact goes. Up to the inline cap it is written into the
   record. Above it the whole text goes to the content-addressed blob store
   and the record keeps the address, so the same bytes stored twice name one
   blob and the sweep counts the reference. *)
let store_text_artifact ~base_path ~reference ~content ~bytes =
  if String.length content <> bytes then
    Evidence_artifact_unreadable
      { reference; reason = Evidence_read_error "The text did not match its reported byte count" }
  else if bytes <= verification_evidence_max_bytes
  then Evidence_artifact { reference; content; bytes }
  else
    let store = Tool_blob_store.create ~base_path in
    match Tool_blob_store.put_durable store ~bytes:content ~mime:"text/plain" with
    | blob -> Evidence_artifact_body { reference; blob }
    | exception ((Sys_error _ | Unix.Unix_error _) as error) ->
      (* The store promises [Sys_error] for a failed write, but a directory
         it cannot enter or create surfaces as a Unix error. A submit must
         not fail because the store is unusable: the item says so instead. *)
      Evidence_artifact_unreadable
        { reference; reason = Storage_failed (Printexc.to_string error) }

let store_binary_artifact ~base_path ~request_id ~index ~reference ~data ~bytes ~sha256 ~format =
  match persist_binary_body ~base_path ?request_id ?index data with
  | body -> Evidence_artifact_binary { reference; bytes; sha256; format; body }
  | exception ((Sys_error _ | Unix.Unix_error _) as error) ->
    Evidence_artifact_unreadable
      { reference; reason = Storage_failed (Printexc.to_string error) }

let inspect_producer_relative_artifact ?artifact_read ?request_id ?index ~base_path
  ~worker ~reference relative_path =
  if not (valid_producer_relative_path relative_path)
  then Evidence_invalid_reference
  else
    match artifact_read with
    | Some read -> (
        match read ~worker ~relative:relative_path with
        | Error reason -> Evidence_artifact_unreadable { reference; reason }
        | Ok (Binary_payload { data; bytes; sha256; format }) ->
            (* Bytes that are not text are evidence too: the snapshot keeps
               the hash and the size, and the bytes are filed as the body. *)
            store_binary_artifact
              ~base_path ~request_id ~index ~reference ~data ~bytes ~sha256 ~format
        | Ok (Text_payload { content; bytes }) ->
          (* An injected reader hands back bytes from another lane (a guest
             [cat]), so the same scan holds the line here as in the direct
             read: every reader answers under one boundary. *)
          (match scan_utf8 content with
           | Utf8_valid -> store_text_artifact ~base_path ~reference ~content ~bytes
           | Utf8_incomplete_at _ | Utf8_invalid ->
             Evidence_artifact_unreadable { reference; reason = Evidence_invalid_utf8 }))
    | None -> (
    match Keeper_id.Keeper_name.of_string worker with
    | Error _ -> Evidence_artifact_unreadable {reference; reason = Evidence_outside_worker_playground}
    | Ok producer ->
    let ownership_root =
      producer_host_root ~base_path ~producer:worker
      |> Env_config_core.strip_trailing_slashes
    in
    let mount = Filename.concat (project_root_of_base_path base_path)
        (Keeper_sandbox_config.host_root_rel_of_profile Docker worker)
        |> Env_config_core.strip_trailing_slashes in
    let tree = if String.equal ownership_root mount then Docker_mount else Agent_bundle in
    let host = bind_producer_host ~base_path ~producer tree in
    match producer_host_reader host ~worker ~relative:relative_path with
    | Ok (Text_payload { content; bytes }) ->
      store_text_artifact ~base_path ~reference ~content ~bytes
    | Ok (Binary_payload { data; bytes; sha256; format }) ->
      store_binary_artifact
        ~base_path ~request_id ~index ~reference ~data ~bytes ~sha256 ~format
    | Error (Evidence_missing as reason)
    | Error (Evidence_not_regular_file as reason)
    | Error (Evidence_outside_worker_playground as reason)
    | Error (Evidence_invalid_utf8 as reason)
    | Error (Evidence_symbolic_link as reason)
    | Error (Evidence_changed_during_read as reason)
    | Error (Evidence_read_error _ as reason)
    | Error (Too_large _ as reason)
    | Error (Storage_failed _ as reason) ->
      Evidence_artifact_unreadable { reference; reason } )

let snapshot_submitted_evidence_item ?artifact_read ?request_id ?index ~base_path
    ~worker reference =
  match classify_evidence_reference reference with
  | Artifact_reference relative_path ->
    inspect_producer_relative_artifact
      ?artifact_read
      ?request_id
      ?index
      ~base_path
      ~worker
      ~reference
      relative_path
  | Note_reference note -> Evidence_note note
  | Collaboration_reference _ | Check_reference _ | Unresolvable_reference ->
    Evidence_invalid_reference

let snapshot_submitted_evidence ?artifact_read ?request_id ~base_path ~worker references =
  List.mapi
    (fun index reference ->
      snapshot_submitted_evidence_item
        ?artifact_read
        ?request_id
        ~index
        ~base_path
        ~worker
        reference)
    references

let submission_receipt ~base_path ~request_id ~task_id ~worker =
  let open Result.Syntax in
  let* request, items = load_request_for_evidence base_path request_id in
  if not (String.equal request.id request_id
          && String.equal request.task_id task_id
          && String.equal request.worker worker)
  then Error Request_scope_mismatch
  else
    let diagnostics = List.filter_map (function
      | (Evidence_artifact_unreadable _ | Evidence_invalid_reference) as item ->
        Some (submitted_evidence_item_to_yojson item)
      | Evidence_check
          { files = Partly_checked _ | Differs_from_checked | Not_compared _; _ } as item ->
        Some (submitted_evidence_item_metadata_to_yojson item)
      | Evidence_check { files = Same_as_checked; _ }
      | Evidence_artifact _
      | Evidence_artifact_body _
      | Evidence_artifact_binary _ | Evidence_note _ | Evidence_collaboration _ -> None)
      items in
    let text_files = List.filter_map (function
      | (Evidence_artifact _ | Evidence_artifact_body _) as item ->
        Some (submitted_evidence_item_metadata_to_yojson item)
      | Evidence_artifact_binary _ | Evidence_check _ | Evidence_note _
      | Evidence_collaboration _ | Evidence_artifact_unreadable _ | Evidence_invalid_reference ->
        None) items in
    Ok (`Assoc [ "task_id", `String request.task_id; "verification_id", `String request.id;
      "text_files", `List text_files; "diagnostics", `List diagnostics ])
;;

let inspect_submitted_evidence_for_authority ~base_path ~request_id ~task_id
    ~task_worker ~(authority : Masc_domain.completion_authority) =
  if not (Masc_domain.completion_authority_has_identity authority)
  then
    Evidence_unavailable
      { request_id; reason = Completion_authority_identity_missing }
  else
    match load_request_for_evidence base_path request_id with
    | Error reason -> Evidence_unavailable { request_id; reason }
    | Ok (request, snapshot) ->
      if
        String.equal request.task_id task_id
        && String.equal request.worker task_worker
      then Evidence_available { request; items = snapshot }
      else
        Evidence_unavailable
          { request_id
          ; reason = Request_scope_mismatch
          }
;;

let inspect_submitted_evidence_for_operator ~base_path ~request_id ~task_id ~operator_id =
  let authority=Masc_domain.Human_operator {operator_id} in
  if not (Masc_domain.completion_authority_has_identity authority) then
    Evidence_unavailable {request_id;reason=Completion_authority_identity_missing}
  else match load_request_for_evidence base_path request_id with
    | Error reason -> Evidence_unavailable {request_id;reason}
    | Ok (request,items) when request.task_id=task_id -> Evidence_available {request;items}
    | Ok _ -> Evidence_unavailable {request_id;reason=Request_scope_mismatch}
