(** A task that never started records no metric row. *)

open Alcotest

module Tool_task = Masc.Task.Tool
module Workspace = Masc.Workspace

(* ============================================================
   Test environment helpers
   ============================================================ *)

let make_test_dir () =
  let unique_id = Printf.sprintf "masc_errlog_%d_%d"
    (Unix.getpid ())
    (int_of_float (Unix.gettimeofday () *. 1_000_000.)) in
  Filename.concat (Filename.get_temp_dir_name ()) unique_id

let rec rm_rf path =
  if Sys.file_exists path then begin
    if Sys.is_directory path then begin
      Array.iter (fun name -> rm_rf (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end else
      Unix.unlink path
  end

let with_test_workspace f =
  let dir = make_test_dir () in
  Unix.mkdir dir 0o755;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config dir in
  let _ = Workspace.init config ~agent_name:(Some "test-agent") in
  Fun.protect
    ~finally:(fun () -> (try let _ = Workspace.reset config in () with _ -> ()); rm_rf dir)
    (fun () -> f config)

(* A Todo task carries no start time, so cancelling it has no duration to
   report. [now () -. 60.0] used to stand in, and [Metrics_store_eio] averages
   [completed_at -. started_at], so the row landed as a real one-minute task
   (#29355). No start means no row. *)
let test_task_metric_is_not_recorded_without_a_real_start () =
  with_test_workspace @@ fun config ->
  ignore (Workspace.init config ~agent_name:(Some "test-agent"));
  ignore
    (Masc_test_deps.add_task config ~title:"never claimed" ~priority:1
       ~description:"cancelled straight from Todo");
  let recorded = ref 0 in
  let previous = Atomic.get Workspace_hooks.record_task_metric_fn in
  Atomic.set
    Workspace_hooks.record_task_metric_fn
    (fun _config ~agent_id:_ ~task_id:_ ~started_at:_ ~completed_at:_ ~terminal:_
      ~error_message:_ ~collaborators:_ ~handoff_from:_ ~handoff_to:_ ->
      incr recorded);
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.record_task_metric_fn previous)
    (fun () ->
       let ctx : Tool_task.context = { config; agent_name = "test-agent"; sw = None } in
       let args =
         `Assoc
           [ ("task_id", `String "task-001")
           ; ("action", `String "cancel")
           ; ("reason", `String "no work was started")
           ]
       in
       ignore (Tool_task.handle_transition ~tool_name:"test_tool" ~start_time:(Tool_timing.start ()) ctx args);
       check int "no metric row for a Todo task with no start time" 0 !recorded)
;;

(* ============================================================
   Test runner
   ============================================================ *)

let () =
  run "Error logging coverage (PR #466)" [
    "tool_task", [
      test_case "no metric row without a real start time"
        `Quick test_task_metric_is_not_recorded_without_a_real_start;
    ];
  ]
