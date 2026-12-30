open Masc

let () = Mirage_crypto_rng_unix.use_default ()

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

(* Gives [f] a new workspace with the agent "claude" bound. [pooled] gives the
   test a worker domain. *)
let with_test_env ?(pooled = false) f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  if pooled
  then
    Domain_pool_ref.set
      (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests
  @@ fun () ->
  Workspace.with_scratch_config ~fs
  @@ fun config ->
  ignore (Workspace.init config ~agent_name:(Some "claude"));
  f config
;;

let find_agent_name_by_prefix config prefix =
  match
    List.find_opt
      (fun (agent : Masc_domain.agent) -> String.starts_with ~prefix agent.name)
      (Workspace.get_agents_raw config)
  with
  | Some agent -> agent.name
  | None -> Alcotest.failf "agent with prefix %s not found" prefix
;;

let ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
;;

let claim config ~agent_name task_id =
  ignore (ok (Workspace.claim_task_r config ~agent_name ~task_id ()))
;;

let cancel ?reason config ~agent_name task_id =
  Workspace.transition_task_r config ~agent_name ~task_id ~action:Masc_domain.Cancel
    ?reason ()
;;

(* The holder submits the work, and an operator approves it: a Keeper is not a
   verifier. *)
let complete config ~agent_name task_id =
  ignore
    (ok
       (Workspace.transition_task_r config ~agent_name ~task_id
          ~action:Masc_domain.Submit_for_verification ~notes:"test completion evidence"
          ()));
  ignore
    (ok
       (Workspace.commit_verdict_r config
          ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
          ~verdict:Masc_domain.Verdict_approved ~task_id
          ~verification_id:(verification_id_for_task config task_id)
          ~notes:"verified" ()))
;;

let write_tasks config tasks =
  (* [write_backlog] stamps version/last_updated at the commit point. *)
  let backlog = Workspace.read_backlog config in
  Workspace.write_backlog config { backlog with tasks }
;;

let task_by_id config task_id =
  match
    List.find_opt
      (fun (t : Masc_domain.task) -> String.equal t.id task_id)
      (Workspace.get_tasks_raw config)
  with
  | Some task -> task
  | None -> Alcotest.failf "%s not found" task_id
;;

let update_task config task_id f =
  let backlog = Workspace.read_backlog config in
  let tasks =
    List.map
      (fun (t : Masc_domain.task) ->
         if String.equal t.id task_id then f t else t)
      backlog.tasks
  in
  write_tasks config tasks
;;

(* Well before any [days]-based cutoff so [is_old] is true for these tasks. *)
let gc_ancient_ts = "2020-01-01T00:00:00Z"

let gc_make_task ~id ~created_at ~status : Masc_domain.task =
  { id
  ; title = "GC " ^ id
  ; description = ""
  ; task_status = status
  ; priority = 1
  ; files = []
  ; created_at
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; handoff_context = None
  ; cycle_count = 0
  ; released_rejection_verification_id = None
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

(* A test that seeds the archive wants the seed to have landed. *)
let append_archive config tasks =
  match Workspace.append_archive_tasks config tasks with
  | Ok () -> ()
  | Error detail -> Alcotest.fail ("seeding the archive failed: " ^ detail)
;;

let gc_done_task id =
  gc_make_task
    ~id
    ~created_at:gc_ancient_ts
    ~status:
      (Masc_domain.Done
         { assignee = "claude"; completed_at = gc_ancient_ts; notes = None })
;;

let archive_file config = Workspace_utils_paths_backend.archive_path config

let archive_rows config =
  match Yojson.Safe.from_string (Fs_compat.load_file (archive_file config)) with
  | `Assoc fields ->
    (match List.assoc_opt "tasks" fields with
     | Some (`List rows) -> rows
     | Some _ | None -> Alcotest.fail "the archive lost its tasks list")
  | _ -> Alcotest.fail "the archive is not an object"
;;

(* The ids in the archive, in the order of its rows. No archive holds none. *)
let archive_ids config =
  match Workspace_utils_ops.read_json_doc config (archive_file config) with
  | Ok None -> []
  | Ok (Some json) ->
    Yojson.Safe.Util.(
      json |> member "tasks" |> to_list |> List.map (fun row -> row |> member "id" |> to_string))
  | Error error -> Alcotest.fail (Workspace_utils_ops.json_doc_error_to_string error)
;;

(* The single archive row with [id], decoded as the Task it has to be. *)
let archived_task config id =
  match
    List.filter (fun row -> Json_util.get_string row "id" = Some id) (archive_rows config)
  with
  | [ row ] ->
    (match Masc_domain.task_of_yojson row with
     | Ok task -> task
     | Error detail ->
       Alcotest.fail (id ^ " is in the archive but does not decode: " ^ detail))
  | rows ->
    Alcotest.fail
      (Printf.sprintf "%s: expected one archive row, found %d" id (List.length rows))
;;
