open Alcotest
open Masc
module Code = Keeper_code_progress
let ( let* ) = Result.bind

let ok = function Ok value -> value | Error detail -> fail detail
let git ?(name="maker") root args =
  Repo_git.run_git ~cwd:root
    ~env:["GIT_AUTHOR_NAME",name;"GIT_COMMITTER_NAME",name;
      "GIT_AUTHOR_EMAIL","fixture@example.test";"GIT_COMMITTER_EMAIL","fixture@example.test"]
    args |> ok
let with_repo f =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let previous_eio = Eio_context.snapshot_state () in
  Eio.Switch.on_release sw (fun () -> Eio_context.restore_state previous_eio);
  Masc_test_deps.init_eio_clock ~sw env;
  (* The production PR reader runs curl. Its Eio process manager must yield
     while the loopback provider, on this same loop, handles the request. *)
  Process_eio.init ~cwd_default:env#cwd ~proc_mgr:env#process_mgr ~clock:env#clock;
  Eio.Switch.on_release sw Process_eio.reset_for_testing;
  Fs_compat.set_fs env#fs;
  let root = Filename.temp_dir "code-progress-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree root);
  ignore (git root ["init";"-b";"work"]);
  Fs_compat.save_file (Filename.concat root "code.txt") "baseline\n";
  ignore (git root ["add";"code.txt"]);
  ignore (git ~name:"fixture" root ["commit";"-m";"baseline"]);
  f ~sw env root
let write_commit ?(name="maker") root content =
  Fs_compat.save_file (Filename.concat root "code.txt") content;
  ignore (git root ["add";"code.txt"]);
  ignore (git ~name root ["commit";"-m";"change"])
let observe root f = Code.For_testing.observe_host ~root ~keeper_name:"maker" ~before:f
let count label expected result = check int label expected (List.length result.Code.outputs)

let test_real_commit () = with_repo @@ fun ~sw:_ _env root ->
  let result = observe root (fun () -> write_commit root "new code\n") in
  count "new authored tree counts without Task or Board" 1 result;
  check bool "all Git reads resolved" true (result.unresolved=[]);
  count "same tree does not count again" 0 (observe root (fun () -> ()))

let test_no_content () = with_repo @@ fun ~sw:_ _env root ->
  count "empty commit has no content progress" 0
    (observe root (fun () -> ignore (git root ["commit";"--allow-empty";"-m";"empty"])));
  count "amending only the message has no content progress" 0
    (observe root (fun () -> ignore (git root ["commit";"--amend";"--allow-empty";"-m";"renamed"])));
  count "uncommitted code is not a commit output" 0
    (observe root (fun () -> Fs_compat.save_file (Filename.concat root "code.txt") "dirty\n"))

let test_author_range () = with_repo @@ fun ~sw:_ _env root ->
  let other = observe root (fun () -> write_commit ~name:"someone-else" root "foreign\n") in
  count "foreign content is not attributed" 0 other;
  check bool "foreign content was observed without personal attribution" true (other.unresolved=[]);
  let both = observe root (fun () ->
    write_commit root "maker's content\n";
    write_commit ~name:"someone-else" root "maker's content\nforeign addition\n") in
  count "a later foreign commit does not hide the Keeper's commit" 1 both;
  ignore (git root ["checkout";"-b";"foreign-input"]);
  write_commit ~name:"someone-else" root "content to integrate\n";
  ignore (git root ["checkout";"work"]);
  count "authored merge with new content is integration output" 1
    (observe root (fun () -> ignore (git root ["merge";"--no-ff";"foreign-input";"-m";"integrate work"])))

let test_known_branch_switch_and_new_branch () = with_repo @@ fun ~sw:_ _env root ->
  ignore (git root ["checkout";"-b";"already-existing"]);
  write_commit root "existing branch content\n";
  ignore (git root ["checkout";"work"]);
  count "switching to an existing authored branch is not new output" 0
    (observe root (fun () -> ignore (git root ["checkout";"already-existing"])));
  count "a branch created and committed during the turn is output" 1
    (observe root (fun () ->
      ignore (git root ["checkout";"-b";"new-work"]);
      write_commit root "new branch output\n"));
  let result = observe root (fun () ->
    ignore (git root ["commit";"--allow-empty";"-m";"empty maker commit"]);
    write_commit ~name:"someone-else" root "foreign change after empty commit\n") in
  count "empty Keeper commit does not adopt foreign content" 0 result

let test_unreadable () = with_repo @@ fun ~sw:_ _env root ->
  let result = observe root (fun () -> Unix.rename (Filename.concat root ".git") (Filename.concat root "lost-git")) in
  count "vanished Git authority is not output" 0 result;
  check bool "vanished checkout is explicitly unresolved" true (result.unresolved <> [])

