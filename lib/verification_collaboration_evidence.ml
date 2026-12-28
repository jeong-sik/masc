module Store = Workspace_verification_store

type authority = Task_producer of string | Goal_workspace

type error =
  | Invalid_request of string
  | Access_denied of string
  | Source_unavailable of string
  | Storage_failed of string

type capture_error = { source_reference : string option; cause : error }

let error_fields = function
  | Invalid_request detail -> "verification_source_invalid_request", detail
  | Access_denied detail -> "verification_source_access_denied", detail
  | Source_unavailable detail -> "verification_source_unavailable", detail
  | Storage_failed detail -> "verification_source_storage_failed", detail

let encode_error source_reference error =
  let code, detail = error_fields error in
  let fields = ["code", `String code; "detail", `String detail] in
  Yojson.Safe.to_string (`Assoc (match source_reference with
    | None -> fields
    | Some reference -> ("reference", `String reference) :: fields))

let error_to_string error = encode_error None error
let capture_error_to_string { source_reference; cause } = encode_error source_reference cause

open Result.Syntax

let protect f =
  try f () with
  | (Sys_error _ | Unix.Unix_error _ | Eio.Io _ | Yojson.Json_error _) as error ->
    Error (Storage_failed (Printexc.to_string error))

(* Board is the process's active workspace store. Do not join it to task/Goal
   state belonging to another config, nor expose its directory as a file root. *)
let require_workspace config =
  let store = Board_dispatch.backend () in
  match Board_dispatch.check_store_workspace ~base_path:config.Workspace.base_path store with
  | Ok () -> Ok ()
  | Error (Board_dispatch.Workspace_mismatch _
      | Board_dispatch.Workspace_binding_refused _) ->
    Error (Access_denied "review workspace does not own the active Board store")

let require_visible authority (post : Board.post) =
  let reader = match authority with
    | Task_producer producer -> Masc_board_handlers.Board_access.named producer
    | Goal_workspace -> Masc_board_handlers.Board_access.Anonymous in
  if Masc_board_handlers.Board_access.can_read ~reader post then Ok ()
  else
    Error (Access_denied
      "Direct discussion is outside this review authority's recorded readership")

(* The canonical Board handler trims the id before an exact lookup; an id this
   reader keeps untrimmed would miss the same source it finds. *)
let required_id args field =
  match Option.map String.trim (Json_util.get_string args field) with
  | Some value when value <> "" -> Ok value
  | Some _ | None -> Error (Invalid_request (field ^ " is required for an exact source lookup"))

(* The comment arguments select one page of a submitted Board thread. Their
   names come from the module that reads them. *)
let comment_argument_names = Board.Comment_page.argument_names

let comment_arguments = function
  | `Assoc fields -> `Assoc (List.filter (fun (name, _) -> List.mem name comment_argument_names) fields)
  | _ -> `Assoc []

(* A cursor names the observation it continues: the digest of its source and
   a UTF-8 byte offset. A page selected by comment arguments adds them as
   [select], so the continuation depends on nothing the caller has to repeat. *)
let cursor_member_names = ["source_sha256"; "byte_offset"; "select"]

let cursor_of args =
  match args with
  | `Assoc fields -> Ok (List.assoc_opt "cursor" fields)
  | _ -> Error (Invalid_request "source lookup arguments must be an object")

let cursor_parts = function
  | `Assoc fields
    when List.for_all (fun (name, _) -> List.mem name cursor_member_names) fields
         && (match List.assoc_opt "select" fields with
             | None | Some (`Assoc _) -> true
             | Some _ -> false) ->
    (match List.assoc_opt "source_sha256" fields, List.assoc_opt "byte_offset" fields with
     | Some (`String digest), Some (`Int offset) -> Ok (digest, offset, List.assoc_opt "select" fields)
     | _ -> Error (Invalid_request "invalid source cursor"))
  | _ -> Error (Invalid_request "invalid source cursor")

