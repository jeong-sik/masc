(** MASC Authentication & Authorization Module *)

open Masc_domain

(* ============================================ *)
(* Crypto utilities                             *)
(* ============================================ *)

(** Generated bearer-token shape authority. *)
let generated_token_bytes = 32

(** Generate a cryptographically random token (hex string). *)
let generate_token () =
  Random_id.hex ~bytes:generated_token_bytes
;;

let is_generated_token_shape raw =
  String.length raw = 2 * generated_token_bytes
  && String.for_all
       (function
         | '0' .. '9' | 'a' .. 'f' -> true
         | _ -> false)
       raw
;;

(** SHA256 hash of a string, fed in slices by Agent_core_sha256 *)
let sha256_hash input = Agent_core_sha256.(digest_string input |> to_hex)

(* ============================================ *)
(* Auth directory management                    *)
(* ============================================ *)

let auth_dir config = Common.auth_dir_from_base_path ~base_path:config
let auth_config_file config = Filename.concat (auth_dir config) "config.json"

let run_blocking_io f = Eio_guard.run_in_systhread ~label:"auth-credential-io" f
let chmod path perm = run_blocking_io (fun () -> Unix.chmod path perm)

(* Reads of config.json. Expected I/O errors become typed results; Eio
   cancellation propagates. *)
let credential_read_result f =
  try Ok (f ()) with
  | Sys_error detail -> Error (System (System_error.IoError detail))
  | Unix.Unix_error (error, operation, argument) ->
    Error (System (System_error.IoError
      (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))))
  | Eio.Io _ as exn -> Error (System (System_error.IoError (Printexc.to_string exn)))
;;

let read_regular_auth_file_with_open ~open_file path =
  let open Result.Syntax in
  let* result = credential_read_result (fun () -> run_blocking_io (fun () ->
    (* Following a regular-file symlink remains supported. Nonblocking open
       prevents a replacement FIFO from waiting for a writer before fstat. *)
    let fd = open_file path [Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
    match Unix.fstat fd with
    | before when before.Unix.st_kind <> Unix.S_REG ->
        Unix.close fd;
        Error (System (System_error.ValidationError
          (Printf.sprintf "auth path is not a regular file: %s" path)))
    | before ->
      (* Inspect the raw descriptor before transferring ownership to a
         channel: Linux rejects directory descriptors during that transfer. *)
      let channel =
        match Unix.in_channel_of_descr fd with
        | channel -> channel
        | exception exn -> Unix.close fd; raise exn in
      Fun.protect ~finally:(fun () -> close_in_noerr channel) (fun () ->
        let content = In_channel.input_all channel in
        let after = Unix.fstat fd in
        let named = Unix.stat path in
        if before.Unix.st_size <> after.Unix.st_size
           || before.Unix.st_mtime <> after.Unix.st_mtime
           || before.Unix.st_ctime <> after.Unix.st_ctime
           || after.Unix.st_dev <> named.Unix.st_dev
           || after.Unix.st_ino <> named.Unix.st_ino then
          Error (System (System_error.IoError
            (Printf.sprintf "auth path changed during verified read: %s" path)))
        else Ok content)
    | exception exn -> Unix.close fd; raise exn)) in
  result
;;

let read_regular_auth_file path =
  read_regular_auth_file_with_open ~open_file:Unix.openfile path
;;

let save_private_text_file path content =
  match Fs_compat.save_file_atomic_strict path content with
  | Ok () -> chmod path 0o600
  | Error reason -> raise (Sys_error reason)
;;
