(** One publication, from the lease on its target to the last sync of its parent.

    The payload is staged under a recovery record, renamed to the target, and
    the record is discharged when nothing of the write is left beside the
    target. A write that stops on the way cleans up after itself, and its
    answer says what happened to the target, what stopped the write, and what
    the cleanup could not do.

    This module is private to [fs_compat_internal] and has no interface file. *)

open Capability_write_model
open Capability_write_step
module Staging = Capability_write_staging
module Cleanup = Capability_write_cleanup

let publication_operation = function
  | Recovery.Replace -> Atomic_replace_operation
  | Recovery.Create_exclusive -> Create_exclusive_operation
;;

let publication_target_effect = function
  | Recovery.Replace -> Target_replaced
  | Recovery.Create_exclusive -> Target_created
;;

let publication_stage = function
  | Recovery.Replace -> Publish_replace
  | Recovery.Create_exclusive -> Publish_exclusive
;;

(** {1 The target} *)

let observe_target ~before_stage ~stage path =
  run_stage ~before_stage stage (fun () ->
    match Eio.Path.stat ~follow:false path with
    | { kind = (`Regular_file | `Symbolic_link) as kind; _ } as stat ->
      Recovery.Present { kind; identity = recovery_identity_of_stat ~stage stat }
    | { kind; _ } -> raise_failure stage (Unexpected_resource_kind kind)
    | exception Eio.Io (Eio.Fs.E (Eio.Fs.Not_found _), _) -> Recovery.Absent)
;;

let same_target left right =
  match left, right with
  | Recovery.Absent, Recovery.Absent -> true
  | Recovery.Present left, Recovery.Present right ->
    left.kind = right.kind && Recovery.equal_identity left.identity right.identity
  | Recovery.Absent, Recovery.Present _ | Recovery.Present _, Recovery.Absent -> false
;;

let mutation_lease_key ~parent = function
  | Recovery.Absent ->
    Capability_mutation_lease.Absent_target_parent
      { parent_dev = parent.dev; parent_ino = parent.ino }
  | Recovery.Present { identity; _ } ->
    Capability_mutation_lease.Existing_target
      { target_dev = Recovery.identity_dev identity
      ; target_ino = Recovery.identity_ino identity
      ; parent_dev = parent.dev
      ; parent_ino = parent.ino
      }
;;

let acquire_lease ~before_stage ~stage key =
  run_stage ~before_stage stage (fun () ->
    match Capability_mutation_lease.try_acquire key with
    | Some lease -> lease
    | None -> raise_failure stage Mutation_contended)
;;

type held_target =
  { path : Staging.path
  ; parent_identity : resource_identity
  ; before : Recovery.entry_observation
  ; locator : Recovery.locator
  }

let locate (target : capability_publication_target) ~parent_identity ~before =
  match
    Recovery.locator_of_leaves
      ~allowed_root_path:target.allowed_root_path
      ~allowed_root:target.allowed_root
      ~parent_components:target.parent_components
      ~parent:(recovery_identity ~stage:Inspect_target_entry parent_identity)
      ~target_leaf:target.target_leaf
      ~initial_target:before
  with
  | Ok locator -> locator
  | Error error ->
    raise_failure
      Inspect_target_entry
      (Invalid_recovery_target (Recovery_target_validation_failed error))
;;

(* The lease is chosen by what the target is, so the target is looked at before
   it and again under it. The lease lasts as long as [sw]. *)
