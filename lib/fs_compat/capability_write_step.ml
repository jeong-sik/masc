(** The steps a capability publication is made of. Each one names its stage, so
    that a failure says where the write stopped.

    A step of the write itself raises. A step of the cleanup answers the list of
    what failed, so that the steps after it still run. [Eio.Cancel.Cancelled]
    and the exceptions no write can answer for pass through both.

    This module is private to [fs_compat_internal] and has no interface file. *)

open Capability_write_model

let no_stage (_ : capability_write_stage) = ()

let operation_failure stage exception_ backtrace =
  { stage; cause = Operation_failed { exception_; backtrace } }
;;

let reraise_fatal_or_cancelled exception_ backtrace =
  match exception_ with
  | Out_of_memory
  | Stack_overflow
  | Sys.Break
  | Eio.Cancel.Cancelled _ ->
    Printexc.raise_with_backtrace exception_ backtrace
  | _ -> ()
;;

let raise_failure stage cause =
  raise (Capability_write_failed ({ stage; cause }, []))
;;

let run_stage ~before_stage stage f =
  try
    before_stage stage;
    f ()
  with
  | Eio.Cancel.Cancelled _ as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace cancellation backtrace
  | Capability_write_failed _ as failure -> raise failure
  | exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    raise
      (Capability_write_failed
         (operation_failure stage exception_ backtrace, []))
;;

let capture_cleanup ~before_stage stage f =
  try
    before_stage stage;
    f ();
    []
  with
  | Capability_write_failed (failure, additional) -> failure :: additional
  | exception_ -> (* cancel-guard-ok: reraise_fatal_or_cancelled re-raises Cancelled before this arm returns *)
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    [ operation_failure stage exception_ backtrace ]
;;

let write_cleanup_failures failures =
  List.map (fun failure -> Write_cleanup_failure failure) failures
;;

(** {1 Which file it is} *)

type resource_identity =
  { dev : int64
  ; ino : int64
  }

let resource_identity_of_stat (stat : Eio.File.Stat.t) = { dev = stat.dev; ino = stat.ino }

let same_resource_identity left right =
  Int64.equal left.dev right.dev && Int64.equal left.ino right.ino
;;

let identity_of_open_resource ~before_stage ~stage ~expected_kind file =
  let stat = run_stage ~before_stage stage (fun () -> Eio.File.stat file) in
  if stat.kind <> expected_kind
  then raise_failure stage (Unexpected_resource_kind stat.kind)
  else resource_identity_of_stat stat
;;

