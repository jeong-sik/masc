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

let write_synced ~perm path contents =
  Eio.Path.with_open_out ~create:(`Exclusive perm) path (fun file ->
      Eio.Flow.copy_string contents file;
      Eio.File.sync file)

(* The rename lasts once the folder itself is synced. Eio opens a folder
   only as a directory, which it cannot sync, so this is Unix's fsync, run
   off the Eio domain's own thread as a blocking call. *)
let sync_folder folder =
  let path = Eio.Path.native_exn folder in
  Eio_unix.run_in_systhread ~label:"sync folder" (fun () ->
      let fd = Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 in
      Fun.protect ~finally:(fun () -> Unix.close fd) (fun () -> Unix.fsync fd))

let replace ~perm folder name contents =
  let temporary = Eio.Path.(folder / (name ^ temporary_suffix)) in
  match
    Eio.Path.mkdirs ~exists_ok:true ~perm:folder_perm folder;
    refuse_shared folder
  with
  | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
  | Error _ as refused -> refused
  | Ok () -> (
    match
      (match Eio.Path.unlink temporary with
       | () -> ()
       | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> ());
      write_synced ~perm temporary contents;
      Eio.Path.rename temporary Eio.Path.(folder / name);
      sync_folder folder
    with
    | () -> Ok ()
    | exception (Eio.Io _ as error) -> Error (Printexc.to_string error)
    | exception Unix.Unix_error (error, call, _) -> Error (Printf.sprintf "%s: %s" call (Unix.error_message error)))
