(* The items live in the Keeper_msg_async_* modules: Types and Record, then
   State, Locks, Store, Settlement, Submit and Query. Each module reads only
   the ones before it. This one gives them the production writes. *)

include Keeper_msg_async_types
include Keeper_msg_async_query
module Record = Keeper_msg_async_record
module State = Keeper_msg_async_state
module Locks = Keeper_msg_async_locks
module Store = Keeper_msg_async_store
module Settlement = Keeper_msg_async_settlement

let opened_to_string = Record.opened_to_string
let access_rejection_to_json = Record.access_rejection_to_json
let submit_error_to_json = Record.submit_error_to_json
let server_background_switch = Locks.server_background_switch
let read_durable_active_inventory = Store.read_durable_active_inventory
let settle_error_to_string = Settlement.settle_error_to_string
let submit = Keeper_msg_async_submit.submit ~ops:Locks.production_request_ops
let settle_open_runs = Settlement.settle_open_runs ~ops:Locks.production_request_ops
let recover = Settlement.recover ~ops:Locks.production_request_ops

module For_testing = struct
  type request_ops = Locks.request_ops

  let make_request_ops
        ?before_durable_write
        ?before_durable_remove
        ?(generate_request_id = Locks.production_request_ops.generate_request_id)
        ()
    : request_ops
    =
    let save_json_durable =
      match before_durable_write with
      | None -> Locks.production_request_ops.save_json_durable
      | Some before_stage ->
        (fun ~ownership_root ~temp_dir path json ->
           Keeper_fs.For_testing.save_json_durable_atomic
             ~before_stage
             ~ownership_root
             ~temp_dir
             path
             json)
    in
    let remove_file_durable =
      match before_durable_remove with
      | None -> Locks.production_request_ops.remove_file_durable
      | Some before_stage ->
        (fun ~ownership_root path ->
           Keeper_fs.For_testing.remove_file_durable
             ~before_stage
             ~ownership_root
             path)
    in
    { save_json_durable; remove_file_durable; generate_request_id }
  ;;

  let submit ops = Keeper_msg_async_submit.submit ~ops
  let settle_open_runs ops = Settlement.settle_open_runs ~ops
  let record_schema_version = Record.record_schema_version
  let is_safe_request_id = Store.is_safe_request_id
  let active_record_path = Store.active_record_path
  let terminal_record_path = Store.terminal_record_path
  let atomic_staging_dir = Store.atomic_staging_dir
  let load_record = Store.load_record

  let clear () =
    State.with_rows (fun () ->
      State.Request_table.clear State.rows;
      State.Keeper_lane_table.clear State.keeper_submission_locks;
      State.Keeper_lane_table.clear State.keeper_persistence_locks)
  ;;

  let held_run_count () =
    State.with_rows (fun () -> State.Request_table.length State.rows)
  ;;

  let persistence_lane_samples = Locks.persistence_lane_samples
end