let identity_of_open_file ~before_stage file =
  identity_of_open_resource
    ~before_stage
    ~stage:Inspect_open_resource
    ~expected_kind:`Regular_file
    file
;;

(* [identity] is [None] for an entry this write made and never got to look at.
   Nothing can be said about what is there now. *)
let verify_path_identity ~before_stage ~stage ~expected_kind path identity =
  run_stage ~before_stage stage (fun () ->
    match identity with
    | None -> raise_failure stage Resource_identity_unavailable
    | Some expected ->
      let actual = Eio.Path.stat ~follow:false path in
      if
        actual.kind <> expected_kind
        || not (same_resource_identity expected (resource_identity_of_stat actual))
      then raise_failure stage Resource_identity_changed)
;;

let recovery_identity ~stage identity =
  match Recovery.identity ~dev:identity.dev ~ino:identity.ino with
  | Ok identity -> identity
  | Error _ -> raise_failure stage Resource_identity_unavailable
;;

let recovery_identity_of_stat ~stage stat =
  recovery_identity ~stage (resource_identity_of_stat stat)
;;

(** {1 Open files} *)

let on_descriptor ~label ~stage resource f =
  match Eio_unix.Resource.fd_opt resource with
  | None -> raise_failure stage Posix_descriptor_unavailable
  | Some fd -> Systhread_host.run ~label (fun () -> Eio_unix.Fd.use_exn label fd f)
;;

let set_open_file_permissions ~before_stage file permissions =
  run_stage ~before_stage Apply_permissions (fun () ->
    on_descriptor
      ~label:"fs-compat-capability-fchmod"
      ~stage:Apply_permissions
      file
      (fun fd -> Unix.fchmod fd permissions);
    Eio.Fiber.check ())
;;

let staging_directory_permissions = 0o700

let set_open_directory_permissions ~before_stage directory_file =
  run_stage ~before_stage Apply_staging_directory_permissions (fun () ->
    on_descriptor
      ~label:"fs-compat-capability-staging-directory-fchmod"
      ~stage:Apply_staging_directory_permissions
      directory_file
      (fun fd -> Unix.fchmod fd staging_directory_permissions);
    Eio.Fiber.check ())
;;

let sync_open_directory_file ~before_stage ~stage directory_file =
  run_stage ~before_stage stage (fun () ->
    on_descriptor
      ~label:"fs-compat-capability-staging-directory-fsync"
      ~stage
      directory_file
      Unix.fsync)
;;

let write_open_file_payload ~before_stage file content =
  run_stage ~before_stage Write_payload (fun () ->
    match
      Blocking_write.write_string
        ~label:"fs-compat-capability-write"
        file
        content
    with
    | Ok () -> Eio.Fiber.check ()
    | Error Blocking_write.Open_file_posix_descriptor_unavailable ->
      raise_failure Write_payload Posix_descriptor_unavailable
    | Error
        (Blocking_write.Open_file_operation_failed
          { exception_; backtrace; bytes_written }) ->
      reraise_fatal_or_cancelled exception_ backtrace;
      raise_failure
        Write_payload
        (Payload_write_failed { exception_; backtrace; bytes_written }))
;;

(* A slot holds a file while this write has it open. A close that failed leaves
   the file in its slot, and the cleanup closes it again. *)
let close_open_resource ~before_stage ~stage slot =
  match !slot with
  | None -> ()
  | Some resource ->
    run_stage ~before_stage stage (fun () -> Eio.Resource.close resource);
    slot := None
;;

let cleanup_open_resource ~before_stage ~stage slot =
  match !slot with
  | None -> []
  | Some resource ->
    let failures =
      capture_cleanup ~before_stage stage (fun () -> Eio.Resource.close resource)
    in
    slot := None;
    failures
;;

let sync_parent_capability ~before_stage ~stage ~sw parent =
  let directory_file = ref None in
  let close_directory () =
    cleanup_open_resource ~before_stage:no_stage ~stage directory_file
  in
  try
    before_stage stage;
    let file = Eio.Path.open_in ~sw Eio.Path.(parent / ".") in
    directory_file := Some file;
    on_descriptor ~label:"fs-compat-capability-dir-fsync" ~stage file Unix.fsync;
    match close_directory () with
    | [] -> ()
    | failure :: additional -> raise (Capability_write_failed (failure, additional))
  with
  | Eio.Cancel.Cancelled reason as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    let close_failures = close_directory () in
    if close_failures = []
    then Printexc.raise_with_backtrace cancellation backtrace
    else
      Printexc.raise_with_backtrace
        (Eio.Cancel.Cancelled
           (Write_cleanup_failed_on_cancellation
              (reason, close_failures)))
        backtrace
  | Capability_write_failed (failure, additional) ->
    let close_failures = close_directory () in
    raise
      (Capability_write_failed
         (failure, additional @ close_failures))
  | exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    let close_failures = close_directory () in
    raise
      (Capability_write_failed
         (operation_failure stage exception_ backtrace, close_failures))
;;

(** {1 A rename that refuses an existing name} *)

let publish_exclusive_at ~source_directory ~source_leaf ~destination_directory ~leaf =
  match Eio_unix.Resource.fd_opt source_directory,
        Eio_unix.Resource.fd_opt destination_directory with
  | Some source_fd, Some destination_fd ->
    Systhread_host.run ~label:"fs-compat-publish-exclusive" (fun () ->
      Eio_unix.Fd.use_exn "fs-compat-publish-exclusive-source" source_fd (fun source ->
        Eio_unix.Fd.use_exn "fs-compat-publish-exclusive-target" destination_fd (fun destination ->
          Directory_descriptor.rename_noreplace source source_leaf destination leaf)))
  | None, _ | _, None -> raise_failure Publish_exclusive Posix_descriptor_unavailable
;;

let publish_exclusive ~sw ~source_directory ~source_leaf ~parent ~leaf =
  let destination_directory = Eio.Path.open_in ~sw Eio.Path.(parent / ".") in
  publish_exclusive_at ~source_directory ~source_leaf ~destination_directory ~leaf
;;

(** {1 The recovery record} *)

exception Capability_recovery_failed of capability_recovery_failure

exception Capability_recovery_operation_cancelled of
  exn * capability_recovery_failure

let capability_recovery_effect_of_core = function
  | Recovery.No_record_change -> Recovery_no_record_change
  | Recovery.Layout_may_be_incomplete -> Recovery_layout_may_be_incomplete
  | Recovery.Layout_ready -> Recovery_layout_ready
  | Recovery.Active_record_state_unknown ->
    Recovery_active_record_state_unknown
  | Recovery.Active_record_durable -> Recovery_active_record_durable
  | Recovery.Active_record_discharged -> Recovery_active_record_discharged
  | Recovery.Owned_record_state_unknown_with_active ->
    Recovery_owned_record_state_unknown_with_active
  | Recovery.Owned_record_durable_with_active ->
    Recovery_owned_record_durable_with_active
  | Recovery.Owned_record_durable -> Recovery_owned_record_durable
  | Recovery.Owned_record_discharged -> Recovery_owned_record_discharged
  | Recovery.Forensic_record_state_unknown_with_source ->
    Recovery_forensic_record_state_unknown_with_source
  | Recovery.Forensic_record_durable_with_source ->
    Recovery_forensic_record_durable_with_source
  | Recovery.Forensic_record_durable -> Recovery_forensic_record_durable
  | Recovery.Source_removal_durability_unknown transition ->
    let transition =
      match transition with
      | Recovery.Discharge_active -> Recovery_discharge_active
      | Recovery.Discharge_owned -> Recovery_discharge_owned
      | Recovery.Active_to_owned -> Recovery_active_to_owned
      | Recovery.Active_to_forensic -> Recovery_active_to_forensic
      | Recovery.Owned_to_forensic -> Recovery_owned_to_forensic
    in
    Recovery_source_removal_durability_unknown transition
;;

let recovery_transition_failure
      recovery_phase
      (error : Recovery.transition_error)
  =
  { recovery_phase
  ; recovery_effect = capability_recovery_effect_of_core error.Recovery.store_effect
  ; recovery_detail = Recovery_transition_failed error
  }
;;

let recovery_interruption recovery_phase store_effect reason cleanup_failures =
  { recovery_phase
  ; recovery_effect = capability_recovery_effect_of_core store_effect
  ; recovery_detail = Recovery_transition_interrupted { reason; cleanup_failures }
  }
;;

let reraise_interrupted_recovery recovery_phase reason backtrace =
  let reason, store_effect, cleanup_failures =
    match reason with
    | Recovery.Recovery_store_cancelled (reason, store_effect, cleanup_failures) ->
      reason, store_effect, cleanup_failures
    | reason -> reason, Recovery.No_record_change, []
  in
  Printexc.raise_with_backtrace
    (Eio.Cancel.Cancelled
       (Capability_recovery_operation_cancelled
          ( reason
          , recovery_interruption recovery_phase store_effect reason cleanup_failures )))
    backtrace
;;

let run_recovery_transition ~before_stage ~stage ~recovery_phase operation =
  try
    run_stage ~before_stage stage (fun () -> ());
    match operation () with
    | Ok value -> value
    | Error error ->
      raise
        (Capability_recovery_failed
           (recovery_transition_failure recovery_phase error))
  with
  | Eio.Cancel.Cancelled reason ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_interrupted_recovery recovery_phase reason backtrace
;;

let capture_recovery_cleanup ~recovery_phase operation =
  try
    match operation () with
    | Ok _ -> []
    | Error error ->
      [ Recovery_cleanup_failure
          (recovery_transition_failure recovery_phase error)
      ]
  with
  | Eio.Cancel.Cancelled reason ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_interrupted_recovery recovery_phase reason backtrace
;;