let work head : Code.work_ref = {
  repository_id="repo";repository_url="https://github.com/base/repo";
  head_repository_url="https://github.com/fork/repo";branch="work";head;
}
let pull_json head tree = `Assoc [
  "url",`String "https://github.com/base/repo/pull/7";
  "title",`String "Publish unchanged work";"body",`String "Evidence for review";"isDraft",`Bool true;
  "createdAt",`String "2026-12-11T00:00:00Z";"updatedAt",`String "2026-12-11T00:00:00Z";"state",`String "OPEN";
  "headRefName",`String "work";"headRefOid",`String head;
  "commits",`Assoc ["nodes",`List [`Assoc ["commit",`Assoc ["oid",`String head;"tree",`Assoc ["oid",`String tree]]]]];
  "headRepository",`Assoc ["url",`String "https://github.com/fork/repo"]]
let response nodes = `Assoc ["data",`Assoc ["repository",`Assoc [
  "url",`String "https://github.com/base/repo";
  "pullRequests",`Assoc [
    "pageInfo",`Assoc ["hasNextPage",`Bool false;"endCursor",`Null];
    "nodes",`List nodes]]]]
let test_real_pr_only_provider () = with_repo @@ fun ~sw env root ->
  let head = match git root ["rev-parse";"HEAD"] with [head] -> head | _ -> fail "head" in
  let git_value refspec = match git root ["rev-parse"; refspec] with [value] -> value | _ -> fail refspec in
  let advertised_head = ref head and advertised_tree = ref (git_value "HEAD^{tree}") in
  let published = ref false in
  let requests = ref 0 in
  let phase = ref "OPEN" in
  let server = Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
    (Exact_output_fixture.Reply_with (fun _ body ->
      incr requests;
      let json = Yojson.Safe.from_string body in
      let owner = Yojson.Safe.Util.(json |> member "variables" |> member "owner" |> to_string) in
      check string "fresh baseline reads the admitted repository" "base" owner;
      check string "provider read is scoped to the admitted branch" "work"
        Yojson.Safe.Util.(json |> member "variables" |> member "branch" |> to_string);
      let row = match pull_json !advertised_head !advertised_tree with `Assoc fields -> `Assoc (("state",`String !phase)::List.remove_assoc "state" fields) | _ -> assert false in
      `OK,Yojson.Safe.to_string (response (if !published then [row] else [])))) in
  let github ~repository_id =
    check string "registered repository" "repo" repository_id;
    Ok {Lane_addon_records.owner="base";name="repo";post=(fun body ->
      let* result = Server_repository_pulls.default_http_post ~url:server.base_url ~token:"fixture-only" ~body in
      if result.status <> 200 then Error "fixture provider rejected request"
      else Ok (Yojson.Safe.from_string result.body))} in
  let read work =
    let rows = Server_keeper_code_progress.read ~github work |> ok in
    Ok rows in
  let before = read (work head) in
  let git_result = observe root (fun () -> published := true) in
  let after = read (work head) in
  count "PR publication changes no Git content" 0 git_result;
  count "actual provider PR-only response is new external work" 1 (Code.compare_pulls ~work:(work head) ~before ~after);
  check int "two fresh HTTP reads, no stale poll" 2 !requests;
  count "unchanged fresh PR content does not repeat" 0 (Code.compare_pulls ~work:(work head) ~before:after
    ~after:(read (work head)));
  check int "unchanged comparison still made a fresh request" 3 !requests;
  phase := "MERGED";
  let merged = read (work head) in
  count "merging a draft is new external work without code changes" 1
    (Code.compare_pulls ~work:(work head) ~before:after ~after:merged);
  phase := "CLOSED";
  let closed = read (work head) in
  count "a PR opened and closed between observations is observable" 1
    (Code.compare_pulls ~work:(work head) ~before ~after:closed);
  phase := "OPEN";
  count "reopening a closed PR is a semantic transition" 1
    (Code.compare_pulls ~work:(work head) ~before:closed ~after:(read (work head)));
  let rows = ok after in
  let unrelated = List.map (fun (pull : Code.pull) -> {pull with head_repository_url=Some "https://github.com/other/repo"}) rows in
  let unresolved = Code.compare_pulls ~work:(work head) ~before ~after:(Ok unrelated) in
  count "same branch/head in another repository cannot correlate" 0 unresolved;
  check bool "unrelated PRs do not create an obligation" true (unresolved.unresolved=[]);
  let publish_head () =
    advertised_head := git_value "HEAD";
    advertised_tree := git_value "HEAD^{tree}";
    read (work !advertised_head) in
  ignore (git root ["commit";"--amend";"-m";"message only, same tree"]);
  let amended = publish_head () in
  check bool "the provider identifies a different exact commit" true (!advertised_head <> head);
  let unchanged = Code.compare_pulls ~work:(work !advertised_head) ~before:after ~after:amended in
  count "an amend with the same Git tree and PR metadata carries no new work" 0 unchanged;
  check bool "the matching tree resolves the observation" true (unchanged.unresolved = []);
  write_commit root "new content sent to the PR\n";
  let updated = publish_head () in
  count "a changed published Git tree is new input" 1
    (Code.compare_pulls ~work:(work !advertised_head) ~before:amended ~after:updated);
  let unreadable_tree = List.map (fun (row:Code.pull) -> {row with head_tree=None}) (ok updated) in
  let uncertain = Code.compare_pulls ~work:(work !advertised_head) ~before:amended ~after:(Ok unreadable_tree) in
  count "a new hash with unreadable content creates no progress credit" 0 uncertain;
  check bool "an unreadable changed head is retained as unknown" true (uncertain.unresolved <> []);
  let missing = Code.compare_pulls ~work:(work head) ~before ~after:(Error "provider unreadable") in
  count "provider failure is not unchanged or new work" 0 missing;
  check bool "provider failure remains explicit" true (missing.unresolved <> [])

let runtime_ok = function Ok value -> value | Error error -> fail (Patchbay_runtime.emit_error_to_string error)

type subscribed_output = Git_commits | Pull_publication

let install_publication_fixture ~sw ~net ~clock ~base_path ~repository =
  let repo_head refspec = match git repository ["rev-parse"; refspec] with
    | [value] -> value | _ -> fail ("missing Git revision " ^ refspec) in
  let head = repo_head "HEAD" and tree = repo_head "HEAD^{tree}" in
  let scope = work head in
  ignore (git repository ["remote"; "set-url"; "origin"; scope.head_repository_url]);
  ignore (git repository ["remote"; "add"; "upstream"; scope.repository_url]);
  let entry : Repo_manager_types.repository = {
    id=scope.repository_id; name="repo"; url=scope.repository_url; local_path=repository;
    aliases=[]; default_branch="main"; keepers=[]; status=Active; auto_sync=false;
    sync_interval=0; created_at=0L; updated_at=0L } in
  Repo_store.save_all ~base_path [entry] |> ok;
  let published_at = ref None in
  let server = Exact_output_fixture.start_server ~sw ~net ~clock
      (Exact_output_fixture.Reply_with (fun _ _ ->
        let nodes = match !published_at, pull_json head tree with
          | None, _ -> []
          | Some date, `Assoc fields ->
              let fields = List.remove_assoc "updatedAt" (List.remove_assoc "createdAt" fields) in
              [`Assoc (("createdAt", `String date) :: ("updatedAt", `String date) :: fields)]
          | Some _, _ -> fail "fixture PR must be an object" in
        `OK, Yojson.Safe.to_string (response nodes))) in
  let github ~repository_id =
    check string "reader selected the registered repository" scope.repository_id repository_id;
    Ok { Lane_addon_records.owner="base"; name="repo"; post=(fun body ->
      let* reply = Server_repository_pulls.default_http_post ~url:server.base_url
          ~token:"fixture-only" ~body in
      if reply.status = 200 then Ok (Yojson.Safe.from_string reply.body)
      else Error "fixture PR reader rejected the request") } in
  Code.install_pull_reader (fun ~config:_ -> Code.Read_pulls (Server_keeper_code_progress.read ~github));
  Eio.Switch.on_release sw Server_keeper_code_progress.install;
  (fun () -> published_at := Some (Masc_domain.iso8601_of_unix_seconds (Time_compat.now ())))

let test_subscribed_tool output () = with_repo @@ fun ~sw env base_path ->
  Masc_test_rbac_fixture.with_fixture ~base_path
    ~operator_keepers:["maker";"reviewer";"downstream";"idle-observer"] @@ fun accounts ->
  Masc_test_deps.with_process_env "MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE" (Some "true") @@ fun () ->
  Masc_test_deps.with_process_env "MASC_CONFIG_DIR" (Some accounts.config_dir) @@ fun () ->
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name",`String "maker";"trace_id",`String "code-tool-fixture"]) |> ok in
  Keeper_meta_store.replace_snapshot config meta |> ok;
  let repository = Keeper_sandbox.host_root_abs_of_meta ~config meta in
  Fs_compat.mkdir_p repository;
  ignore (git repository ["init";"-b";"work"]);
  Fs_compat.save_file (Filename.concat repository "code.txt") "baseline\n";
  ignore (git repository ["add";"code.txt"]);
  ignore (git ~name:"fixture" repository ["commit";"-m";"baseline"]);
  ignore (git repository ["remote";"add";"origin";"https://github.com/example/ordinary-git-checkout"]);
  Server_keeper_code_progress.install ();
  let publish, extra_cable = match output with
    | Git_commits -> None, ""
    | Pull_publication ->
        Some (install_publication_fixture ~sw ~net:env#net ~clock:env#clock ~base_path ~repository),
        "\n[[cables]]\nid=\"pr-review\"\nfrom=\"tool:fixture_execute.out.succeeded\"\nto=\"keeper:reviewer.in.inbox\"\nwake=\"now\"\nwhen=\"any\"\n" in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let groups = Filename.concat config_root "groups" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  Fs_compat.mkdir_p groups;
  Fs_compat.mkdir_p keepers;
  Fs_compat.save_file (Filename.concat groups "builders.toml")
    "[group]\nname=\"Builders\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  Fs_compat.save_file (Filename.concat keepers "maker.toml")
    "[keeper]\nname=\"maker\"\ngroup=\"builders\"\ninstructions=\"fixture\"\nsandbox_profile=\"docker\"\nsandbox_image=\"base\"\n";
  if Option.is_some publish then
    Fs_compat.save_file (Filename.concat keepers "reviewer.toml")
      "[keeper]\nname=\"reviewer\"\ninstructions=\"Review the recorded PR\"\nsandbox_profile=\"docker\"\nsandbox_image=\"base\"\n";
  (* A normal Keeper turn starts from the effective declared profile, and
     the tool sampler re-reads that same authority before attributing work. *)
  let meta = match Keeper_meta_store.read_effective_meta_presence config "maker" |> ok with
    | Keeper_meta_store.Meta_present meta -> meta
    | Meta_absent -> fail "source Keeper is absent before tool execution"
    | Meta_not_current detail -> fail detail in
  let patches = Filename.concat config_root "patches" in
  Fs_compat.mkdir_p patches;
  Fs_compat.save_file (Filename.concat patches "code-tool.toml")
    ("[patch]\nname=\"code tool\"\nenabled=true\noperator_authority=false\n\n\
     [[cables]]\nid=\"entry\"\nfrom=\"domain:tasks.out.task_submitted\"\nto=\"keeper:maker.in.inbox\"\nwake=\"now\"\nwhen=\"any\"\n\
     [[cables]]\nid=\"code\"\nfrom=\"tool:fixture_execute.out.succeeded\"\nto=\"keeper:downstream.in.inbox\"\nwake=\"carry\"\nwhen=\"any\"\n\n\
     [[cables]]\nid=\"idle-code\"\nfrom=\"group:builders.out.all_idle\"\nto=\"keeper:idle-observer.in.inbox\"\nwake=\"carry\"\nwhen=\"any\"\n" ^ extra_cable);
  Patchbay_runtime.register_active_config config;
  Patchbay_runtime.install ();
  let previous_eio = Eio_context.snapshot_state () in
  Eio.Switch.on_release sw (fun () -> Eio_context.restore_state previous_eio);
  Eio_context.set_switch sw;
  let input = Patchbay_producer.envelope (Task_moved {
      event_id="code-work";task_id="work";move=Submitted;goal_ids=[];revision_digest="input";actor=Some "operator"}) in
  ignore (Patchbay_runtime.emit_trigger ~config input |> runtime_ok);
  let requests = (Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> ok).schedules in
  List.iter (fun (request:Schedule_domain.schedule_request) ->
    let occurrence_id = Schedule_occurrence_id.make ~schedule_instance_id:request.schedule_instance_id
        ~schedule_id:request.schedule_id ~due_at:request.due_at
        ~payload_digest:(Schedule_domain.payload_digest request.payload) |> Schedule_occurrence_id.to_string in
    let _,stimulus = Server_schedule_consumers.keeper_wake_stimulus_for_occurrence ~request ~occurrence_id
        ~due_at:request.due_at ~arrived_at:(Time_compat.now ()) |> ok in
    match Keeper_registry_event_queue.enqueue_stimulus_durable_result ~base_path "maker" stimulus with
    | Stimulus_enqueued -> ()
    | Stimulus_already_present | Stimulus_shutdown_reserved _ | Stimulus_storage_error _ -> fail "source admission failed") requests;
  let selections = Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name:"maker" |> ok in
  let batch = Keeper_heartbeat_source_batch.of_selections selections in
  let batch,_ = Keeper_heartbeat_source_batch.validate ~diagnostic:None
      ~standing:(fun selection -> Keeper_event_queue_persistence.admitted_selection_standing_result ~base_path ~keeper_name:"maker" ~selection) batch |> ok in
  Patchbay_runtime.with_turn_causality ~keeper_name:"maker" (fun () ->
    let started,_ = Patchbay_runtime.on_keeper_turn_started_with_sources ~config ~keeper_name:"maker"
        ~turn:(Ids.Turn_ref.make ~trace_id:"code-tool-fixture" ~absolute_turn:1)
        (Keeper_heartbeat_source_batch.selections batch) in
    check bool "actual selected source is active" true (Patchbay_runtime.started_by_active_cable started);
    let observed = Code.begin_turn ~config ~meta started in
    let carry = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"downstream" |> ok in
    let read_rows () = if not (Sys.file_exists carry) then [] else
      Yojson.Safe.Util.(Yojson.Safe.from_file carry |> member "items" |> to_list) in
    let call change =
      Dispatch_caller.with_keeper "maker" (fun () ->
        let result = Tool_dispatch.guarded_external_dispatch ~name:"fixture_execute"
            ~schema:(`Assoc ["type",`String "object"]) ~args:(`Assoc [])
            ~handler:(fun ~name ~args:_ ->
              change ();
              Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ()) () in
        check bool "actual tool dispatch completed" true (Tool_result.is_success result)) in
    let await_count count =
      Eio.Time.with_timeout_exn env#clock 10. (fun () ->
        while List.length (read_rows ()) < count do Eio.Fiber.yield () done) in
    let roots row = Yojson.Safe.Util.member "causes" row |> Patchbay_engine.causal_roots_of_yojson |> ok in
    match publish with
    | Some publish ->
      let head () = git repository ["rev-parse"; "HEAD"] in
      let original_head = head () in
      let pull_id = "https://github.com/base/repo/pull/7" in
      let is_pull (root:Patchbay_signal.causal_root) = root.root_event_id = pull_id in
      call (fun () -> ());
      await_count 1;
      check bool "empty tool carries no PR result" false
        (List.exists is_pull (roots (List.hd (read_rows ()))));
      call publish;
      await_count 2;
      check (list string) "publication leaves Git completely unchanged" original_head (head ());
      let received = List.filter is_pull (roots (List.nth (read_rows ()) 1)) in
      let revision = match received with
        | [root] -> root.revision_digest | _ -> fail "PR-only result missing from the downstream cable" in
      let reviewer_received () =
        let schedules = Schedule_store.read_state_result config |> Result.map_error Schedule_store.read_error_to_string |> ok in
        List.exists (fun request -> match Schedule_payload_projection.patchbay_wake_receipt request |> ok with
          | Some receipt when receipt.primary.ref_cable_id = "pr-review" ->
              List.exists (fun (root:Patchbay_signal.causal_root) ->
                is_pull root && root.revision_digest = revision) receipt.event.causes
          | _ -> false) schedules.schedules in
      Eio.Time.with_timeout_exn env#clock 10. (fun () ->
        while not (reviewer_received ()) do Eio.Fiber.yield () done);
      check int "PR-only work is delivered without a source hold" 0
        (List.length (Patchbay_runtime.pending_code_sources ~config |> runtime_ok));
      Patchbay_runtime.on_keeper_turn_finished_with ~config ~keeper_name:"maker" ~started:(Some started)
        ~outcome:None ~publish:(Code.close_turn ~config observed)
    | None ->
    call (fun () -> write_commit repository "first code output\n");
    await_count 1;
    let first = List.hd (read_rows ()) |> roots in
    let tree = match git repository ["rev-parse";"HEAD^{tree}"] with [tree] -> tree | _ -> fail "tree" in
    check bool "downstream sees actual Git revision before any turn close" true
      (List.exists (fun (root:Patchbay_signal.causal_root) -> root.revision_digest=tree) first);
    call (fun () -> ());
    await_count 2;
    check int "a Git-only checkout with no declared PR reader creates no evidence hold" 0
      (List.length (Patchbay_runtime.pending_code_sources ~config |> runtime_ok));
    let second = List.nth (read_rows ()) 1 |> roots in
    check (list string) "another pulse preserves the same code root identity"
      (List.filter_map (fun (root:Patchbay_signal.causal_root) -> if root.revision_digest=tree then Some root.root_event_id else None) first)
      (List.filter_map (fun (root:Patchbay_signal.causal_root) -> if root.revision_digest=tree then Some root.root_event_id else None) second);
    call (fun () -> write_commit repository "second code output\n");
    await_count 3;
    let tree2 = match git repository ["rev-parse";"HEAD^{tree}"] with [tree] -> tree | _ -> fail "tree" in
    let third = List.nth (read_rows ()) 2 |> roots in
    check bool "a second commit in one turn is sampled" true
      (List.exists (fun (root:Patchbay_signal.causal_root) -> root.revision_digest=tree2) third);
    let old_head = match git repository ["rev-parse";"HEAD"] with [head] -> head | _ -> fail "head" in
    let object_path = Filename.concat repository
        (".git/objects/" ^ String.sub old_head 0 2 ^ "/" ^ String.sub old_head 2 (String.length old_head-2)) in
    let saved_object = Filename.concat base_path "temporarily-unreadable-commit" in
    call (fun () ->
      write_commit repository "output recovered after lineage read failure\n";
      Unix.rename object_path saved_object);
    let pending () = Patchbay_runtime.pending_code_sources ~config |> runtime_ok in
    check int "the actual tool fact waits for unreadable commit lineage" 1 (List.length (pending ()));
    check int "unknown output has not reached the downstream carry" 3 (List.length (read_rows ()));
    check bool "the immutable source can be retried" true
      (match (List.hd (pending ())).source.status with
       | Patchbay_code_obligation.Waiting_on_source _ -> true
       | Unattestable _ -> false);
    Unix.rename saved_object object_path;
    Code.install_recovery ();
    Patchbay_runtime.retry_pending_deliveries ~config |> runtime_ok;
    await_count 4;
    let recovered_tree = match git repository ["rev-parse";"HEAD^{tree}"] with [tree] -> tree | _ -> fail "tree" in
    check bool "recovery observes the actual frozen Git output" true
      (List.exists (fun (root:Patchbay_signal.causal_root) -> root.revision_digest=recovered_tree)
        (List.nth (read_rows ()) 3 |> roots));
    check int "successful read discharges that exact source obligation" 0 (List.length (pending ()));
    Patchbay_runtime.on_keeper_turn_finished_with ~config ~keeper_name:"maker" ~started:(Some started)
      ~outcome:None ~publish:(Code.close_turn ~config observed);
    let idle_carry = Patchbay_runtime.carry_file_path ~config_root ~keeper_name:"idle-observer" |> ok in
    Eio.Time.with_timeout_exn env#clock 10. (fun () ->
      while not (Sys.file_exists idle_carry) do Eio.Fiber.yield () done);
    let idle_rows = Yojson.Safe.Util.(Yojson.Safe.from_file idle_carry |> member "items" |> to_list) in
    check bool "group all-idle receives the actual admitted code-bearing close" true
      (List.exists (fun (root:Patchbay_signal.causal_root) -> root.revision_digest=recovered_tree)
        (List.hd idle_rows |> roots)))

let test_durable_obligation_and_atomic_discharge () = with_repo @@ fun ~sw _env base_path ->
  let previous_eio = Eio_context.snapshot_state () in
  Eio.Switch.on_release sw (fun () -> Eio_context.restore_state previous_eio);
  Eio_context.set_switch sw;
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let event = Patchbay_producer.envelope (Tool_settled {event_id="tool-fixed";tool_name="fixture_execute";outcome=Succeeded;actor=Some "maker"}) in
  let descriptor : Patchbay_code_obligation.descriptor = {
    keeper_name="maker";turn_ref="turn-fixed";began_at=10.;ended_at=11.;
    baseline_unknown=[];git=[];pulls=[]} in
  let source : Patchbay_code_obligation.t = {descriptor;status=Waiting_on_source [Source_unreadable "reader offline"]} in
  let closed : Patchbay_runtime.closed_turn = {observed_at=11.;event;profile_group=None;required_task=Some 1;required_board=[];required_measurements=[]} in
  Patchbay_runtime.park_code_source ~config closed source |> runtime_ok;
  let response = Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~query:"{ patchbay { codeSourceHolds { eventId turnRef keeperName state reasons } } }" () in
  let holds = Yojson.Safe.Util.(Yojson.Safe.from_string response.body |> member "data" |> member "patchbay" |> member "codeSourceHolds" |> to_list) in
  check int "the actual query exposes an unresolved source" 1 (List.length holds);
  check string "unknown is not reported as empty or stalled" "WAITING_ON_SOURCE"
    Yojson.Safe.Util.(List.hd holds |> member "state" |> to_string);
  let rows () = Patchbay_runtime.pending_code_sources ~config |> runtime_ok in
  let row = match rows () with [row] -> row | _ -> fail "one durable source obligation" in
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let file = Patchbay_runtime.state_file_path ~config_root in
  let read_state () = Yojson.Safe.from_file file |> Patchbay_engine.state_of_yojson |> ok in
  check int "restart decoder retains source obligation" 1 (List.length (Patchbay_engine.pending_code_sources (read_state ())));
  let independent = Patchbay_producer.envelope (Keeper_turn_closed {event_id="independent";keeper_name="other"}) in
  let state = Patchbay_engine.enqueue_source (read_state ()) ~now:12. ~owner:Owner_in_backlog independent in
  Fs_compat.save_file_atomic file (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson state)) |> ok;
  check bool "unknown does not occupy the source FIFO" true
    (Option.fold ~none:false ~some:(fun (source:Patchbay_engine.pending_source) -> source.envelope.event_id="independent")
      (Patchbay_engine.first_source (read_state ())));
  Patchbay_runtime.resolve_code_source ~config ~expected:row (Code_waiting [Source_unreadable "still offline"]) |> runtime_ok;
  check int "transient failure remains durable" 1 (List.length (rows ()));
  let current = List.hd (rows ()) in
  let proof : Patchbay_signal.causal_root = {root_event_id="actual-output";revision_digest="actual-revision";visits=[]} in
  Patchbay_runtime.resolve_code_source ~config ~expected:current (Code_produced [proof]) |> runtime_ok;
  let state = read_state () in
  check int "resolved source is discharged" 0 (List.length (Patchbay_engine.pending_code_sources state));
  let first = Option.get (Patchbay_engine.first_source state) in
  let state = Option.get (Patchbay_engine.take_source state first.sequence) in
  let released = Option.get (Patchbay_engine.first_source state) in
  check string "exact original event is queued after independent input" "tool-fixed" released.envelope.event_id;
  check bool "source preserves its originating Task fence" true
    (released.order=Patchbay_engine.Follows_task 1);
  check bool "code recovery cannot overtake the committing Task input" true
    (Patchbay_engine.first_ready_source state=None);
  check (float 0.) "original observed time is preserved" 11. released.observed_at;
  check bool "new evidence travels with the recovered fact" true (List.mem proof released.envelope.causes);
  Patchbay_runtime.resolve_code_source ~config ~expected:current (Code_produced [proof]) |> runtime_ok;
  check int "stale retry cannot republish discharged evidence" 0 (List.length (rows ()))

