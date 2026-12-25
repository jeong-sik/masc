(** Tool-metrics projection over the single SQLite store. *)

type hydrate_report = {
  loaded_records : int;
  pruned_records : int;
}

open Result.Syntax
let maintenance_interval_s = Masc_time_constants.day

type maintenance_state = {
  base_path : string;
  retention_days : int;
  last_run_at : float;
  in_flight : bool;
}

let maintenance_state : maintenance_state option Atomic.t = Atomic.make None

let reset_for_testing () =
  Atomic.set maintenance_state None;
  Tool_metrics_store.reset_for_testing ()

let record_hydrated ~base_path ~retention_days ~now =
  if retention_days <= 0
  then Atomic.set maintenance_state None
  else
    Atomic.set
      maintenance_state
      (Some { base_path; retention_days; last_run_at = now; in_flight = false })

let rec claim_due_maintenance ~base_path ~now =
  match Atomic.get maintenance_state with
  | Some state as current
    when String.equal state.base_path base_path
         && state.retention_days > 0
         && not state.in_flight
         && now -. state.last_run_at >= maintenance_interval_s ->
    let claimed = Some { state with in_flight = true } in
    if Atomic.compare_and_set maintenance_state current claimed
    then Some (state, claimed)
    else claim_due_maintenance ~base_path ~now
  | Some _ | None -> None

let sample_of_row (row : Tool_metrics_store.row) =
  let* disposition = Tool_measurement.disposition_of_string row.disposition in
  Ok
    { Tool_metrics.tool_name = row.tool_name
    ; disposition
    ; duration_ms = row.duration_ms
    }

let announce_written ~base_path =
  Dashboard_observation_commit.written ~base_path ~scope:`Workspace `Tool_metrics

let maybe_run_maintenance ~base_path ~now =
  match claim_due_maintenance ~base_path ~now with
  | None -> ()
  | Some (state, claimed) ->
    let finish ~advance_last_run_at =
      let next =
        if advance_last_run_at
        then { state with last_run_at = now; in_flight = false }
        else { state with in_flight = false }
      in
      ignore (Atomic.compare_and_set maintenance_state claimed (Some next) : bool)
    in
    let masc_root = Common.masc_dir_from_base_path ~base_path in
    let advance_last_run_at = ref true in
    let result =
      Fun.protect
        ~finally:(fun () -> finish ~advance_last_run_at:!advance_last_run_at)
        (fun () ->
           try
             Ok
               (Fun.protect
                  ~finally:(fun () -> announce_written ~base_path)
                  (fun () ->
                     Domain_pool_ref.submit_io_or_inline
                       ~name:"tool_metrics_persist_maintenance"
                       (fun () ->
                          Tool_metrics_store.prune
                            ~masc_root
                            ~retention_days:state.retention_days)))
           with
           | Eio.Cancel.Cancelled _ as exn ->
             advance_last_run_at := false;
             raise exn
           | exn -> Error (Printexc.to_string exn))
    in
    (match result with
     | Ok (Ok pruned_records) ->
       Log.Metrics.info
         "tool_metrics_persist: periodic maintenance pruned=%d record(s)"
         pruned_records
     | Ok (Error error) ->
       Log.Metrics.warn
         "tool_metrics_persist: periodic maintenance failed: %s"
         error
     | Error error ->
       Log.Metrics.warn
         "tool_metrics_persist: periodic maintenance crashed: %s"
         error)

(* A transaction waits up to the store's busy timeout for another connection's
   to end, and the commit that fills the WAL also syncs a checkpoint. A
   fiber makes it on a system thread, so its domain runs other fibers
   meanwhile, and to its end, so a caller cancelled there still leaves the
   call it finished on record. *)
let to_its_end_off_domain write =
  match Eio_guard.execution_context () with
  | Eio_guard.Non_eio -> write ()
  | Eio_guard.Eio_fiber ->
    Eio.Cancel.protect (fun () ->
      Systhread_host.run ~label:"tool-metric-insert" write)

let enqueue ~base_path ?caller (result : Tool_result.result) =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let now = Time_compat.now () in
  let row : Tool_metrics_store.row =
    { record_id = Random_id.uuid_v7 ()
    ; ts = now
    ; tool_name = Tool_result.tool_name result
    ; disposition = Tool_result.string_of_disposition result
    ; duration_ms = Tool_result.duration_ms result
    }
  in
  (* The size of the message the dispatcher returned. The keeper tool ledger's
     [result_bytes] is this same message's length. *)
  let result_bytes = Tool_result.with_message result String.length in
  let result = Fun.protect ~finally:(fun () -> announce_written ~base_path)
      (fun () ->
        to_its_end_off_domain (fun () ->
          Tool_metrics_store.insert
            ~masc_root
            ~result_bytes
            ~failure_class:(Tool_result.failure_class result)
            ?caller
            row)) in
  (* An SQLite I/O failure can follow a visible commit. A read invalidation
     conveys no invented success and must not replace the write outcome. *)
  match result with
  | Ok () -> maybe_run_maintenance ~base_path ~now
  | Error error ->
    Otel_metric_store.inc_counter
      Otel_metric_store.metric_tool_metrics_persist_dropped
      ();
    Log.Metrics.warn "tool_metrics_persist: write failed: %s" error

let hydrate ~base_path ~retention_days =
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let pruned = Fun.protect ~finally:(fun () -> announce_written ~base_path)
      (fun () -> Tool_metrics_store.prune ~masc_root ~retention_days) in
  let* pruned_records = pruned in
  record_hydrated ~base_path ~retention_days ~now:(Time_compat.now ());
  Tool_metrics.replace_samples (fun add ->
    let* loaded_records =
      Tool_metrics_store.iter_all ~masc_root ~f:(fun row ->
        let* sample = sample_of_row row in
        add sample;
        Ok ())
    in
    Ok { loaded_records; pruned_records })

module For_testing = struct
  let maintenance_interval_s = maintenance_interval_s
  let maybe_run_maintenance = maybe_run_maintenance
end
