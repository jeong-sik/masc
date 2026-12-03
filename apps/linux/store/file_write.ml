let folder_perm = 0o700
let temporary_suffix = ".tmp"

(* The group's and the others' bits: none may be set on the folder. *)
let shared_bits = 0o077

(* mkdirs leaves a folder that is already there as it is, so its mode is
   looked at here. Refused, not changed: the folder is the user's. *)
let refuse_shared folder =
  let perm = (Eio.Path.stat ~follow:true folder).perm in
  if perm land shared_bits = 0 then Ok ()
  else Error (Printf.sprintf "%s is open to other users (mode %o); make it 0700" (snd folder) perm)

let unlink_if_present path =
  match Unix.unlink path with
  | () -> ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()

(* Each writer owns its temporary even if another app instance saves at
   the same time. Only a complete, synced write can reach the final name. *)
let write_and_replace ~perm folder name contents =
  let directory = Eio.Path.native_exn folder in
  Eio_unix.run_in_systhread ~label:"replace private file" (fun () ->
      let final = Filename.concat directory name in
      unlink_if_present (final ^ temporary_suffix);
      let temporary, channel =
        Filename.open_temp_file ~temp_dir:directory ~perms:perm (name ^ ".") temporary_suffix
      in
      Fun.protect
        ~finally:(fun () ->
          close_out_noerr channel;
          unlink_if_present temporary)
        (fun () ->
          output_string channel contents;
          flush channel;
          Unix.fsync (Unix.descr_of_out_channel channel);
          close_out channel;
          Unix.rename temporary final;
          let fd = Unix.openfile directory [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
          Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd)))

let replace ~perm folder name contents =
  match
    Eio.Path.mkdirs ~exists_ok:true ~perm:folder_perm folder;
    refuse_shared folder
  with
  | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
  | Error _ as refused -> refused
  | Ok () -> (
    match write_and_replace ~perm folder name contents with
    | () -> Ok ()
    | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
    | exception Sys_error detail -> Error detail
    | exception Unix.Unix_error (error, call, _) -> Error (Printf.sprintf "%s: %s" call (Unix.error_message error)))
