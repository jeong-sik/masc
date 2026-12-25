open Masc

let () = Mirage_crypto_rng_unix.use_default ()

(* Install production workspace hooks for verification and metrics tests. *)
let () = Workspace_metric_hooks.install ()

let verification_id_for_task config task_id =
  match
    Workspace.get_tasks_raw config
    |> List.find_opt (fun (task : Masc_domain.task) -> String.equal task.id task_id)
  with
  | Some
      { task_status = Masc_domain.AwaitingVerification { verification_id; _ }; _ } ->
    verification_id
  | Some _ -> Alcotest.failf "task %s is not awaiting verification" task_id
  | None -> Alcotest.failf "task %s not found" task_id

let transition_done_r config ~agent_name ~task_id ~notes =
  let evidence_notes =
    if String.equal (String.trim notes) ""
    then "test completion evidence"
    else notes
  in
  match
    Workspace.get_tasks_raw config
    |> List.find_opt (fun (task : Masc_domain.task) -> String.equal task.id task_id)
  with
  | Some { task_status = Masc_domain.Done _; _ } ->
    Workspace.transition_task_r config ~agent_name ~task_id
      ~action:Masc_domain.Done_action
      ~notes:evidence_notes ()
  | Some _ | None ->
    (match
       Workspace.transition_task_r config ~agent_name ~task_id
         ~action:Masc_domain.Submit_for_verification ~notes:evidence_notes ()
     with
     | Error _ as error -> error
     | Ok _ ->
       (* No peer-keeper claim: the verdict comes from a completion authority. *)
       Workspace.commit_verdict_r
         config
         ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
         ~verdict:Masc_domain.Verdict_approved
         ~task_id
         ~verification_id:(verification_id_for_task config task_id)
         ~notes:("verified: " ^ evidence_notes)
         ()
       |> Result.map (fun (o : Workspace.transition_outcome) -> o.Workspace.message))

let backlog_recovery_path config =
  Workspace.backlog_path config ^ ".last-good"

let workspace_config tmp_dir =
  Masc_test_deps.adopt_workspace tmp_dir;
  Workspace.default_config tmp_dir

let with_test_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e

let with_memory_test_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "masc_mem_test_%d_%d" (Unix.getpid ()) (int_of_float (Unix.gettimeofday () *. 1000.))) in
  Unix.mkdir tmp_dir 0o755;
  let backend_config : Backend_types.config = {
    base_path = Filename.concat tmp_dir Common.masc_dirname;
    node_id = "test-node";
  } in
  let memory_backend = Backend.Memory.create () in
  let config : Workspace_utils.config = {
    base_path = tmp_dir;
    workspace_path = tmp_dir;
    lock_expiry_minutes = 30;
    backend_config;
    backend = Workspace_utils.Memory memory_backend;
  } in
  let _ = Workspace.init config ~agent_name:(Some "claude") in
  try
    f config;
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir
  with e ->
    let _ = Workspace.reset config in
    Unix.rmdir tmp_dir;
    raise e

(* ============================================================ *)
(* Message Edge Cases                                           *)
(* ============================================================ *)

(* ============================================================ *)
(* Stress Tests (Simulated)                                     *)
(* ============================================================ *)

(* ============================================================ *)
(* Portal Advanced Tests                                        *)
(* ============================================================ *)



(* ============================================================ *)
(* Security Tests (v2.1) - XSS Prevention                       *)
(* ============================================================ *)

(* === Board Admin Tests === *)

let test_agent_a = "agent-test-alpha"

let find_task config task_id =
  Workspace.get_tasks_raw config
  |> List.find_opt (fun (t : Masc_domain.task) -> String.equal t.id task_id)

(* What deleting an agent from the dashboard leaves: no record and no name. *)
let delete_agent config ~agent_name =
  let name = Workspace.resolve_agent_name config agent_name in
  ignore
    (Workspace.update_state config (fun state ->
       { state with
         active_agents =
           List.filter (fun active -> not (String.equal active name)) state.active_agents
       }));
  Workspace_utils_ops.delete_path config
    (Filename.concat (Workspace.agents_dir config) (name ^ ".json"))
;;

let keeper_meta_for_self_filter agent_name =
  let json =
    `Assoc
      [ ("name", `String agent_name)
      ; ("trace_id", `String "trace-self-filter")
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("keeper_meta_for_self_filter failed: " ^ err)

(* === Idle loop stop signal tests === *)

(* #26123 stopped the runtime choosing the agent's next tool, and the prose
   "STOP calling keeper_tasks_list" went with it. The listing states what is
   there and leaves the next call to the caller; the sibling test below already
   reads the typed variant for an empty claim pool. Assert the fact and assert
   the prescription stays out, so re-adding it fails here. *)
(* An absent backlog and a malformed one demand different operator actions, so
   the read must not report the first as the second (#29562). *)

let temp_workspace_dir () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_backlog_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000000.)))
  in
  Unix.mkdir dir 0o755;
  dir

let with_one_worker_pool f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let tmp_dir = temp_workspace_dir () in
  let config = workspace_config tmp_dir in
  let _ = Workspace.init config ~agent_name:None in
  Fun.protect
    ~finally:(fun () ->
      ignore (Workspace.reset config);
      Unix.rmdir tmp_dir)
    (fun () ->
      Eio.Switch.run (fun sw ->
        let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
        let previous = Domain_pool_ref.get () in
        Domain_pool_ref.set pool;
        Fun.protect
          ~finally:(fun () ->
            match previous with
            | None -> Domain_pool_ref.clear_for_tests ()
            | Some pool -> Domain_pool_ref.set pool)
          (fun () -> f ~clock:(Eio.Stdenv.clock env) pool config)))
