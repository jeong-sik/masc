let dirname = "check-harnesses"
let extension = ".tar"

let path ~config_root ~sha256 =
  Filename.concat
    (Filename.concat config_root dirname)
    (Agent_core_sha256.to_hex sha256 ^ extension)
;;

type put_error =
  | Empty
  | Write_failed of string

let put_error_to_string = function
  | Empty -> "check_harness_empty: a harness bundle has no bytes"
  | Write_failed detail -> "check_harness_unwritten: " ^ detail
;;

let put ~config_root bytes =
  if String.equal bytes ""
  then Error Empty
  else (
    let sha256 = Agent_core_sha256.digest_string bytes in
    let file = path ~config_root ~sha256 in
    match Fs_compat.mkdir_p (Filename.dirname file) with
    | exception (Unix.Unix_error _ as exn) -> Error (Write_failed (Printexc.to_string exn))
    | exception (Sys_error detail) -> Error (Write_failed detail)
    | () ->
      (match Fs_compat.save_file_atomic file bytes with
       | Ok () -> Ok sha256
       | Error detail -> Error (Write_failed detail)))
;;

type read_error =
  | Unreadable of string
  | Digest_mismatch of { actual : Agent_core_sha256.t }

let read_error_to_string = function
  | Unreadable detail -> detail
  | Digest_mismatch { actual } ->
    Printf.sprintf "the bundle's bytes hash to %s, not to its name"
      (Agent_core_sha256.to_hex actual)
;;

let read ~config_root ~sha256 =
  match Fs_compat.load_file_opt (path ~config_root ~sha256) with
  | exception (Sys_error detail) -> Error (Unreadable detail)
  | None -> Ok None
  | Some bytes ->
    let actual = Agent_core_sha256.digest_string bytes in
    if Agent_core_sha256.equal actual sha256
    then Ok (Some bytes)
    else Error (Digest_mismatch { actual })
;;
