open Masc
open Test_workspace_tasks_fixture

let test_status_hides_stale_agent_current_task_without_writing () =
  (
    with_test_env (fun config ->
      let agent_name =
        match Workspace.get_agents_raw config with
        | [ agent ] -> agent.Masc_domain.name
        | _ -> Alcotest.fail "expected exactly one bound agent"
      in
      let _ =
        Masc_test_deps.add_task config ~title:"Awaiting verifier" ~priority:1 ~description:""
      in
      claim config ~agent_name "task-001";
      (match
         Workspace.transition_task_r
           config
           ~agent_name
           ~task_id:"task-001"
           ~action:Masc_domain.Submit_for_verification
           ~notes:"verification setup notes"
           ()
       with
       | Ok _ -> ()
       | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
      let agent_file =
        Filename.concat
          (Workspace.agents_dir config)
          (Workspace.safe_filename agent_name ^ ".json")
      in
      let stale_agent =
        match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
        | Ok agent ->
          { agent with status = Masc_domain.Busy; current_task = Some "task-001" }
        | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
      in
      Workspace.write_json config agent_file (Masc_domain.agent_to_yojson stale_agent);
      let output = Workspace.status config in
      Alcotest.(check bool)
        "status renders stale task as idle"
        true
        (String_util.contains_substring output (Printf.sprintf "%s → idle" agent_name));
      let agent_after =
        match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
        | Ok agent -> agent
        | Error msg -> Alcotest.fail ("agent parse failed after status: " ^ msg)
      in
      Alcotest.(check (option string))
        "status read does not clear stale current_task"
        (Some "task-001")
        agent_after.current_task;
      Alcotest.(check string)
        "status read does not reset stored status"
        "busy"
        (Masc_domain.agent_status_to_string agent_after.status)))
;;

let remove_agent_files config =
  let dir = Workspace.agents_dir config in
  if Sys.file_exists dir
  then
    Sys.readdir dir
    |> Array.iter (fun name ->
      if Filename.check_suffix name ".json" then Sys.remove (Filename.concat dir name))
;;

let runtime_agent ?(status = Masc_domain.Active) name : Masc_domain.agent =
  let now = Masc_domain.now_iso () in
  let meta : Masc_domain.agent_meta =
    { session_id = "runtime-hook:" ^ name
    ; agent_type = "keeper"
    ; pid = None
    ; hostname = None
    ; tty = None
    ; parent_task = None
    ; keeper_name = Some name
    ; keeper_id = None
    }
  in
  { id = None
  ; name
  ; agent_type = "keeper"
  ; status
  ; capabilities = []
  ; current_task = None
  ; session_bound_at = now
  ; last_seen = now
  ; meta = Some meta
  }
;;

let test_get_active_agents_falls_back_to_state_when_agent_files_missing () =
  with_test_env (fun config ->
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with active_agents = [ "keeper-albini-agent"; ""; "keeper-albini-agent" ] };
    remove_agent_files config;
    let agents = Workspace.get_active_agents config in
    match agents with
    | [ agent ] ->
      Alcotest.(check string) "agent name" "keeper-albini-agent" agent.name;
      Alcotest.(check string) "agent type" "workspace-state" agent.agent_type;
      Alcotest.(check string)
        "agent status"
        "active"
        (Masc_domain.agent_status_to_string agent.status);
      (match agent.meta with
       | Some meta ->
         Alcotest.(check string)
           "synthetic session id"
           "workspace-state:keeper-albini-agent"
           meta.session_id
       | None -> Alcotest.fail "expected synthetic agent meta")
    | _ -> Alcotest.failf "expected one state-backed agent, got %d" (List.length agents))
;;

let test_get_active_agents_merges_state_with_file_backed_agents () =
  with_test_env (fun config ->
    let file_agent =
      match Workspace.get_active_agents config with
      | [ agent ] -> agent
      | agents -> Alcotest.failf "expected one file-backed agent, got %d" (List.length agents)
    in
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with
        active_agents =
          [ file_agent.name
          ; "keeper-state-only-agent"
          ; ""
          ; "keeper-state-only-agent"
          ]
      };
    let agents = Workspace.get_active_agents config in
    let names = List.map (fun (agent : Masc_domain.agent) -> agent.name) agents in
    Alcotest.(check bool)
      "keeps file-backed agent"
      true
      (List.exists (String.equal file_agent.name) names);
    Alcotest.(check bool)
      "adds state-only agent"
      true
      (List.exists (String.equal "keeper-state-only-agent") names);
    Alcotest.(check int) "deduped active agents" 2 (List.length agents);
    let output = Workspace.status config in
    Alcotest.(check bool)
      "direct status includes state-only agent"
      true
      (String_util.contains_substring output "keeper-state-only-agent → idle"))
;;

(* A roster read that fails answers with an empty list, which is the same
   answer as "nobody is up". Before this the difference lived only in a log
   line, so a status screen showed a short roster and said nothing. *)
let test_roster_read_failure_is_reported_beside_the_roster () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun _ ->
          failwith "roster source is down");
        let agents, failures = Workspace.get_active_agents_observed config in
        Alcotest.(check bool)
          "the read that failed is named"
          true
          (List.exists
             (fun failure -> String_util.contains_substring failure "roster source is down")
             failures);
        Alcotest.(check bool)
          "the sources that answered still answer"
          true
          (List.exists
             (fun (agent : Masc_domain.agent) ->
                String.starts_with ~prefix:"claude" agent.name)
             agents);
        Atomic.set Workspace_hooks.runtime_agents_fn (fun _ -> []);
        let _, no_failures = Workspace.get_active_agents_observed config in
        Alcotest.(check (list string))
          "an empty roster that did not fail names nothing"
          []
          no_failures)
    )
