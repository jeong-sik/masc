(* See [atomic_write.mli] for the capability publication contract. *)

module Recovery_access = Publication_recovery_access
include Capability_write_model
include Capability_write_text
open Capability_write_step

let publish_through_access = Capability_write_publication.publish_through_access

let publish_staged_sibling_exclusive ~parent ~staging ~target =
  Eio.Path.with_open_in Eio.Path.(parent / ".") (fun directory ->
    publish_exclusive_at ~source_directory:directory ~destination_directory:directory
      ~source_leaf:(Capability_leaf.to_string staging) ~leaf:(Capability_leaf.to_string target))
;;

type replace_dispatch_fault =
  | Raise_before_stage of
      { fault_stage : capability_write_stage
      ; fault_exception : exn
      }
  | Raise_before_parent_syncs of exn
  | Observe_before_parent_sync of (unit -> unit)
  | Remove_staging_payload_before_publish

(* TEL-OK: this fiber key carries a typed test fault plan; no write occurs here. *)
let replace_dispatch_fault_key
      : replace_dispatch_fault Eio.Fiber.key
  =
  Eio.Fiber.create_key ()
;;

let no_before_publish _ = ()
(* TEL-OK: this constant only selects the no-fault callback pair. *)
let no_replace_dispatch = no_stage, no_before_publish

(* TEL-OK: this lookup only selects callbacks for the typed write operation. *)
let scoped_replace_dispatch () =
  match Eio.Fiber.get replace_dispatch_fault_key with
  | None -> no_replace_dispatch
  | Some Remove_staging_payload_before_publish ->
    no_stage, Eio.Path.unlink
  | Some (Raise_before_stage fault) ->
    ( (fun stage ->
        if stage = fault.fault_stage then raise fault.fault_exception)
    , no_before_publish )
  | Some (Raise_before_parent_syncs exception_) ->
    ( (fun stage ->
        if stage = Sync_parent || stage = Cleanup_sync_parent then raise exception_)
    , no_before_publish )
  | Some (Observe_before_parent_sync before_sync) ->
    ((fun stage -> if stage = Sync_parent then before_sync ()), no_before_publish)
;;

let scoped_exclusive_dispatch () =
  match Eio.Fiber.get replace_dispatch_fault_key with
  | Some (Observe_before_parent_sync before_sync) ->
    (fun stage -> if stage = Sync_parent then before_sync ())
  | None | Some (Raise_before_stage _ | Raise_before_parent_syncs _
      | Remove_staging_payload_before_publish) -> no_stage
;;

let replace_capability_file ~recovery ~parent ~target content =
  (* TEL-OK: callback selection is not an action; the write returns typed effect evidence. *)
  let before_stage, before_publish = scoped_replace_dispatch () in
  publish_through_access
    ~publication:Recovery.Replace
    ~before_stage
    ~before_publish
    ~recovery
    ~parent
    ~target
    (File_payload content)
;;

let create_capability_file_exclusive ~recovery ~parent ~target content =
  publish_through_access
    ~publication:Recovery.Create_exclusive
    ~before_stage:(scoped_exclusive_dispatch ())
    ~before_publish:(fun _ -> ())
    ~recovery ~parent ~target (File_payload content)
;;

let create_capability_directory_exclusive ~recovery ~parent ~target payload =
  publish_through_access
    ~publication:Recovery.Create_exclusive
    ~before_stage:no_stage ~before_publish:no_before_publish
    ~recovery ~parent ~target (Directory_payload payload)
;;

let sync_directory_capability_with ~before_stage directory =
  try
    let result =
      Eio.Switch.run @@ fun sw ->
      sync_parent_capability ~before_stage ~stage:Sync_parent ~sw directory;
      Ok ()
    in
    Eio.Fiber.check ();
    result
  with
  | Eio.Cancel.Cancelled _ as cancellation ->
    let backtrace = Printexc.get_raw_backtrace () in
    Printexc.raise_with_backtrace cancellation backtrace
  | Capability_write_failed (failure, cleanup_failures) ->
    Error { failure; cleanup_failures }
  | exception_ ->
    let backtrace = Printexc.get_raw_backtrace () in
    reraise_fatal_or_cancelled exception_ backtrace;
    Error
      { failure = operation_failure Sync_parent exception_ backtrace
      ; cleanup_failures = []
      }
;;

let sync_directory_capability directory =
  sync_directory_capability_with ~before_stage:(fun _ -> ()) directory
;;

type publication_recovery_record_area =
  | Publication_recovery_active
  | Publication_recovery_owned
  | Publication_recovery_forensic

