module Address = Design_studio_address
module Kit = Design_studio_kit
module Reply = Design_studio_reply

open Result.Syntax

(* The host opens plain files only. It says [EINVAL] of a link that lies there,
   and [ELOOP] of one that came just then. *)
let is_not_plain = function
  | Unix.Unix_error (error, _, _) -> error = Unix.EINVAL || error = Unix.ELOOP
  | _ -> false

(* What the host says of it names folders of this machine. That is for the log. *)
let unread named (error : Fs_compat.owned_regular_file_read_error) =
  prerr_endline (Printf.sprintf "Design Studio cannot read %s in the shared folder: %s" named
                   (Fs_compat.owned_regular_file_read_error_to_string error));
  let not_plain = Reply.Wrong (named ^ " is not a plain file, or a link leads to it. Send the file itself.") in
  match error.failure with
  | Path_is_not_regular_file _ -> not_plain
  | Owned_file_operation_failed { cause; _ } when is_not_plain cause -> not_plain
  | Owned_file_operation_failed _ | Ownership_boundary_rejected _ | Filesystem_identity_changed _
  | Owned_path_owner_mismatch _ | Owned_path_writable_by_others _ ->
    Down (Printf.sprintf "%s cannot be read now. Send the same call again, or a copy of the file under another name. If \
                          neither helps, tell the operator: the log says why." named)

let file (kit : Kit.t) path =
  let named = Address.quoted path in
  let wrong why = Reply.Wrong why in
  let* root = Option.to_result kit.folder
      ~none:(wrong "This installation has no shared folder. The operator names one with --folder.") in
  let* path = Result.map_error (fun (_ : string) ->
      wrong (named ^ " is not the path of a file in the shared folder. Write it from that folder on, such as \
                      stamp.png or deep/stamp.png."))
      (Fs_compat.owned_relative_path (String.split_on_char '/' path)) in
  match Fs_compat.load_single_link_regular_file_beneath ~root path with
  | Error error -> Error (unread named error)
  | Ok None -> Error (wrong (Printf.sprintf "There is no %s in the shared folder." named))
  | Ok (Some { content; snapshot = _ }) -> Ok content