let parked_board_inputs () =
  let module E = Patchbay_engine in
  let turn = Ids.Turn_ref.make ~trace_id:"parked-board" ~absolute_turn:1 in
  let witness digit : Board_work_ref.t =
    let id = Board_types.Comment_id.of_string ("c-" ^ String.make 32 digit) |> Result.get_ok in
    {target=Comment id; producer="maker"; turn; revision="draft"} in
  let refused = witness 'a' and accepted = witness 'b' in
  let other = {refused with revision="other"} in
  let prior : Patchbay_signal.causal_root =
    {root_event_id="original"; revision_digest="prior"; visits=[]} in
  let descriptor : Patchbay_code_obligation.descriptor =
    {keeper_name="maker";turn_ref=Ids.Turn_ref.to_string turn;began_at=10.;ended_at=11.;
     baseline_unknown=[];git=[];pulls=[]} in
  let row source_event_id required_board : E.pending_code_source =
    let envelope = Patchbay_producer.envelope (Tool_settled
      {event_id=source_event_id; tool_name="fixture_execute"; outcome=Succeeded; actor=Some "maker"}) in
    {source_event_id;observed_at=11.;required_task=Some 7;required_measurements=[];required_board;
     envelope={envelope with causes=[prior]};
     source={descriptor;status=Waiting_on_source [Source_unreadable "offline"]}} in
  refused, accepted, other, row