type publication_recovery_fixture_error =
  | Fixture_lane_open_failed of Recovery_access.lane_open_error
  | Fixture_validation_failed of Recovery.validation_error
  | Fixture_transition_failed of Recovery.transition_error
  | Fixture_invalid_record_leaf of string
  | Fixture_io_failed of
      { exception_ : exn
      ; backtrace : Printexc.raw_backtrace
      }

let publication_recovery_fixture_error_to_string = function
  | Fixture_lane_open_failed error ->
    Recovery_access.lane_open_error_to_string error
  | Fixture_validation_failed error -> Recovery.validation_error_to_string error
  | Fixture_transition_failed error -> Recovery.transition_error_to_string error
  | Fixture_invalid_record_leaf value ->
    Printf.sprintf "invalid recovery fixture record leaf %S" value
  | Fixture_io_failed { exception_; _ } -> Printexc.to_string exception_
;;

module Capability_write_for_testing = struct
  type nonrec replace_dispatch_fault = replace_dispatch_fault

  (* TEL-OK: this constructor describes a scoped test fault; it performs no write. *)
  let replace_dispatch_fault ~stage ~exception_ =
    Raise_before_stage
      { fault_stage = stage; fault_exception = exception_ }
  ;;

  let parent_sync_dispatch_fault ~exception_ = Raise_before_parent_syncs exception_

  let before_parent_sync_dispatch ~before_sync = Observe_before_parent_sync before_sync

  let remove_staging_payload_before_publish () =
    Remove_staging_payload_before_publish
  ;;

  (* TEL-OK: this installs a fiber-local test plan; the exercised write reports effects. *)
  let with_replace_dispatch_fault fault f =
    Eio.Fiber.with_binding replace_dispatch_fault_key fault f
  ;;

  type resource_scope_callback =
    | Return_completed_rows of string list
    | Cancel_callback of exn

  type resource_scope_evidence =
    | Returned_rows of
        { completed_rows : string list
        ; release_failure : exn option
        }
    | Cancelled_callback of
        { reason : exn
        ; release_failure : exn option
        }
    | Raised_callback of
        { exception_ : exn
        ; release_failure : exn option
        }

  let run_publication_recovery_resource_scope ~callback ~release_failure =
    let callback =
      match callback with
      | Return_completed_rows rows ->
        Capability_recovery_reconciler.For_testing.Return_completed_rows rows
      | Cancel_callback reason ->
        Capability_recovery_reconciler.For_testing.Cancel_callback reason
    in
    match
      Capability_recovery_reconciler.For_testing.run_resource_scope
        ~callback
        ~release_failure
    with
    | Capability_recovery_reconciler.For_testing.Returned_rows
        { completed_rows; release_failure } ->
      Returned_rows { completed_rows; release_failure }
    | Capability_recovery_reconciler.For_testing.Cancelled_callback
        { reason; release_failure } ->
      Cancelled_callback { reason; release_failure }
    | Capability_recovery_reconciler.For_testing.Raised_callback
        { exception_; release_failure } ->
      Raised_callback { exception_; release_failure }
  ;;

  let publication_recovery_stage_name operation_id =
    operation_id
    |> Recovery.For_testing.operation_id_of_uuid
    |> Recovery.stage_name
  ;;

  let replace_capability_file
        ~before_stage
        ~recovery
        ~parent
        ~target
        content
    =
    publish_through_access
      ~publication:Recovery.Replace
      ~before_stage
      ~before_publish:no_before_publish
      ~recovery
      ~parent
      ~target
      (File_payload content)
  ;;

  let create_capability_file_exclusive ~before_stage ~recovery ~parent ~target content =
    publish_through_access ~publication:Recovery.Create_exclusive
      ~before_stage ~before_publish:(fun _ -> ()) ~recovery ~parent ~target (File_payload content)
  ;;

  let create_capability_directory_exclusive ~before_stage ~recovery ~parent ~target payload =
    publish_through_access ~publication:Recovery.Create_exclusive
      ~before_stage ~before_publish:no_before_publish ~recovery ~parent ~target
      (Directory_payload payload)
  ;;

  let fixture_identity ~device ~inode =
    match Recovery.identity ~dev:device ~ino:inode with
    | Ok identity -> Ok identity
    | Error error -> Error (Fixture_validation_failed error)
  ;;

  let fixture_locator
        ~allowed_root_path
        ~allowed_root
        ~parent_components
        ~parent
        ~target_leaf
    =
    match
      Recovery.locator
        ~allowed_root_path
        ~allowed_root
        ~parent_components
        ~parent
        ~target_leaf
        ~initial_target:Recovery.Absent
    with
    | Ok locator -> Ok locator
    | Error error -> Error (Fixture_validation_failed error)
  ;;

  let fixture_permissions value =
    match Recovery.permissions_of_int value with
    | Ok permissions -> Ok permissions
    | Error error -> Error (Fixture_validation_failed error)
  ;;

  let prepare_fixture
        ~store
        ~operation_id
        ~allowed_root_path
        ~allowed_root_device
        ~allowed_root_inode
        ~parent_components
        ~parent_device
        ~parent_inode
        ~target_leaf
        ~permissions
    =
    match
      fixture_identity
        ~device:allowed_root_device
        ~inode:allowed_root_inode
    with
    | Error _ as error -> error
    | Ok allowed_root ->
      (match fixture_identity ~device:parent_device ~inode:parent_inode with
       | Error _ as error -> error
       | Ok parent ->
         (match
            fixture_locator
              ~allowed_root_path
              ~allowed_root
              ~parent_components
              ~parent
              ~target_leaf
          with
          | Error _ as error -> error
          | Ok locator ->
            (match fixture_permissions permissions with
             | Error _ as error -> error
             | Ok permissions ->
               (match
                  Recovery.For_testing.prepare_with_operation_id
                    ~publication:Recovery.Replace
                    ~store
                    ~operation_id:
                      (Recovery.For_testing.operation_id_of_uuid operation_id)
                    ~locator
                    ~permissions
                with
                | Ok prepared -> Ok prepared
                | Error error -> Error (Fixture_transition_failed error)))))
  ;;

  let with_fixture_store ~registry ~owner f =
    match Recovery_access.For_testing.with_core_store ~registry ~owner f with
    | Ok result -> result
    | Error error -> Error (Fixture_lane_open_failed error)
  ;;

  let seed_prepared_publication_recovery
        ~registry
        ~owner
        ~operation_id
        ~allowed_root_path
        ~allowed_root_device
        ~allowed_root_inode
        ~parent_components
        ~parent_device
        ~parent_inode
        ~target_leaf
        ~permissions
    =
    with_fixture_store ~registry ~owner @@ fun store ->
    match
      prepare_fixture
        ~store
        ~operation_id
        ~allowed_root_path
        ~allowed_root_device
        ~allowed_root_inode
        ~parent_components
        ~parent_device
        ~parent_inode
        ~target_leaf
        ~permissions
    with
    | Ok _ -> Ok ()
    | Error _ as error -> error
  ;;

  let seed_bound_publication_recovery
        ~registry
        ~owner
        ~operation_id
        ~allowed_root_path
        ~allowed_root_device
        ~allowed_root_inode
        ~parent_components
        ~parent_device
        ~parent_inode
        ~target_leaf
        ~permissions
        ~stage_device
        ~stage_inode
    =
    with_fixture_store ~registry ~owner @@ fun store ->
    match
      prepare_fixture
        ~store
        ~operation_id
        ~allowed_root_path
        ~allowed_root_device
        ~allowed_root_inode
        ~parent_components
        ~parent_device
        ~parent_inode
        ~target_leaf
        ~permissions
    with
    | Error _ as error -> error
    | Ok prepared ->
      (match fixture_identity ~device:stage_device ~inode:stage_inode with
       | Error _ as error -> error
       | Ok stage_identity ->
         (match Recovery.bind ~store ~prepared ~stage_identity with
          | Ok _ -> Ok ()
          | Error error -> Error (Fixture_transition_failed error)))
  ;;

  let fixture_core_area = function
    | Publication_recovery_active -> Recovery.Active
    | Publication_recovery_owned -> Recovery.Owned
    | Publication_recovery_forensic -> Recovery.Forensic
  ;;

  let write_raw_publication_recovery_record
        ~registry
        ~owner
        ~area
        ~record_name
        ~raw
    =
    match Capability_leaf.of_string record_name with
    | None -> Error (Fixture_invalid_record_leaf record_name)
    | Some _ ->
      with_fixture_store ~registry ~owner @@ fun store ->
      let directory =
        Recovery.For_testing.area_directory store (fixture_core_area area)
      in
      (try
         Eio.Path.save
           ~create:(`Exclusive 0o600)
           Eio.Path.(directory / record_name)
           raw;
         Ok ()
       with
       | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
       | exception_ ->
         let backtrace = Printexc.get_raw_backtrace () in
         Error (Fixture_io_failed { exception_; backtrace }))
  ;;

  let sync_directory_capability = sync_directory_capability_with
end
