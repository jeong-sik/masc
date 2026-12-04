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

let credential_path_exists file =
  try
    let _stat = run_blocking_io (fun () -> Unix.lstat file) in
    Ok true
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | Unix.Unix_error (error, operation, argument) ->
    Error (System (System_error.IoError
      (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))))
  | Sys_error detail -> Error (System (System_error.IoError detail))
  | Eio.Io _ as exn -> Error (System (System_error.IoError (Printexc.to_string exn)))
;;

type file_stat_stamp = {
  dev : int;
  ino : int;
  size : int;
  mtime : float;
  ctime : float;
  perm : int;
  uid : int;
  gid : int;
}

let equal_file_stat_stamp (a : file_stat_stamp) (b : file_stat_stamp) =
  Int.equal a.dev b.dev
  && Int.equal a.ino b.ino
  && Int.equal a.size b.size
  && Float.equal a.mtime b.mtime
  && Float.equal a.ctime b.ctime
  && Int.equal a.perm b.perm
  && Int.equal a.uid b.uid
  && Int.equal a.gid b.gid
;;

let file_stat_stamp_of_stats (st : Unix.stats) =
  if st.Unix.st_kind <> Unix.S_REG then None
  else
    Some
      { dev = st.st_dev
      ; ino = st.st_ino
      ; size = st.st_size
      ; mtime = st.st_mtime
      ; ctime = st.st_ctime
      ; perm = st.st_perm
      ; uid = st.st_uid
      ; gid = st.st_gid
      }
;;

let stat_regular_file_opt path =
  try file_stat_stamp_of_stats (Unix.stat path) with
  | Unix.Unix_error _ | Sys_error _ -> None
;;

(* Files modified within 50ms of the current clock — or carrying a future
   timestamp — bypass the stat-verified cache so coarse-mtime filesystems,
   clock skew, and tight write-then-read sequences always re-read
   authoritatively from disk. *)
let stat_stamp_is_settled ~now (stamp : file_stat_stamp) =
  now -. stamp.ctime >= 0.05 && now -. stamp.mtime >= 0.05
;;

let auth_file_cache_mu = Stdlib.Mutex.create ()
let auth_config_cache : (string, file_stat_stamp * auth_config) Hashtbl.t = Hashtbl.create 8
let auth_config_cache_max = 64

let replace_bounded_cache ~max_entries tbl key value =
  if Hashtbl.length tbl >= max_entries && not (Hashtbl.mem tbl key) then
    Hashtbl.clear tbl;
  Hashtbl.replace tbl key value
;;

let with_auth_file_cache_lock f =
  Stdlib.Mutex.protect auth_file_cache_mu f
;;

let clear_auth_file_caches_for_path path =
  with_auth_file_cache_lock (fun () -> Hashtbl.remove auth_config_cache path)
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

(** Ensure the auth directory exists *)
let ensure_auth_dirs config = Fs_compat.mkdir_p (auth_dir config)

let save_private_text_file path content =
  match Fs_compat.save_file_atomic_strict path content with
  | Ok () -> chmod path 0o600
  | Error reason -> raise (Sys_error reason)
;;

(* ============================================ *)
(* Auth config management                       *)
(* ============================================ *)

let persist_auth_config config (auth_cfg : auth_config) =
  ensure_auth_dirs config;
  let file = auth_config_file config in
  let json = auth_config_to_yojson auth_cfg in
  save_private_text_file file (Yojson.Safe.pretty_to_string json);
  clear_auth_file_caches_for_path file
;;

exception Auth_config_error of {
  file : string;
  reason : string;
}

let () =
  Printexc.register_printer (function
    | Auth_config_error _ -> Some "Auth.Auth_config_error"
    | _ -> None)

let raise_auth_config_error ~file reason =
  Log.Auth.error "auth configuration rejected file=%s reason=%s" file reason;
  raise (Auth_config_error { file; reason })
;;

let load_auth_config_uncached config : auth_config =
  let file = auth_config_file config in
  match credential_path_exists file with
  | Error error -> raise_auth_config_error ~file (masc_error_to_string error)
  | Ok false -> default_auth_config
  | Ok true ->
    (match read_regular_auth_file file with
     | Error error -> raise_auth_config_error ~file (masc_error_to_string error)
     | Ok content ->
       (try
          let json = Yojson.Safe.from_string content in
          match auth_config_of_yojson json with
          | Ok parsed -> parsed
          | Error msg -> raise_auth_config_error ~file msg
        with
        | Yojson.Json_error msg -> raise_auth_config_error ~file msg))
;;

(* Authenticated requests use this configuration.
   Metadata checks run on system threads through the shared Auth reader,
   allowing other fibers to proceed while the filesystem answers. *)
(** Load auth config. Only an absent path selects the secure default;
    occupied unreadable/nonregular paths refuse before any open or mutation. *)
let load_auth_config config : auth_config =
  let file = auth_config_file config in
  let now = Time_compat.now () in
  let cached_opt =
    match stat_regular_file_opt file with
    | Some stamp when stat_stamp_is_settled ~now stamp ->
      (match with_auth_file_cache_lock (fun () -> Hashtbl.find_opt auth_config_cache file) with
       | Some (cached_stamp, parsed) when equal_file_stat_stamp cached_stamp stamp ->
         Some parsed
       | Some _ | None -> None)
    | Some _ | None -> None
  in
  match cached_opt with
  | Some parsed -> parsed
  | None ->
    match credential_path_exists file with
    | Error error -> raise_auth_config_error ~file (masc_error_to_string error)
    | Ok false -> default_auth_config
    | Ok true ->
      let now_before = Time_compat.now () in
      let before_stamp = stat_regular_file_opt file in
      (match read_regular_auth_file file with
       | Error error -> raise_auth_config_error ~file (masc_error_to_string error)
       | Ok content ->
         (try
            let json = Yojson.Safe.from_string content in
            match auth_config_of_yojson json with
            | Ok parsed ->
              (match before_stamp, stat_regular_file_opt file with
               | Some s1, Some s2
                 when stat_stamp_is_settled ~now:now_before s1
                      && equal_file_stat_stamp s1 s2
                      && stat_stamp_is_settled ~now:(Time_compat.now ()) s2 ->
                 with_auth_file_cache_lock (fun () ->
                   replace_bounded_cache ~max_entries:auth_config_cache_max
                     auth_config_cache file (s2, parsed))
               | _ -> ());
              parsed
            | Error msg -> raise_auth_config_error ~file msg
          with
          | Yojson.Json_error msg -> raise_auth_config_error ~file msg))
;;

(** Save auth config *)
let save_auth_config config (auth_cfg : auth_config) =
  let file = auth_config_file config in
  match auth_config_of_yojson (auth_config_to_yojson auth_cfg) with
  | Ok _ -> persist_auth_config config auth_cfg
  | Error reason -> raise_auth_config_error ~file reason
;;
