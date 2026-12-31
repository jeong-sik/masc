let warn_report_issues (report : Tool_blob_sweep.report) =
  (match report.unclassified with
   | [] -> ()
   | names ->
     Log.Server.warn "tool blob sweep: %d unclassified entries, nothing deleted: %s"
       (List.length names) (String.concat ", " names));
  (match report.foreign_files with
   | [] -> ()
   | paths ->
     Log.Server.warn
       "tool blob sweep: %d file(s) no day store wrote; every stored result they name is kept: %s"
       (List.length paths) (String.concat ", " paths));
  (match report.malformed_warnings with
   | [] -> ()
   | warnings ->
     let blocking, harmless =
       List.partition Tool_blob_maintenance.blocks_deletion warnings
     in
     let naming_none, pinned =
       List.partition
         (function
           | Tool_blob_maintenance.Names_no_stored_blob _ -> true
           | Tool_blob_maintenance.Pinned_legacy_blob_ref _
           | Tool_blob_maintenance.Unpinnable_malformed_blob_ref _ -> false)
         harmless
     in
     (* What stopped the deletion comes first, so the sample shows it. *)
     let sample =
       blocking @ pinned @ naming_none
       |> List.filteri (fun idx _ -> idx < 5)
       |> List.map Tool_blob_maintenance.malformed_reference_warning_to_string
       |> String.concat "; "
     in
     Log.Server.warn
       "tool blob sweep: %d malformed legacy blob ref(s) (pinned=%d naming_no_stored_blob=%d unpinnable=%d%s): %s"
       (List.length warnings)
       (List.length pinned)
       (List.length naming_none)
       (List.length blocking)
       (if blocking = [] then "" else ", nothing deleted")
       sample)
;;

(* The window that prunes the tool-call log: a result no record names is not
   kept longer than the record of the call that made it. *)
let unused_seconds () =
  float_of_int (Env_config_runtime_services.Maintenance.jsonl_retention_days ())
  *. Masc_time_constants.day
;;

(* The scan parses every durable consumer. [Systhread_host] runs it on the
   host domain's thread, so the main domain keeps serving requests; the
   caller's own systhread would hold the main domain's lock while it parses.
   Each part of the deletion is a call of its own, so a shutdown waits for one
   part and not for all of them. *)
let sweep_once ~base_path =
  match
    Systhread_host.run ~label:"tool-blob-sweep" (fun () ->
      Tool_blob_sweep.scan
        ~unused_seconds:(unused_seconds ())
        ~base_path
        ~scope:Server_tool_blob_scope.scope)
  with
  | Ok (report, unused) ->
    Log.Server.info "tool blob sweep: %s" (Tool_blob_sweep.report_to_string report);
    warn_report_issues report;
    let deletion =
      Seq.fold_left
        (fun total part ->
           Tool_blob_sweep.add_deletion total
             (Systhread_host.run ~label:"tool-blob-delete" part))
        Tool_blob_sweep.nothing_deleted
        (Tool_blob_sweep.delete unused)
    in
    if deletion.failures > 0
    then
      Log.Server.warn "tool blob sweep: %s" (Tool_blob_sweep.deletion_to_string deletion)
    else
      Log.Server.info "tool blob sweep: %s" (Tool_blob_sweep.deletion_to_string deletion)
  | Error error ->
    Log.Server.warn "tool blob sweep deleted nothing: %s"
      (Tool_blob_sweep.error_to_string error)
;;

let sweep ~base_path =
  match sweep_once ~base_path with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
    (* The loop outlives one sweep: a raised one is logged like a failed one,
       and the next attempt follows the marker as usual. *)
    Log.Server.warn "tool blob sweep raised: %s" (Printexc.to_string exn)
;;

let start ~sw ~clock ~(config : Workspace.config) =
  let base_path = config.base_path in
  let day = Masc_time_constants.day in
  Server_bootstrap_loops_fiber.fork_logged_fiber ~sw
    ~on_error:(Server_bootstrap_loops_fiber.log_server_fiber_crash "tool_blob_sweep")
    (fun () ->
       (* [scanned] is true right after a scan. A scan that still leaves the
          schedule [Due] wrote no marker, so the next attempt waits a day
          instead of opening another scan at once. *)
       let rec tick ~scanned =
         let now = Time_compat.now () in
         match Tool_blob_sweep.schedule ~base_path ~now with
         | Ok Tool_blob_sweep.Due ->
           if scanned
           then (
             Log.Server.warn "tool blob sweep: no scan marker after a scan; next attempt in a day";
             Eio.Time.sleep clock day;
             tick ~scanned:false)
           else (
             sweep ~base_path;
             tick ~scanned:true)
         | Ok (Tool_blob_sweep.Next_at at) ->
           Eio.Time.sleep clock (Float.max 0.0 (at -. now));
           tick ~scanned:false
         | Error error ->
           Log.Server.warn "tool blob sweep schedule unreadable: %s; next attempt in a day"
             (Tool_blob_sweep.error_to_string error);
           Eio.Time.sleep clock day;
           tick ~scanned:false
       in
       tick ~scanned:false)
;;