let test_board_settlement_while_code_is_parked () =
  let module E = Patchbay_engine in
  let refused, accepted, other, row = parked_board_inputs () in
  let reload state = E.state_to_yojson state |> E.state_of_yojson |> ok in
  let parked = row "parked" [refused;accepted] and unrelated = row "other" [other] in
  let state = E.park_code_source (E.park_code_source E.empty_state parked) unrelated |> reload in
  check bool "parked tools alone retain their exact Board dependencies" true
    (E.board_witnesses state = List.sort Stdlib.compare [refused;accepted;other]);
  let get state source_event_id = E.find_code_source state ~source_event_id |> Option.get in
  let state = E.resolve_board_witness state refused ~confirmed:false |> reload in
  check bool "a refusal adds no work and keeps the code obligation" true
    (get state "parked" = {parked with required_board=[accepted]});
  let state = E.resolve_board_witness state accepted ~confirmed:true |> reload in
  let root : Patchbay_signal.causal_root = {root_event_id=Board_work_ref.event_id accepted;
    revision_digest=accepted.revision; visits=[]} in
  let envelope = {parked.envelope with causes=List.sort Stdlib.compare (root :: parked.envelope.causes)} in
  check bool "a confirmation carries its root alongside earlier work" true
    (get state "parked" = {parked with required_board=[];envelope});
  check bool "same comment at another revision is still pending" true
    (get state "other" = unrelated && E.board_witnesses state = [other]);
  check bool "replaying a settlement cannot add a second root" true
    (E.resolve_board_witness state accepted ~confirmed:true == state)