(* The same wire budget used by the verifier's bridge. Pages carry exact
   JSON text, not an excerpt; the digest pins every cursor to one observation.
   [select] is the comment arguments that chose this page; the next cursor
   carries them. A cursor that carries a selection continues a page that has
   the same one. A page with a selection is also continued by a cursor that
   carries none: the caller then selected the page itself, and the digest
   still pins the bytes. The bytes are the submitted capture and do not
   change, so a digest that differs means the request reads another page. *)
let page_source ~args ~select source =
  let bytes = Yojson.Safe.to_string source in
  let total = String.length bytes in
  let digest = Agent_core_sha256.hex bytes in
  let budget = Tool_bridge.default_externalize_threshold_bytes in
  let* cursor = cursor_of args in
  let* cursor = match cursor with
    | None -> Ok None
    | Some cursor ->
      let* expected, offset, carried = cursor_parts cursor in
      if not (String.equal expected digest) then
        Error (Source_unavailable
          "this cursor does not name the page the request reads: pass next_cursor whole as cursor and keep the same source id")
      else if offset > 0 && offset < total
        && String_util.utf8_char_boundary bytes offset = offset
        && (match select, carried with
            | None, None | Some _, None -> true
            | Some select, Some carried -> Yojson.Safe.equal select carried
            | None, Some _ -> false)
      then Ok (Some offset)
      else Error (Invalid_request "invalid source cursor") in
  match cursor with
  | None when total <= budget -> Ok source
  | None | Some _ ->
    let offset = match cursor with None -> 0 | Some offset -> offset in
    let page ending =
      let next = if ending = total then `Null else
        `Assoc (("source_sha256", `String digest) :: ("byte_offset", `Int ending)
                  :: (match select with None -> [] | Some select -> ["select", select])) in
      `Assoc ["representation", `String "source_json_page";
        "source_sha256", `String digest; "total_bytes", `Int total;
        "byte_offset", `Int offset; "content", `String (String.sub bytes offset (ending - offset));
        "next_cursor", next] in
    let rec fit low high =
      if low >= high then low else
        let mid = low + ((high - low + 1) / 2) in
        let ending = String_util.utf8_char_boundary bytes mid in
        if String.length (Yojson.Safe.to_string (page ending)) <= budget
        then fit mid high else fit low (mid - 1) in
    let ending = String_util.utf8_char_boundary bytes (fit offset (min total (offset + budget))) in
    if ending <= offset then Error (Source_unavailable "source page envelope exceeds the bridge budget")
    else Ok (page ending)

let board_error = function
  | Board.Post_not_found _ -> Source_unavailable "referenced Board post was not found; no deletion or expiry is inferred"
  | (Board.Invalid_id _ | Board.Validation_error _) as error ->
    Invalid_request (Board_tool.board_error_to_string error)
  | Board.Unauthorized _ as error -> Access_denied (Board_tool.board_error_to_string error)
  | (Board.Io_error _ | Board.Recipient_lookup_failed _) as error ->
    Storage_failed (Board_tool.board_error_to_string error)
  | (Board.Comment_not_found _ | Board.Already_exists _ | Board.Already_voted _) as error ->
    Source_unavailable (Board_tool.board_error_to_string error)

