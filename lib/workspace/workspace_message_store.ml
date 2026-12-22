open Workspace_utils
open Result.Syntax

type decode_error = Malformed of string | Incompatible of string

let unique_fields fields =
  let seen = Hashtbl.create (List.length fields) in
  List.for_all (fun (key, _) ->
    if Hashtbl.mem seen key then false
    else (Hashtbl.add seen key (); true)) fields

let decode ~context raw =
  match Safe_ops.parse_json_off_fiber_with_repair_count ~context raw with
  | Error detail -> Error (Malformed detail)
  | Ok (_, repaired) when repaired <> 0 -> Error (Malformed "invalid UTF-8")
  | Ok (`Assoc fields, _) when not (unique_fields fields) ->
      Error (Incompatible "duplicate message field")
  | Ok (json, _) ->
      Masc_domain.message_of_yojson json |> Result.map_error (fun detail -> Incompatible detail)

let read config path =
  match config.backend, key_of_path config path with
  | Memory _, Some key -> backend_get config ~key |> Result.map_error Backend_types.show_error
  | (FileSystem _, _) | (Memory _, None) ->
      (* A directory listing already supplied the exact leaf. Re-encoding it
         as a colon-separated backend key could select another file. *)
      match Fs_compat.load_file_opt path with
      | Some _ as raw -> Ok raw
      | None ->
          (match Workspace_document_presence.local_presence path with
           | Absent -> Ok None
           | Present -> Error "message entry is present but unreadable"
           | Unavailable detail -> Error detail)
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn -> Error (Printexc.to_string exn)

let outbox_dirname = "message-mention-outbox"
let outbox_dir config = Filename.concat (masc_dir config) outbox_dirname
let suffix = ".json"
let filename request_id = request_id ^ suffix
let file config request_id = Filename.concat (outbox_dir config) (filename request_id)

type rejection =
  | Malformed_filename
  | Malformed_json
  | Invalid_current_schema
  | Request_identity_mismatch

type entry = (Masc_domain.message, rejection * string) result

let entry name raw : entry =
  match Workspace_request_id.of_string (Filename.chop_suffix name suffix) with
  | Error _ -> Error (Malformed_filename, "filename is not a current request id")
  | Ok id ->
      let expected = Workspace_request_id.to_string id in
      match decode ~context:"workspace mention outbox" raw with
      | Error (Malformed detail) -> Error (Malformed_json, detail)
      | Error (Incompatible detail) -> Error (Invalid_current_schema, detail)
      | Ok message when not (String.equal message.request_id expected) ->
          Error (Request_identity_mismatch,
            Printf.sprintf "filename_request_id=%s payload_request_id=%s" expected message.request_id)
      | Ok message when message.seq <= 0 ->
          Error (Invalid_current_schema, "a message sequence must be positive")
      | Ok message -> Ok message

let fold_outbox config ~init ~f =
  let dir = outbox_dir config in
  let* names = list_dir_result config dir in
  let rec loop acc = function
    | [] -> Ok acc
    | name :: rest when not (Filename.check_suffix name suffix) -> loop acc rest
    | name :: rest ->
        Eio_guard.fair_yield ();
        let path = Filename.concat dir name in
        match read config path with
        | Error detail ->
            Error (Printf.sprintf "workspace mention outbox read failed file=%s: %s" name detail)
        | Ok None ->
            Error (Printf.sprintf "workspace mention outbox entry disappeared: %s" name)
        | Ok (Some raw) ->
            let* next = f acc ~name ~raw (entry name raw) in
            loop next rest
  in
  loop init names

let reserved_sequence config =
  fold_outbox config ~init:0 ~f:(fun highest ~name:_ ~raw:_ -> function
    | Ok message -> Ok (max highest message.seq)
    | Error _ -> Ok highest)