let test_code_proof_survives_board_settlement () = with_repo @@ fun ~sw:_ _env base_path ->
  let module E = Patchbay_engine in
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  Fs_compat.mkdir_p config_root;
  let file = Patchbay_runtime.state_file_path ~config_root in
  let read () = Yojson.Safe.from_file file |> E.state_of_yojson |> ok in
  let save row =
    let state = E.park_code_source E.empty_state row in
    Fs_compat.save_file_atomic_strict file (Yojson.Safe.to_string (E.state_to_yojson state)) |> ok in
  let refused, accepted, other, row = parked_board_inputs () in
  let expected = row "tool" [refused;accepted;other] in
  let apply result = Patchbay_runtime.resolve_code_source ~config ~expected result |> runtime_ok in
  let proof : Patchbay_signal.causal_root =
    {root_event_id="pull-7";revision_digest="observed-before-close";visits=[]} in
  (* The provider read started with [expected]. Both Board decisions reach
     the engine before that read can return its result. *)
  let state = E.park_code_source E.empty_state expected in
  let state = E.resolve_board_witness state refused ~confirmed:false in
  let state = E.resolve_board_witness state accepted ~confirmed:true in
  let current = E.find_code_source state ~source_event_id:"tool" |> Option.get in
  let changed = {current with source={current.source with status=Waiting_on_source
      [Source_unreadable "new observation"]}} in
  save changed;
  apply (Code_produced [proof]);
  check bool "a new code status rejects stale proof" true (E.pending_code_sources (read ()) = [changed]);
  let unrelated = {current with envelope={current.envelope with causes=[proof]}} in
  save unrelated;
  apply (Code_produced [proof]);
  check bool "an unrelated edit to the causal roots rejects stale proof" true
    (E.pending_code_sources (read ()) = [unrelated]);
  save current;
  apply (Code_unattestable [Baseline_unattestable "old failure"]);
  check bool "stale failure cannot undo Board progress" true (E.pending_code_sources (read ()) = [current]);
  apply (Code_produced [proof]);
  let released = match E.first_source (read ()) with
    | Some source -> source | None -> fail "discarded an in-window PR observation" in
  check bool "unrelated work stays pending" true (released.required_board = [other]);
  check bool "only confirmed Board work and actual code join the original input" true
    (released.envelope.causes = Patchbay_signal.merge_causal_roots (proof :: current.envelope.causes))