let capture_board ~config ~authority ~on_board ~post_id =
  let* () = require_workspace config in
  let* () = Board_dispatch.require_persisted_sources_readable () |> Result.map_error board_error in
  let* post, comments = Board_dispatch.get_post_and_comments_unchecked ~post_id
    |> Result.map_error board_error in
  let* () = require_visible authority post in
  on_board post_id post comments;
  Ok (`Assoc ["source", `String "board"; "post", Board.post_to_yojson post;
    "comments", `List (List.map Board.comment_to_yojson comments)])

(* A Task's primary row is the domain commit, unlike bounded run observations
   or acknowledged outbox rows. Keep its actual state and provenance; do not
   synthesize an approval verdict or pretend this is complete event history. *)
let capture_task ~(backlog : Masc_domain.backlog) ~task_id =
  match List.filter (fun (task : Masc_domain.task) -> task.id = task_id) backlog.tasks with
  | [] -> Error (Source_unavailable
      "referenced Task was not found in the primary backlog; no approval history or deletion is inferred")
  | [task] -> Ok (`Assoc ["source", `String "task";
      "backlog_version", `Int backlog.version;
      "backlog_last_updated", `String backlog.last_updated;
      "task", Masc_domain.task_to_yojson task])
  | _ -> Error (Storage_failed "primary backlog contains duplicate referenced Task identities")

(* Captured once before the request commit; never capture on verifier read. *)
let capture_sources ~config ~authority ~on_board ~references =
  let observe source_reference read =
    protect read |> Result.map_error (fun cause -> { source_reference; cause }) in
  let references = List.sort_uniq String.compare references in
  (* No caller holds the backlog lease. One read is one commit, so the Task
     references of one capture cannot mix revisions. *)
  let* primary = observe None (fun () ->
    if List.exists (fun reference -> match Store.collaboration_reference reference with
      | Some (Store.Task_source, _) -> true
      | Some (Store.Board_source, _) | None -> false) references
    then Workspace.read_backlog_r config
      |> Result.map Option.some
      |> Result.map_error (fun detail -> Storage_failed detail)
    else Ok None) in
  let capture_one reference () =
    let* source = match Store.collaboration_reference reference with
      | Some (Store.Board_source, post_id) -> capture_board ~config ~authority ~on_board ~post_id
      | Some (Store.Task_source, task_id) ->
        (match primary with
         | Some backlog -> capture_task ~backlog ~task_id
         | None -> Error (Storage_failed "Task reference has no primary capture observation"))
      | None -> Error (Invalid_request "expected board:<post-id> or task:<task-id>") in
    (* A Board post may hold bytes that are not UTF-8. The stores repair text
       when they write or read it, so the digest is taken over the text that is
       left after that. A digest of the other bytes would fit no stored copy,
       and the record that holds the item could not be read. *)
    let content = Safe_ops.sanitize_text_utf8 (Yojson.Safe.to_string source) in
    let sha256 = Agent_core_sha256.digest_string content in
    Ok (Store.Evidence_collaboration {reference; content; sha256}) in
  let rec collect items = function
    | [] -> Ok (List.rev items)
    | reference :: rest ->
      let* item = observe (Some reference) (capture_one reference) in
      collect (item :: items) rest in
  collect [] references

let capture ~config ~authority ~references =
  capture_sources ~config ~authority ~on_board:(fun _ _ _ -> ()) ~references

let board_image_reference reference =
  match String.split_on_char ':' reference with
  | [ "board-image"; post_id; attachment_id ] ->
    (match Board.Post_id.of_string post_id, Attachment_store.parse_id attachment_id with
     | Ok _, Ok digest -> Some (post_id, attachment_id, digest)
     | Error _, (Ok _ | Error _) | Ok _, Error _ -> None)
  | _ -> None

let goal_image_format bytes =
  match Keeper_raster_payload.detect bytes with
  | Some Attachment_store.Image_png -> Store.binary_format_of_string "png"
  | Some Image_jpeg -> Store.binary_format_of_string "jpeg"
  | Some (Image_webp | Image_gif | Document _ | Text _ | Audio_mpeg | Audio_wav
         | Audio_ogg | Audio_midi | Audio_mp4 | Audio_webm | Video_mp4
         | Video_webm | Video_quicktime)
  | None -> None

let goal_image_media_type ~format data =
  match goal_image_format data with
  | Some actual when actual = format -> Store.image_media_type_of_binary_format actual
  | Some _ | None -> None

let max_goal_images = 10

let capture_goal ~config ~request_id ~references =
  let images, sources = List.sort_uniq String.compare references
    |> List.partition_map (fun reference ->
      match board_image_reference reference with
      | Some locator -> Either.Left (reference, locator)
      | None -> Either.Right reference) in
  let observe reference read =
    protect read |> Result.map_error (fun cause -> { source_reference = reference; cause }) in
  let* () = observe None (fun () ->
    if List.length images <= max_goal_images then Ok ()
    else Error (Invalid_request (Printf.sprintf
      "a Goal proof accepts at most %d Board images" max_goal_images))) in
  let attached = Hashtbl.create (List.length images) in
  let on_board post_id (post : Board.post) comments =
    let public_comment_attachments (comment : Board.comment) =
      match comment.audience with
      | Some (Board.Targets _ | Board.Thread_participants) -> []
      | None | Some (Board.Broadcast | Board.Discoverable) -> comment.attachment_ids in
    Hashtbl.replace attached post_id
      (post.attachment_ids @ List.concat_map public_comment_attachments comments) in
  let* items = capture_sources ~config ~authority:Goal_workspace ~on_board ~references:sources in
  let base_path = config.Workspace.base_path in
  let store = Attachment_store.create ~base_path in
  let read reference (post_id, attachment_id, sha256) =
    let* attached_ids = Option.to_result (Hashtbl.find_opt attached post_id)
        ~none:(Invalid_request "submit the matching board: reference with its image") in
    let* () = if List.mem attachment_id attached_ids then Ok ()
      else Error (Access_denied "image is outside the submitted Board source") in
    let storage result =
      Result.map_error (fun _ -> Storage_failed "could not read the Board image") result in
    let* meta = Attachment_store.get_meta_by_sha256 store ~sha256 |> storage in
    let* meta = Option.to_result meta ~none:(Source_unavailable "Board image is missing") in
    let* readable = Attachment_store.readable_by store ~readers:[] meta |> storage in
    let* () = if readable && meta.retention = Attachment_store.Durable then Ok ()
      else Error (Access_denied "Goal proofs require a durable Board attachment") in
    let* () = if meta.bytes > 0 && meta.bytes <= Tool_shard_limits.verification_evidence_max_bytes
      then Ok () else Error (Invalid_request "Board image exceeds the evidence byte limit") in
    let* data = Attachment_store.get_bytes_by_sha256 store ~sha256 |> storage in
    let* data = Option.to_result data ~none:(Source_unavailable "Board image is missing") in
    let bytes = String.length data in
    let* () = if bytes = meta.bytes then Ok ()
      else Error (Storage_failed "Board image byte count differs from the attachment record") in
    let* format = Option.to_result (goal_image_format data)
        ~none:(Invalid_request "Goal proof images require complete PNG or JPEG originals") in
    Ok (reference, data, bytes, sha256, format) in
  let rec read_all captured = function
    | [] -> Ok (List.rev captured)
    | (reference, locator) :: rest ->
      let* image = observe (Some reference) (fun () -> read reference locator) in
      read_all (image :: captured) rest in
  let* captured = read_all [] images in
  let rec persist index acc = function
    | [] -> Ok (List.rev acc)
    | (reference, data, bytes, sha256, format) :: rest ->
      let* path = observe (Some reference) (fun () ->
        Store.persist_binary_body ~base_path ~request_id ~index data
        |> Option.to_result ~none:(Storage_failed "could not file the Goal image body")) in
      let item = Store.Evidence_artifact_binary
          { reference; bytes; sha256; format; body = Some path } in
      persist (index + 1) (item :: acc) rest in
  match persist 0 [] captured with
  | Ok images -> Ok (items @ images)
  | Error failure ->
    (match Store.delete_filed_bodies ~base_path ~request_id with
     | Ok () -> Error failure
     | Error cleanup ->
       let _, detail = error_fields failure.cause in
       let cause = Storage_failed (Printf.sprintf
           "%s (could not remove the incomplete image selection: %s)" detail cleanup) in
       Error { failure with cause })

let submitted_source ~submitted_evidence reference =
  let contents = List.filter_map (function
    | Store.Evidence_collaboration item when item.reference = reference -> Some item.content
    | Store.Evidence_invalid_reference | Store.Evidence_note _ | Store.Evidence_artifact _
    | Store.Evidence_artifact_body _ | Store.Evidence_check _
    | Store.Evidence_artifact_unreadable _ | Store.Evidence_artifact_binary _
    | Evidence_collaboration _ -> None) submitted_evidence in
  match contents with
  (* The decoder that read the item from its record checked the digest. *)
  | [content] -> Ok (Yojson.Safe.from_string content)
  | [] -> Error (Access_denied "source was not captured in this verification submission")
  | _ -> Error (Storage_failed "duplicate submitted collaboration identity")

(* A submitted comment is the object [Board.comment_to_yojson] wrote, so its
   id is the ["id"] string. *)
let submitted_comment_id : Yojson.Safe.t -> string option = function
  | `Assoc fields ->
    (match List.assoc_opt "id" fields with
     | Some (`String id) -> Some id
     | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
     | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let read_board ~submitted_evidence ~args = protect (fun () ->
  let* post_id = required_id args "post_id" in
  (* The page a cursor continues was selected by the comment arguments the
     cursor carries. A caller may drop those arguments or repeat a selection
     of the same page ([Comment_page.same_page]). A different selection beside
     the cursor names another page: it is refused here, not reported as a
     changed source. A cursor that carries none is continued by the call's own
     arguments. *)
  let* request, select =
    let request arguments = Board.Comment_page.request_of_args arguments
      |> Result.map_error (fun error ->
        Invalid_request (Board.Comment_page.request_error_to_string error)) in
    let* cursor = cursor_of args in
    let* carried = match cursor with
      | None -> Ok None
      | Some cursor ->
        let* _digest, _offset, carried = cursor_parts cursor in
        Ok carried in
    (match carried with
     | None ->
       let* request = request args in
       Ok (request, comment_arguments args)
     | Some select ->
       let* selected = request select in
       (match comment_arguments args with
        | `Assoc [] -> Ok (selected, select)
        | repeated ->
          let* repeated = request repeated in
          if Board.Comment_page.same_page repeated selected then Ok (selected, select)
          else Error (Invalid_request
            "the cursor continues the comment page it names: drop the comment arguments or repeat the ones it carries"))) in
  let* source = submitted_source ~submitted_evidence ("board:" ^ post_id) in
  match source with
  | `Assoc ["source", `String "board"; "post", post; "comments", `List comments] ->
      let* () = match Board.post_of_yojson post with
        | Some decoded when Board.Post_id.to_string decoded.id = post_id -> Ok ()
        | _ -> Error (Storage_failed "submitted Board identity does not match reference") in
      (match Board.Comment_page.select ~comment_id_of:submitted_comment_id request comments with
       | Board.Comment_page.Offset_out_of_range { requested; total } ->
         Error (Invalid_request (Printf.sprintf
           "comment_offset %d names no comment: the submitted thread has %d" requested total))
       | Board.Comment_page.Comment_not_found { anchor; comment_id; total } ->
         Error (Invalid_request (Printf.sprintf
           "%s %s names no comment: the submitted thread has %d"
           (Board.Comment_page.anchor_name anchor)
           (Board.Comment_id.to_string comment_id) total))
       | Board.Comment_page.Page page ->
         page_source ~args ~select:(Some select) (`Assoc ["source", `String "board"; "post", post;
           "comments", `List page.Board.Comment_page.items;
           "pagination", Board.Comment_page.Position.(to_yojson (of_page page))]))
  | _ -> Error (Storage_failed "invalid submitted Board snapshot"))

let read_task ~submitted_evidence ~args = protect (fun () ->
  let* task_id = match args with
    | `Assoc fields ->
      (match List.assoc_opt "task_ids" fields with
       | Some (`List [`String id]) when id <> "" && String.trim id = id -> Ok id
       | Some _ | None -> Error (Invalid_request "task_ids must name exactly one Task source"))
    | _ -> Error (Invalid_request "task_ids must name exactly one Task source") in
  let* source = submitted_source ~submitted_evidence ("task:" ^ task_id) in
  let* () = match source with
    | `Assoc ["source", `String "task"; "backlog_version", `Int version;
        "backlog_last_updated", `String _; "task", task_json] when version > 0 ->
      (match Masc_domain.task_of_yojson task_json with
       | Ok task when task.id = task_id -> Ok ()
       | Ok _ | Error _ -> Error (Storage_failed "submitted Task identity does not match reference"))
    | _ -> Error (Storage_failed "invalid submitted Task snapshot") in
  page_source ~args ~select:None source)