;;

(* A keeper surface refuses two different things with one sentence: a keeper
   that is gone, and a name that was never a keeper. The reader acts
   differently on each — the first is worth looking for, the second is not. *)
let test_refusal_says_whether_the_name_is_an_agent () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun hook_config ->
          if String.equal hook_config.base_path config.base_path
          then [ runtime_agent "an-agent-not-a-keeper" ]
          else []);
        let agent_detail =
          Masc.Keeper_turn_setup.keeper_absent_detail
            ~config
            "an-agent-not-a-keeper"
        in
        Alcotest.(check bool)
          "a name the roster knows is named as an agent"
          true
          (String_util.contains_substring agent_detail "is an agent, not a keeper");
        let unknown_detail =
          Masc.Keeper_turn_setup.keeper_absent_detail
            ~config
            "nobody-knows-this-name"
        in
        Alcotest.(check bool)
          "a name nobody knows stays a keeper that was not found"
          true
          (String_util.contains_substring unknown_detail "keeper not found");
        Alcotest.(check bool)
          "and it is not called an agent"
          false
          (String_util.contains_substring unknown_detail "is an agent"))
    )
;;

(* A refusal for a name that is no keeper lists the keepers the surface would
   have accepted, so the caller's next call names one of them. *)
let test_absent_roster_clause_is_empty_without_names () =
  Alcotest.(check string)
    "no registered keeper, no clause: the refusal reads as it did"
    ""
    (Masc.Keeper_turn_setup.absent_roster_clause [])
;;

let test_absent_roster_clause_sorts_and_drops_repeats () =
  Alcotest.(check string)
    "names come sorted and once each"
    "; registered keepers: alpha, beta, gamma"
    (Masc.Keeper_turn_setup.absent_roster_clause [ "gamma"; "alpha"; "beta"; "alpha" ])
;;

let test_absent_roster_clause_stops_at_the_limit_and_counts_the_rest () =
  let limit = Masc.Keeper_turn_setup.absent_roster_name_limit in
  let names = List.init (limit + 5) (fun index -> Printf.sprintf "keeper-%03d" index) in
  let clause = Masc.Keeper_turn_setup.absent_roster_clause names in
  Alcotest.(check bool)
    "the last name that fits is listed"
    true
    (String_util.contains_substring clause (Printf.sprintf "keeper-%03d" (limit - 1)));
  Alcotest.(check bool)
    "the first name past the limit is not"
    false
    (String_util.contains_substring clause (Printf.sprintf "keeper-%03d" limit));
  Alcotest.(check bool)
    "the clause says how many were left out and where the rest are"
    true
    (String_util.contains_substring clause "(+5 more, masc_keeper_list lists them all)");
  let exactly_limit = List.init limit (fun index -> Printf.sprintf "keeper-%03d" index) in
  Alcotest.(check bool)
    "a roster of exactly the limit says nothing was left out"
    false
    (String_util.contains_substring (Masc.Keeper_turn_setup.absent_roster_clause exactly_limit) "more")
;;

let test_get_active_agents_filters_inactive_runtime_agents () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.runtime_agents_fn in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.runtime_agents_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.runtime_agents_fn (fun hook_config ->
          if String.equal hook_config.base_path config.base_path
          then
            [ runtime_agent "keeper-runtime-active-agent"
            ; runtime_agent ~status:Masc_domain.Inactive "keeper-runtime-inactive-agent"
            ]
          else []);
        let agents = Workspace.get_active_agents config in
        let names = List.map (fun (agent : Masc_domain.agent) -> agent.name) agents in
        Alcotest.(check bool)
          "keeps active runtime agent"
          true
          (List.exists (String.equal "keeper-runtime-active-agent") names);
        Alcotest.(check bool)
          "filters inactive runtime agent"
          false
          (List.exists (String.equal "keeper-runtime-inactive-agent") names);
        let output = Workspace.status config in
        Alcotest.(check bool)
          "direct status hides inactive runtime agent"
          false
          (String_util.contains_substring output "keeper-runtime-inactive-agent")))
;;

let suites =
  [ ( "agents beside the tasks"
    , [ Alcotest.test_case
            "hides stale current_task on read without writing"
            `Quick
            test_status_hides_stale_agent_current_task_without_writing
      ; Alcotest.test_case
            "get active agents falls back to state"
            `Quick
            test_get_active_agents_falls_back_to_state_when_agent_files_missing
      ; Alcotest.test_case
            "get active agents merges state and file-backed"
            `Quick
            test_get_active_agents_merges_state_with_file_backed_agents
      ; Alcotest.test_case
            "get active agents filters inactive runtime agents"
            `Quick
            test_get_active_agents_filters_inactive_runtime_agents
      ; Alcotest.test_case
            "a roster read that failed is named beside the roster"
            `Quick
            test_roster_read_failure_is_reported_beside_the_roster
      ; Alcotest.test_case
            "refusal says whether the name is an agent"
            `Quick
            test_refusal_says_whether_the_name_is_an_agent
      ; Alcotest.test_case
            "refusal roster is empty without names"
            `Quick
            test_absent_roster_clause_is_empty_without_names
      ; Alcotest.test_case
            "refusal roster sorts and drops repeats"
            `Quick
            test_absent_roster_clause_sorts_and_drops_repeats
      ; Alcotest.test_case
            "refusal roster stops at the limit and counts the rest"
            `Quick
            test_absent_roster_clause_stops_at_the_limit_and_counts_the_rest
      ] )
  ]
