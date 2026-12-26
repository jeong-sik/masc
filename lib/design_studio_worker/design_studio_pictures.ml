module Address = Design_studio_address
module Bytes = Design_studio_bytes
module Kit = Design_studio_kit
module Reply = Design_studio_reply
module Tools = Design_studio_tools
module Words = Design_studio_words

open Result.Syntax

let wrong why = Error (Reply.Wrong why)

let is_a_link = function
  | Unix.Unix_error (error, _, _) -> error = Unix.ELOOP
  | _ -> false

(* What the host says of it names folders of this machine. That is for the log. *)
let unread named (error : Fs_compat.owned_regular_file_read_error) =
  prerr_endline (Printf.sprintf "Design Studio cannot read the picture %s: %s" named
                   (Fs_compat.owned_regular_file_read_error_to_string error));
  let not_plain = Reply.Wrong (named ^ " is a link or something else that is not a plain file. Send the file itself.") in
  match error.failure with
  | Path_is_not_regular_file _ -> not_plain
  | Owned_file_operation_failed { cause; _ } when is_a_link cause -> not_plain
  | Owned_file_operation_failed _ | Ownership_boundary_rejected _ | Filesystem_identity_changed _
  | Owned_path_owner_mismatch _ | Owned_path_writable_by_others _ ->
    Down (Printf.sprintf "%s cannot be read now. Send the same call again, or a copy of the file under another name. If \
                          neither helps, tell the operator: the log says why." named)

let picture (kit : Kit.t) root { Tools.called; file } =
  let named = Address.quoted file in
  let* path = Result.map_error (fun (_ : string) ->
      Reply.Wrong (named ^ " is not the path of a file in the shared folder. Write it from that folder on, such as \
                            stamp.png or deep/stamp.png."))
      (Fs_compat.owned_relative_path (String.split_on_char '/' file)) in
  match Fs_compat.load_single_link_regular_file_beneath ~root path with
  | Error error -> Error (unread named error)
  | Ok None -> wrong (Printf.sprintf "There is no %s in the shared folder." named)
  | Ok (Some { content; snapshot = _ }) ->
    (match Image_format.of_bytes content with
     | None -> wrong (named ^ " is not a PNG, JPEG, GIF or WebP picture. An SVG goes into the page itself.")
     | Some format ->
       let+ bytes = Kit.down (Bytes.put kit.kept content) in
       { Words.called; media = Image_format.wire_mime format; bytes })

let given (kit : Kit.t) = function
  | None -> Ok None
  | Some files ->
    (match kit.folder with
     | None -> wrong "This installation has no shared folder for pictures. The operator names one with --folder."
     | Some root -> Result.map Option.some (Masc_result_list.map (picture kit root) files))
