open Result.Syntax

(* Binary transfers are buffered in memory before browser effects. This is a
   resource bound per file, not a Keeper runtime budget. One extra byte proves
   whether a file fits; no successful upload contains a truncated prefix. *)
let max_file_bytes = Browser_lane.Upload_lease.max_file_bytes

(* A pathname may refer to a different file on the next open. Request
   the entire bounded prefix from the descriptor admitted by Read. *)
let backend_read ~turn_sandbox_factory ~config ~meta ~host_path ~max_bytes =
  Keeper_sandbox_read_backend.read_raw_prefix ?turn_sandbox_factory ~config ~meta
    ~host_path ~max_bytes
    ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ()) ()
  |> Result.map_error Keeper_sandbox_read_backend.read_error_to_string

type staging_error =
  | Path_refused of Keeper_alerting_path.path_refusal
  | File_too_large of string
  | Staging_failed of string

type read_error = Read_failed of string | Oversized_file of string

let with_staged_paths ?read_file ?turn_sandbox_factory ~config ~meta ~paths f =
  let read_file = match read_file with
    | Some reader -> reader
    | None -> backend_read ~turn_sandbox_factory ~config ~meta in
  let rec resolve acc = function
    | [] -> Ok (List.rev acc)
    | raw_path :: rest ->
      (match Keeper_tool_shared_runtime.resolve_keeper_read_path ~config ~meta ~raw_path with
       | Error refusal -> Error (Path_refused refusal)
       | Ok path -> resolve ((raw_path, path) :: acc) rest) in
  let* resolved = resolve [] paths in
  let files = List.map (fun (raw_path,host_path) ->
    Filename.basename host_path, (fun () ->
      let* bytes =
        read_file ~host_path ~max_bytes:(max_file_bytes + 1)
        |> Result.map_error (fun message -> Read_failed message)
      in
      if String.length bytes > max_file_bytes then
        Error (Oversized_file (Printf.sprintf "upload file exceeds %d bytes: %s" max_file_bytes raw_path))
      else Ok bytes)) resolved in
  Browser_lane.Upload_lease.with_staged_files ~files f
  |> Result.map_error (function
    | Browser_lane.Upload_lease.Read_failed (Oversized_file message) -> File_too_large message
    | Browser_lane.Upload_lease.Read_failed (Read_failed message)
    | Browser_lane.Upload_lease.Snapshot_failed message -> Staging_failed message)
