(** Image blocks and host-saved images from ACP output. *)

open Result.Syntax

type media_output =
  { mime_type : string
  ; data_bytes : string
  ; message_id : string option
  ; tool_call_id : string option
  }

let sniff_image_mime_opt (bytes : string) : string option =
  let len = String.length bytes in
  if len >= 8
     && bytes.[0] = '\x89' && bytes.[1] = 'P' && bytes.[2] = 'N' && bytes.[3] = 'G'
     && bytes.[4] = '\r' && bytes.[5] = '\n' && bytes.[6] = '\x1a' && bytes.[7] = '\n'
  then Some "image/png"
  else if len >= 3 && bytes.[0] = '\xff' && bytes.[1] = '\xd8' && bytes.[2] = '\xff'
  then Some "image/jpeg"
  else if len >= 12
          && String.sub bytes 0 4 = "RIFF"
          && String.sub bytes 8 4 = "WEBP"
  then Some "image/webp"
  else if len >= 6
          && (String.sub bytes 0 6 = "GIF87a" || String.sub bytes 0 6 = "GIF89a")
  then Some "image/gif"
  else None
;;

let decode_image_payload ~declared_mime raw_data : (string * string) option =
  let trimmed = String.trim raw_data in
  if trimmed = "" then None
  else (
    let data_uri_mime, b64 =
      if String.starts_with ~prefix:"data:" trimmed
      then (
        match String.index_opt trimmed ',' with
        | Some comma ->
          let header = String.sub trimmed 5 (comma - 5) in
          let mime =
            match String.index_opt header ';' with
            | Some semi -> String.trim (String.sub header 0 semi)
            | None -> String.trim header
          in
          let payload =
            String.sub trimmed (comma + 1) (String.length trimmed - comma - 1)
          in
          (if mime = "" then None else Some mime), payload
        | None -> None, trimmed)
      else None, trimmed
    in
    let compact =
      let buf = Buffer.create (String.length b64) in
      String.iter
        (fun c ->
           match c with
           | ' ' | '\t' | '\n' | '\r' -> ()
           | _ -> Buffer.add_char buf c)
        b64;
      Buffer.contents buf
    in
    match Base64.decode compact with
    | Error (`Msg msg) ->
      Log.Runtime_agent.warn
        "acp: ignoring image chunk with invalid base64 payload: %s"
        msg;
      None
    | Ok data_bytes ->
      if String.length data_bytes = 0
      then None
      else (
        let mime_type =
          match sniff_image_mime_opt data_bytes, data_uri_mime, declared_mime with
          | Some sniffed, _, _ -> sniffed
          | None, Some m, _ -> m
          | None, None, Some m when String.trim m <> "" -> String.trim m
          | None, None, _ -> "image/png"
        in
        Some (mime_type, data_bytes)))
;;

let parse_acp_image_block ?message_id ?tool_call_id (block : Yojson.Safe.t) : media_output option =
  match Json_util.get_string block "type" with
  | Some "image" ->
    let declared_mime =
      match Json_util.get_string block "mimeType" with
      | Some _ as m -> m
      | None ->
        (match Json_util.get_string block "mime_type" with
         | Some _ as m -> m
         | None -> Json_util.get_string block "mediaType")
    in
    let raw_data =
      match Json_util.get_string block "data" with
      | Some _ as d -> d
      | None -> Json_util.get_string block "image"
    in
    Option.bind raw_data (fun raw ->
      Option.map
        (fun (mime_type, data_bytes) ->
           { mime_type; data_bytes; message_id; tool_call_id })
        (decode_image_payload ~declared_mime raw))
  | _ -> None
;;

let rec extract_acp_image_blocks ?message_id ?tool_call_id (json : Yojson.Safe.t) : media_output list =
  match parse_acp_image_block ?message_id ?tool_call_id json with
  | Some img -> [ img ]
  | None ->
    (match json with
     | `List items -> List.concat_map (extract_acp_image_blocks ?message_id ?tool_call_id) items
     | `Assoc fields ->
       (match List.assoc_opt "content" fields with
        | Some content -> extract_acp_image_blocks ?message_id ?tool_call_id content
        | None -> [])
     | _ -> [])
;;

let dedupe_media_outputs (items : media_output list) : media_output list =
  let seen = Hashtbl.create 4 in
  List.filter
    (fun (m : media_output) ->
       let key = m.mime_type, m.data_bytes in
       if Hashtbl.mem seen key then false
       else (
         Hashtbl.add seen key ();
         true))
    items
;;

(* Grok Build's [image_gen] saves its picture and answers only with the path:
   the completed tool_call_update's [rawOutput] is {type: "ImageGen"; path;
   filename; session_folder: "images"}, and no frame carries an image block
   (grok 1.0.92, 2026-11-30). *)
let host_saved_image_path raw_output =
  match Json_util.get_string raw_output "type", Json_util.get_string raw_output "path" with
  | Some "ImageGen", Some path when String.trim path <> "" -> Some path
  | (Some _ | None), (Some _ | None) -> None
;;

let host_saved_images_dir = "images"

(* The picture a host's image tool saved, read only when it is a regular file
   inside [<sessions_root>/<one folder>/<session_id>/images/], is no larger
   than the Keeper's image limit, and its bytes read as an image. Both the
   root and the path are resolved first, so a link that leads out of that
   folder is refused, and a path to any other kind of file yields nothing:
   [O_NONBLOCK] keeps the open of a FIFO from waiting for a writer, and the
   [fstat] check below then refuses it. *)
let read_host_saved_image ~sessions_root ~session_id ~tool_call_id path =
  let resolve p =
    try Ok (Unix.realpath p) with
    | Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "cannot resolve %s: %s" p (Unix.error_message err))
  in
  if Filename.is_relative path
  then Error (Printf.sprintf "the host gave a relative path %S" path)
  else (
    let* root = resolve sessions_root in
    let* real = resolve path in
    let images_dir = Filename.dirname real in
    let session_dir = Filename.dirname images_dir in
    let cwd_dir = Filename.dirname session_dir in
    if (not (String.equal (Filename.dirname cwd_dir) root))
       || (not (String.equal (Filename.basename images_dir) host_saved_images_dir))
       || not (String.equal (Filename.basename session_dir) session_id)
    then
      Error
        (Printf.sprintf
           "%s is not in session %s's %s folder under %s"
           real
           session_id
           host_saved_images_dir
           root)
    else (
      let max_bytes = Env_config_keeper.KeeperVision.max_image_bytes () in
      let too_large size =
        Error (Printf.sprintf "%s has %d bytes; the limit is %d" real size max_bytes)
      in
      let unix_error what (err, _, _) =
        Error (Printf.sprintf "cannot %s %s: %s" what real (Unix.error_message err))
      in
      let as_media data_bytes =
        match sniff_image_mime_opt data_bytes with
        | Some mime_type ->
          Ok
            { mime_type
            ; data_bytes
            ; message_id = None
            ; tool_call_id = (if tool_call_id = "" then None else Some tool_call_id)
            }
        | None -> Error (Printf.sprintf "%s does not read as an image" real)
      in
      (* Read at most [size + 1] bytes from the descriptor checked by [fstat],
         so a file that grows after the check is refused, not read whole. *)
      let read_checked fd size =
        let buf = Bytes.create (size + 1) in
        let rec fill off =
          if off > size
          then off
          else (
            match Unix.read fd buf off (size + 1 - off) with
            | 0 -> off
            | n -> fill (off + n))
        in
        match fill 0 with
        | exception Unix.Unix_error (err, fn, arg) -> unix_error "read" (err, fn, arg)
        | n when n <> size -> Error (Printf.sprintf "%s changed while it was read" real)
        | n -> as_media (Bytes.sub_string buf 0 n)
      in
      match Unix.openfile real [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
      | exception Unix.Unix_error (err, fn, arg) -> unix_error "open" (err, fn, arg)
      | fd ->
        Fun.protect
          ~finally:(fun () ->
            try Unix.close fd with
            | Unix.Unix_error _ -> ())
          (fun () ->
             (* [Unix] has no [O_NOFOLLOW]: the opened file must be the same
                regular file that [lstat] finds at the resolved path, so a link
                put there after [realpath] is refused. *)
             match Unix.fstat fd, Unix.lstat real with
             | exception Unix.Unix_error (err, fn, arg) -> unix_error "stat" (err, fn, arg)
             | ( { Unix.st_kind = Unix.S_REG; st_dev; st_ino; st_size; _ }
               , { Unix.st_kind = Unix.S_REG; st_dev = path_dev; st_ino = path_ino; _ } )
               when st_dev = path_dev && st_ino = path_ino ->
               if st_size > max_bytes then too_large st_size else read_checked fd st_size
             | ( { Unix.st_kind = Unix.S_REG | S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK; _ }
               , { Unix.st_kind = Unix.S_REG | S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK; _ } )
               -> Error (Printf.sprintf "%s is not one regular file" real))))
;;