let test_recovered_idle_waits_for_the_same_commits_as_close () =
  with_repo @@ fun ~sw _env base_path ->
  let previous = Eio_context.snapshot_state () in
  Eio.Switch.on_release sw (fun () -> Eio_context.restore_state previous);
  Eio_context.set_switch sw;
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  let root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let groups = Filename.concat root "groups" in
  let patches = Filename.concat root "patches" in
  List.iter Fs_compat.mkdir_p [keepers; groups; patches];
  Fs_compat.save_file (Filename.concat groups "builders.toml") "[group]\nname=\"Builders\"\n";
  Fs_compat.save_file (Filename.concat keepers "maker.toml")
    "[keeper]\nname=\"maker\"\ngroup=\"builders\"\ninstructions=\"Build\"\n";
  Fs_compat.save_file (Filename.concat patches "idle.toml")
    "[patch]\nname=\"Idle\"\n[[cables]]\nid=\"idle\"\nfrom=\"group:builders.out.all_idle\"\nto=\"keeper:watch.in.inbox\"\nwake=\"carry\"\n";
  let turn = Ids.Turn_ref.make ~trace_id:"recovered-commit" ~absolute_turn:1 in
  let turn_ref = Ids.Turn_ref.to_string turn in
  let post = Result.get_ok (Board_types.Post_id.of_string ("p-" ^ String.make 32 'a')) in
  let witness : Board_work_ref.t = {target=Post post; producer="maker"; turn; revision="content"} in
  let measurement : Patchbay_causes.Measurement.t =
    {measurement_id=String.make 32 'b';goal_id="goal-work";keeper="maker";turn;revision="reading";prior_roots=[];store_revision=18} in
  let event = Patchbay_producer.envelope (Keeper_turn_closed {event_id=turn_ref; keeper_name="maker"}) in
  let closed : Patchbay_runtime.closed_turn = {observed_at=11.; event; profile_group=None; required_task=Some 7; required_board=[witness];
      required_measurements=[measurement]} in
  let descriptor : Patchbay_code_obligation.descriptor = {keeper_name="maker"; turn_ref;
    began_at=10.; ended_at=11.; baseline_unknown=[]; git=[]; pulls=[]} in
  Patchbay_runtime.park_code_source ~config closed {descriptor; status=Waiting_on_source [Source_unreadable "offline"]} |> runtime_ok;
  let row = Patchbay_runtime.pending_code_sources ~config |> runtime_ok |> List.hd in
  Patchbay_runtime.resolve_code_source ~config ~expected:row Code_proven_empty |> runtime_ok;
  let raw = Yojson.Safe.from_file (Patchbay_runtime.state_file_path ~config_root:root) in
  let restored = Patchbay_engine.state_of_yojson raw |> ok in
  let open Yojson.Safe.Util in
  let rows = Patchbay_engine.state_to_yojson restored |> member "pending_sources" |> to_list in
  check (list string) "both events remain pending after restarting the state reader"
    ["group_all_idle"; "turn_closed"]
    (List.map (fun src -> src |> member "envelope" |> member "fact" |> member "kind" |> to_string) rows |> List.sort String.compare);
  List.iter (fun src ->
    check int "both events wait for the captured Task revision" 7 (src |> member "order" |> member "revision" |> to_int);
    check bool "both events retain the identical Board work reference" true
      (src |> member "required_board" |> to_list = [Board_work_ref.to_yojson witness]);
    Alcotest.(check bool) "the same exact Goal witness gates close and its group idle" true
      (src |> member "required_measurements" |> to_list = [Patchbay_causes.Measurement.to_yojson measurement])) rows

let () = Alcotest.run "Keeper code progress" ["outputs",[
  test_case "subscribed tool sees code before close" `Quick (test_subscribed_tool Git_commits);
  test_case "PR-only work reaches the carry and the active review cable" `Quick (test_subscribed_tool Pull_publication);
  test_case "recovered idle waits for the close Task and Board commits" `Quick test_recovered_idle_waits_for_the_same_commits_as_close;
  test_case "Board settlement preserves parked code obligations" `Quick test_board_settlement_while_code_is_parked;
  test_case "in-flight PR proof survives only Board settlement" `Quick test_code_proof_survives_board_settlement;
  test_case "durable unknown and atomic recovery" `Quick test_durable_obligation_and_atomic_discharge;
  test_case "real commit-only output" `Quick test_real_commit;
  test_case "empty/amend/dirty is not committed output" `Quick test_no_content;
  test_case "all new commits, exact Keeper identity" `Quick test_author_range;
  test_case "new branch versus an existing branch switch" `Quick test_known_branch_switch_and_new_branch;
  test_case "unavailable checkout is unknown" `Quick test_unreadable;
  test_case "real PR-only HTTP response without code change" `Quick test_real_pr_only_provider;
]]
