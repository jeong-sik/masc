module Sampling = Librarian_recovery_laws.Sampling

type absence = Absent | Appeared_regular

let io_result path f =
  match f () with
  | result -> result
  | exception File_lock_eio.Flock_timeout _ ->
    Error (path ^ ": snapshot lock acquisition timed out")
  | exception ((Unix.Unix_error _ | Sys_error _ | Eio.Io _) as exn) ->
    Error (path ^ ": " ^ Printexc.to_string exn)
;;

(* Only ENOENT at lstat permits a step up. A link with no target exists
   here, so a failed stat of that link cannot authorize the next step. *)
let check_directory_unix ~allow_fresh path =
  let rec visit current =
    match Unix.lstat current with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) when allow_fresh ->
      let parent = Filename.dirname current in
      if String.equal current parent
      then Error (current ^ ": directory ancestry is absent")
      else visit parent
    | { Unix.st_kind = S_DIR; _ } -> Ok ()
    | { Unix.st_kind = S_LNK; _ } when (Unix.stat current).st_kind = S_DIR -> Ok ()
    | { Unix.st_kind = S_LNK | S_REG | S_CHR | S_BLK | S_FIFO | S_SOCK; _ } ->
      Error (current ^ ": not a directory")
  in
  io_result path (fun () -> visit path)
;;

let check_directory path =
  Systhread_host.run ~label:"memory-check-directory" (fun () ->
    check_directory_unix ~allow_fresh:true path)
;;

let after_miss ~allow_fresh path =
  let open Sampling in
  match Unix.lstat path with
  | { Unix.st_kind = S_REG; _ } -> miss Appeared false path
  | { Unix.st_kind = S_DIR | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK; _ } ->
    miss Obstructed false (path ^ ": current snapshot entry has no readable target")
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    (match check_directory_unix ~allow_fresh (Filename.dirname path) with
     | Ok () -> miss Gone true path
     | Error detail -> miss Gone false detail)
;;

let confirm_absence path =
  io_result path @@ fun () ->
  match Systhread_host.run ~label:"memory-check-absence" (fun () ->
          after_miss ~allow_fresh:true path) with
  | Sampling.Empty -> Ok Absent
  | Changed -> Ok Appeared_regular
  | Fault detail -> Error detail
  | Found _ -> Ok Appeared_regular
;;

let sample ~allow_fresh ~retries path =
  let open Sampling in
  let take _remaining =
    match Fs_compat.load_regular_file_opt path with
    | Ok (Some bytes) -> Found bytes
    | Ok None -> after_miss ~allow_fresh path
    | Error reason -> Fault (path ^ ": " ^ Fs_compat.regular_file_read_error_to_string reason)
  in
  io_result path @@ fun () ->
  Systhread_host.run ~label:"memory-read-snapshot" @@ fun () ->
  match poll take retries with
  | Found bytes -> Ok (Some bytes)
  | Empty -> Ok None
  | Changed -> Error (path ^ ": snapshot changed while confirming absence")
  | Fault detail -> Error detail
;;

let read path = sample ~allow_fresh:true ~retries:4 path

let read_locked path =
  io_result path (fun () -> File_lock_eio.with_lock path (fun () -> read path))
;;

let preflight path =
  let result = sample ~allow_fresh:false ~retries:8 path in
  (match Eio_guard.execution_context () with
   | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
   | Eio_guard.Non_eio -> ());
  result
;;