let hold_target ~sw ~before_stage ~publication ~parent (target : capability_publication_target)
  =
  let parent_identity =
    run_stage ~before_stage:no_stage Acquire_mutation_lease (fun () ->
      let stat = Eio.Path.stat ~follow:true parent in
      if stat.kind <> `Directory
      then raise_failure Acquire_mutation_lease (Unexpected_resource_kind stat.kind);
      resource_identity_of_stat stat)
  in
  let path = Eio.Path.(parent / Capability_leaf.to_string target.target_leaf) in
  let observe () = observe_target ~before_stage ~stage:Inspect_target_entry path in
  let first = observe () in
  let lease =
    mutation_lease_key ~parent:parent_identity first
    |> acquire_lease ~before_stage ~stage:Acquire_mutation_lease
  in
  Eio.Switch.on_release sw (fun () -> Capability_mutation_lease.release lease);
  let before = observe () in
  (match publication, before with
   | Recovery.Create_exclusive, Recovery.Present _ ->
     raise_failure Inspect_target_entry Target_already_exists
   | Recovery.Create_exclusive, Recovery.Absent
   | Recovery.Replace, (Recovery.Absent | Recovery.Present _) -> ());
  if not (same_target first before)
  then raise_failure Inspect_target_entry Resource_identity_changed;
  { path; parent_identity; before; locator = locate target ~parent_identity ~before }
;;

(* No new entry of the parent may be written while a replacement beside it is
   being renamed, so a replacement says when it is at that point. Whichever
   comes second is refused. *)
let with_publication_lease (t : Staging.t) held publish =
  match held.before with
  | Recovery.Absent -> publish ()
  | Recovery.Present _ ->
    let lease =
      acquire_lease
        ~before_stage:t.before_stage
        ~stage:Acquire_publication_lease
        (Capability_mutation_lease.Existing_publication_parent
           { parent_dev = held.parent_identity.dev; parent_ino = held.parent_identity.ino })
    in
    Fun.protect ~finally:(fun () -> Capability_mutation_lease.release lease) publish
;;

(** {1 The rename} *)

let staged_entry = function
  | Staging.Staged_file file -> file.entry
  | Staging.Staged_directory staged -> staged.root
;;

let rename (t : Staging.t) held staged (directory : Staging.directory) (opened : Staging.opened)
  =
  match t.publication with
  | Recovery.Replace -> Eio.Path.rename (staged_entry staged) held.path
  | Recovery.Create_exclusive ->
    let source_directory, source_leaf =
      match staged with
      | Staging.Staged_file _ -> opened.handle_file, Staging.payload_leaf
      | Staging.Staged_directory _ ->
        Eio.Path.open_in ~sw:t.sw Eio.Path.(t.parent / "."), directory.leaf
    in
    publish_exclusive
      ~sw:t.sw
      ~source_directory
      ~source_leaf
      ~parent:t.parent
      ~leaf:(Capability_leaf.to_string t.target.target_leaf)
;;

let refused_existing_name = function
  | Unix.Unix_error (code, _, _) -> code = Unix.EEXIST
  | _ -> false
;;

(* An exclusive rename that met an existing name did nothing. After any other
   failure the rename may have happened. *)
let rename_failed (t : Staging.t) stage exception_ backtrace =
  match t.publication with
  | Recovery.Create_exclusive when refused_existing_name exception_ ->
    raise_failure stage Target_already_exists
  | Recovery.Create_exclusive | Recovery.Replace ->
    t.target_effect := Target_state_unknown;
    reraise_fatal_or_cancelled exception_ backtrace;
    raise (Capability_write_failed (operation_failure stage exception_ backtrace, []))
;;

let publish (t : Staging.t) ~before_publish held staged directory opened =
  let before_stage = t.before_stage in
  let now = observe_target ~before_stage ~stage:Verify_target_binding held.path in
  if not (same_target held.before now)
  then raise_failure Verify_target_binding Resource_identity_changed;
  let stage = publication_stage t.publication in
  run_stage ~before_stage stage (fun () ->
    before_publish (staged_entry staged);
    (match staged with
     | Staging.Staged_file _ -> ()
     | Staging.Staged_directory staged -> Staging.check_sealed t staged);
    match rename t held staged directory opened with
    | () -> t.target_effect := publication_target_effect t.publication
    | exception exception_ ->
      let backtrace = Printexc.get_raw_backtrace () in
      rename_failed t stage exception_ backtrace)
;;

let write (t : Staging.t) ~before_publish held =
  let ({ Staging.directory; _ } as made) =
    Staging.make_directory t ~locator:held.locator
  in
  let opened = Staging.open_directory t made in
  let bound = Staging.bind t made opened in
  let staged = Staging.write_payload t directory opened bound in
  Eio.Fiber.check ();
  Eio.Cancel.protect (fun () ->
    Staging.verify_staged
      ~before_stage:t.before_stage
      ~stage:Verify_entry_identity
      staged;
    with_publication_lease t held (fun () ->
      publish t ~before_publish held staged directory opened);
    Staging.settle t staged directory opened bound);
  Eio.Fiber.check ()
;;

(** {1 The answer} *)

let raise_cancelled reason cancellation backtrace =
  Printexc.raise_with_backtrace
    (Eio.Cancel.Cancelled (Capability_write_cancelled (reason, cancellation)))
    backtrace
;;

(* A cancellation can carry what failed while it passed. *)
let cancellation_context = function
  | Capability_recovery_operation_cancelled (reason, interruption) ->
    reason, Some interruption, []
  | Write_cleanup_failed_on_cancellation (reason, failures) ->
    reason, None, write_cleanup_failures failures
  | reason -> reason, None, []
;;

let failed (t : Staging.t) primary_failure additional =
  let operation = publication_operation t.publication in
  match additional @ Cleanup.run t with
  | cleanup_failures ->
    Error { operation; target_effect = !(t.target_effect); primary_failure; cleanup_failures }
  | exception Eio.Cancel.Cancelled reason ->
    let backtrace = Printexc.get_raw_backtrace () in
    let reason, interrupted_recovery, carried = cancellation_context reason in
    raise_cancelled
      reason
      { operation
      ; target_effect = !(t.target_effect)
      ; interrupted_primary_failure = Some primary_failure
      ; interrupted_recovery
      ; cleanup_failures = additional @ carried
      }
      backtrace
;;

type cleanup_end =
  | Cleanup_completed
  | Cleanup_interrupted

(* The caller raises the first cancellation again. A second one that stops the
   cleanup adds what it knows and does not take its place. *)
let cleanup_after_cancellation t ~interrupted_recovery ~additional =
  match additional @ Cleanup.run t with
  | failures -> interrupted_recovery, failures, Cleanup_completed
  | exception Eio.Cancel.Cancelled reason ->
    let (_ : exn), cleanup_interruption, carried = cancellation_context reason in
    let interrupted_recovery, additional =
      match interrupted_recovery, cleanup_interruption with
      | None, interruption -> interruption, additional
      | Some original, None -> Some original, additional
      | Some original, Some interruption ->
        Some original, additional @ [ Recovery_cleanup_failure interruption ]
    in
    interrupted_recovery, additional @ carried, Cleanup_interrupted
;;

(* [cancellation] is raised as it came when the write left nothing to tell. *)
let cancelled (t : Staging.t) cancellation reason backtrace =
  let first_reason, interrupted_recovery, additional = cancellation_context reason in
  match cleanup_after_cancellation t ~interrupted_recovery ~additional with
  | None, [], Cleanup_completed when !(t.target_effect) = Target_unchanged ->
    Printexc.raise_with_backtrace cancellation backtrace
  | interrupted_recovery, cleanup_failures, (Cleanup_completed | Cleanup_interrupted) ->
    raise_cancelled
      first_reason
      { operation = publication_operation t.publication
      ; target_effect = !(t.target_effect)
      ; interrupted_primary_failure = None
      ; interrupted_recovery
      ; cleanup_failures
      }
      backtrace
;;

let answer t ~before_publish held =
  match write t ~before_publish held with
  | () -> Ok ()
  | exception (Eio.Cancel.Cancelled reason as cancellation) ->
    let backtrace = Printexc.get_raw_backtrace () in
    cancelled t cancellation reason backtrace
  | exception Capability_recovery_failed failure ->
    failed t (Recovery_primary_failure failure) []
  | exception Capability_write_failed (failure, additional) ->
    failed t (Write_primary_failure failure) (write_cleanup_failures additional)
  | exception exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    failed
      t
      (Write_primary_failure
         (operation_failure Create_staging_directory exception_ backtrace))
      []
;;

(* The switch closes the files and the lease after the write has answered.
   What fails or is cancelled then is added to that answer. *)
let publish_with_store
      ~publication
      ~before_stage
      ~before_publish
      ~store
      ~parent
      ~target
      payload
  =
  let operation = publication_operation publication in
  let target_effect = ref Target_unchanged in
  let answered : (unit, capability_write_error) result option ref = ref None in
  let also_failed failure additional =
    match !answered with
    | Some (Error error) ->
      Error
        { error with
          cleanup_failures =
            error.cleanup_failures @ write_cleanup_failures (failure :: additional)
        }
    | Some (Ok ()) | None ->
      Error
        { operation
        ; target_effect = !target_effect
        ; primary_failure = Write_primary_failure failure
        ; cleanup_failures = write_cleanup_failures additional
        }
  in
  try
    Eio.Switch.run @@ fun sw ->
    let held = hold_target ~sw ~before_stage ~publication ~parent target in
    let staging =
      Staging.create
        ~before_stage
        ~sw
        ~parent
        ~target
        ~publication
        ~payload
        ~store
        ~target_effect
    in
    let result = answer staging ~before_publish held in
    answered := Some result;
    Eio.Fiber.check ();
    result
  with
  | Eio.Cancel.Cancelled (Capability_write_cancelled _) as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace cancellation backtrace
  | Eio.Cancel.Cancelled reason as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    let interrupted_primary_failure, cleanup_failures =
      match !answered with
      | Some (Error error) -> Some error.primary_failure, error.cleanup_failures
      | Some (Ok ()) | None -> None, []
    in
    if Option.is_none interrupted_primary_failure && !target_effect = Target_unchanged
    then Printexc.raise_with_backtrace cancellation backtrace
    else
      raise_cancelled
        reason
        { operation
        ; target_effect = !target_effect
        ; interrupted_primary_failure
        ; interrupted_recovery = None
        ; cleanup_failures
        }
        backtrace
  | Capability_write_failed (failure, additional) -> also_failed failure additional
  | exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    also_failed (operation_failure Cleanup_close exception_ backtrace) []
;;

let publish_through_access
      ~publication
      ~before_stage
      ~before_publish
      ~recovery
      ~parent
      ~target
      payload
  =
  let operation = publication_operation publication in
  let answered : (unit, capability_write_error) result option ref = ref None in
  try
    match
      Publication_recovery_access.with_store recovery (fun store ->
        let result =
          publish_with_store
            ~publication
            ~before_stage
            ~before_publish
            ~store
            ~parent
            ~target
            payload
        in
        answered := Some result;
        Eio.Fiber.check ();
        result)
    with
    | Ok result -> result
    | Error Publication_recovery_access.Keeper_lane_not_available ->
      Error
        { operation
        ; target_effect = Target_unchanged
        ; primary_failure =
            Recovery_access_primary_failure Recovery_access_not_available
        ; cleanup_failures = []
        }
  with
  | Eio.Cancel.Cancelled (Capability_write_cancelled _) as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace cancellation backtrace
  | Eio.Cancel.Cancelled reason as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    let raise_with target_effect interrupted_primary_failure cleanup_failures =
      raise_cancelled
        reason
        { operation
        ; target_effect
        ; interrupted_primary_failure
        ; interrupted_recovery = None
        ; cleanup_failures
        }
        backtrace
    in
    (match !answered with
     | None -> Printexc.raise_with_backtrace cancellation backtrace
     | Some (Ok ()) -> raise_with (publication_target_effect publication) None []
     | Some (Error error) ->
       raise_with error.target_effect (Some error.primary_failure) error.cleanup_failures)
;;
