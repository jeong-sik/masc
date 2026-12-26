(** Taking away what a write that stopped had staged.

    Only what the write noted is removed, and only while it is still the same
    file. What cannot be removed stays on disk with its recovery record.

    This module is private to [fs_compat_internal] and has no interface file. *)

open Capability_write_model
open Capability_write_step
open Capability_write_staging

let published (t : t) =
  match !(t.target_effect) with
  | Target_created | Target_replaced -> true
  | Target_unchanged | Target_state_unknown -> false
;;

(* The handle was held from the start, so a sealed mode can be lifted without
   following a name that was swapped. An entry this write did not make keeps
   the directory, and with it the durable record, instead of being searched
   for. *)
let remove_directory_files t staged =
  let before_stage = t.before_stage in
  set_open_directory_permissions ~before_stage:no_stage staged.seal;
  List.iter (verify_file ~before_stage ~stage:Cleanup_verify_identity) staged.files;
  List.iter
    (fun file ->
       run_stage ~before_stage Cleanup_unlink (fun () ->
         verify_file ~before_stage:no_stage ~stage:Cleanup_verify_identity file;
         Eio.Path.unlink file.entry))
    staged.files;
  verify_staged
    ~before_stage:no_stage
    ~stage:Cleanup_verify_identity
    (Staged_directory staged)
;;

let unlink_staged t = function
  | Staged_file file -> Eio.Path.unlink file.entry
  | Staged_directory staged -> remove_directory_files t staged
;;

let sync_parent_after_cleanup t =
  capture_cleanup ~before_stage:t.before_stage Cleanup_sync_parent (fun () ->
    sync_parent_capability
      ~before_stage:no_stage
      ~stage:Cleanup_sync_parent
      ~sw:t.sw
      t.parent)
;;

(* A directory that was never opened holds nothing of this write to sync. *)
let sync_stage t directory =
  match !(directory.handle) with
  | None -> []
  | Some file ->
    let stage = Cleanup_sync_staging_directory in
    capture_cleanup ~before_stage:t.before_stage stage (fun () ->
      sync_open_directory_file ~before_stage:no_stage ~stage file)
;;

let verify_stage t directory =
  let stage = Cleanup_verify_staging_directory_identity in
  capture_cleanup ~before_stage:t.before_stage stage (fun () ->
    verify_path_identity
      ~before_stage:no_stage
      ~stage
      ~expected_kind:`Directory
      directory.path
      directory.identity)
;;

let remove_stage t directory =
  capture_cleanup ~before_stage:t.before_stage Cleanup_remove_staging_directory (fun () ->
    (match t.payload with
     | File_payload _ -> ()
     | Directory_payload _ ->
       verify_path_identity
         ~before_stage:no_stage
         ~stage:Cleanup_verify_staging_directory_identity
         ~expected_kind:`Directory
         directory.path
         directory.identity);
    Eio.Path.rmdir directory.path)
;;

(* Every step runs whatever failed before it, but the stage directory is removed
   only when it was emptied, synced and is still ours. *)
let remove t =
  let before_stage = t.before_stage in
  let failures = ref [] in
  let passed found =
    failures := !failures @ found;
    found = []
  in
  let close stage slot =
    let (_ : bool) = passed (cleanup_open_resource ~before_stage ~stage slot) in
    ()
  in
  try
    close Cleanup_close t.writer;
    let emptied =
      match staged t with
      | Some staged when not (published t) ->
        passed
          (capture_cleanup ~before_stage Cleanup_verify_identity (fun () ->
             verify_staged ~before_stage:no_stage ~stage:Cleanup_verify_identity staged))
        && passed
             (capture_cleanup ~before_stage Cleanup_unlink (fun () -> unlink_staged t staged))
      | Some _ | None -> true
    in
    close Cleanup_close t.sealer;
    (match t.stage with
     | Unnamed | Named _ -> ()
     | Made directory ->
       let standing = not directory.gone in
       let synced = (not standing) || passed (sync_stage t directory) in
       close Cleanup_close_staging_directory directory.handle;
       let ours = (not standing) || passed (verify_stage t directory) in
       if standing && emptied && synced && ours && passed (remove_stage t directory)
       then note_gone directory;
       if (not directory.parent_synced) && passed (sync_parent_after_cleanup t)
       then note_parent_synced directory);
    !failures
  with
  | Eio.Cancel.Cancelled reason as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    if !failures = []
    then Printexc.raise_with_backtrace cancellation backtrace
    else (
      let reason, carried_failures =
        match reason with
        | Write_cleanup_failed_on_cancellation (reason, failures) -> reason, failures
        | reason -> reason, []
      in
      Printexc.raise_with_backtrace
        (Eio.Cancel.Cancelled
           (Write_cleanup_failed_on_cancellation (reason, !failures @ carried_failures)))
        backtrace)
;;

(* A write that stopped before its mkdir answered may still have made the
   directory. Its record goes only when the name is absent and the parent is
   synced. *)
let confirm_absent t path =
  let absent = ref false in
  let inspection =
    capture_cleanup
      ~before_stage:t.before_stage
      Cleanup_verify_staging_directory_identity
      (fun () ->
         match Eio.Path.stat ~follow:false path with
         | (_ : Eio.File.Stat.t) -> ()
         | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> absent := true)
  in
  if !absent
  then (
    let unsynced = sync_parent_after_cleanup t in
    unsynced, unsynced = [])
  else inspection, false
;;

let discharge t =
  match t.stage with
  | Made { progress = Bound { bound; _ }; _ } ->
    capture_recovery_cleanup ~recovery_phase:Recovery_discharge_bound (fun () ->
      Recovery.discharge_bound ~store:t.store ~bound)
  | Named { prepared; _ } | Made { progress = Prepared prepared; _ } ->
    capture_recovery_cleanup ~recovery_phase:Recovery_discharge_prepared (fun () ->
      Recovery.discharge_prepared ~store:t.store ~prepared)
  | Unnamed | Made { progress = Binding | Discharging; _ } -> []
;;

(* The record is the last thing to go. It stays while anything of this write
   may be on disk, or while what happened to the target is not known. *)
let run t =
  Eio.Cancel.protect (fun () ->
    let failures = remove t in
    let failures, gone =
      match failures, t.stage with
      | [], Unnamed -> [], false
      | [], Named { path; _ } -> confirm_absent t path
      | [], Made directory -> [], directory.gone && directory.parent_synced
      | _ :: _, (Unnamed | Named _ | Made _) -> failures, false
    in
    let target_is_known =
      match !(t.target_effect) with
      | Target_unchanged | Target_created | Target_replaced -> true
      | Target_state_unknown -> false
    in
    if failures = [] && gone && target_is_known
    then discharge t
    else write_cleanup_failures failures)
;;
