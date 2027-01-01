open Result.Syntax
open Keeper_memory_os_current_types
module Snapshot_codec = Keeper_memory_os_snapshot_codec

type error = Unreadable of string | Undecodable of string

let parse path content =
  try
    Result.map_error
      (fun rejection ->
         Printf.sprintf
           "%s: current Memory OS snapshot rejected: %s"
           path
           (Snapshot_codec.snapshot_rejection_to_string rejection))
      (Snapshot_codec.of_json (Yojson.Safe.from_string content))
  with
  | Yojson.Json_error message ->
    Error (Printf.sprintf "%s: invalid JSON: %s" path message)
;;

type file_stamp =
  (Unix.file_kind * int * int * int * float * float) option

module Snapshot_file = Keeper_memory_snapshot_file

(* A post-save budget observation cannot wait for a writer on a pipe.
   Check the opened descriptor even when stat saw a regular file. *)
let load_snapshot_bytes path =
  Fs_compat.load_regular_file_opt path
  |> Result.map_error (fun failure ->
       Printf.sprintf "current Memory OS read failed path=%s: %s" path
         (Fs_compat.regular_file_read_error_to_string failure))
;;

type stat_observation =
  | Stable_stamp of file_stamp
  | Concurrent_appearance

let stat_identity_result path : (stat_observation, string) result =
  match Unix.stat path with
  | st ->
    Ok
      (Stable_stamp
         (Some
            ( st.Unix.st_kind
            , st.Unix.st_dev
            , st.Unix.st_ino
            , st.Unix.st_size
            , st.Unix.st_mtime
            , st.Unix.st_ctime )))
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    let+ check = Snapshot_file.confirm_absence path in
    (match check with
     | Snapshot_file.Absent -> Stable_stamp None
     | Appeared_regular -> Concurrent_appearance)
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
;;

let sample_bytes path =
  let* before = stat_identity_result path in
  match before with
  | Concurrent_appearance -> Ok `Changed
  | Stable_stamp before ->
    let* bytes = load_snapshot_bytes path in
    let+ after = stat_identity_result path in
    (match after with
     | Concurrent_appearance -> `Changed
     | Stable_stamp after ->
       if before = after && Option.is_some bytes = Option.is_some after
       then `Stable bytes
       else `Changed)
;;

let yield_for_concurrent_writer () =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Fiber.yield ()
  | Eio_guard.Non_eio -> Domain.cpu_relax ()
;;

let ordinary_projection snapshot =
  let ordinary = List.filter Keeper_memory_os_types.is_ordinary in
  let facts = ordinary snapshot.facts in
  let added = ordinary snapshot.change.added in
  let removed = ordinary snapshot.change.removed in
  let invalidated = List.filter
      (fun row -> Keeper_memory_os_types.is_ordinary row.fact) snapshot.change.invalidated in
  let change = { added; removed; retained = List.length facts - List.length added; invalidated } in
  { snapshot with facts; change }
;;

let read ~keepers_dir ~keeper_id ~project =
  let snapshot_path = Keeper_memory_os_current_layout.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let decode_bytes = function
    | None -> Ok None
    | Some content ->
      let+ snapshot =
        Result.map_error (fun rejection -> Undecodable rejection) (parse snapshot_path content)
      in
      Some (project snapshot content)
  in
  let io result = Result.map_error (fun detail -> Unreadable detail) result in
  let max_optimistic_attempts = 4 in
  let rec optimistic attempt =
    let observed =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        let* sample = io (sample_bytes snapshot_path) in
        match sample with
        | `Stable bytes ->
          let+ decoded = decode_bytes bytes in
          `Read decoded
        | `Changed -> Ok `Changed)
    in
    match observed with
    | Ok (`Read decoded) -> Ok decoded
    | Ok `Changed when attempt < max_optimistic_attempts ->
      yield_for_concurrent_writer ();
      optimistic (attempt + 1)
    | Ok `Changed -> locked_fallback ()
    | Error _ as err -> err
  and locked_fallback () =
    let* bytes = io (Snapshot_file.read_locked snapshot_path) in
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      decode_bytes bytes)
  in
  try optimistic 0 with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error message ->
    let detail =
      Printf.sprintf "current Memory OS read failed path=%s: %s" snapshot_path message
    in
    Error (Unreadable detail)
;;

let ordinary_with_digest ~keepers_dir ~keeper_id =
  read ~keepers_dir ~keeper_id ~project:(fun snapshot content ->
    ordinary_projection snapshot, fun () -> Agent_core.Checkpoint_objects.digest_of_bytes content)
;;
