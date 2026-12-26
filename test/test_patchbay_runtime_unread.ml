open Test_patchbay_runtime_fixture

module Patchbay_kept_sources = Masc.Patchbay_kept_sources

(* A source that writes its cursor must be able to distinguish a
   settled shortage from an incomplete roster. Observe both sides of
   recovery, including a second pass after the cursor moved. *)
let test_group_outbox fault () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups = Filename.concat config_root "groups" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let group = Filename.concat groups "reviewers.toml" in
  let member name = Filename.concat keepers (name ^ ".toml") in
  let write_group () =
    write_raw group "[group]\nname=\"Reviewers\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" in
  let declare name =
    write_raw (member name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n" name) in
  let port, names = match fault with
    | `Quorum -> "quorum:2", ["rev-a"; "rev-b"]
    | `Member | `Group | `Directory | `Keepers -> "dispatch_one", ["rev-a"] in
  write_group ();
  List.iter declare names;
  write_carry_patch ~config_root ~name:"await-review"
    [ carry_cable ~id:"c-review" ~from:"domain:tasks.out.task_submitted"
        ~to_:("group:reviewers.in." ^ port) ];
  let obstruct path =
    let saved = path ^ ".saved" in
    Unix.rename path saved;
    write_raw path "";
    fun () -> Unix.unlink path; Unix.rename saved path in
  let restore = match fault with
    | `Directory -> obstruct groups
    | `Keepers -> obstruct keepers
    | `Group -> write_raw group "[group\n"; write_group
    | `Member | `Quorum -> write_raw (member "rev-a") "[keeper\n"; fun () -> declare "rev-a" in
  let pending () =
    Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  Fun.protect ~finally:restore (fun () ->
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"await-review" ()) ());
    Alcotest.(check bool) "the Task still owns its submission" true (pending ());
    List.iter (fun name -> Alcotest.(check int) "no partial assignment" 0
      (List.length (queued_events ~config name))) names);
  with_installed_runtime ~config (fun () ->
    Patchbay_kept_sources.recover_sources ~config;
    Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "the Task source advanced" false (pending ());
  List.iter (fun name -> Alcotest.(check int) "each member holds one event" 1
    (List.length (queued_events ~config name))) names

(* Losing a producer declaration must not make the sending jack
   disappear, nor make an unread gate a closed gate. *)
let test_indirect_membership stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group = Filename.concat (Filename.concat config_root "groups") "builders.toml" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let member = Filename.concat keepers "builder-a.toml" in
  let outsider = Filename.concat keepers "outsider.toml" in
  let restore () =
    write_raw group "[group]\nname=\"Builders\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
    write_raw member
      "[keeper]\nname=\"builder-a\"\ngroup=\"builders\"\ninstructions=\"build\"\n" in
  restore ();
  let from, gate, port = match stage with
    | `Idle -> "domain:tasks.out.task_submitted", "gate=\"group_has_idle:builders\"\n", "watcher"
    | `Group | `Declaration | `Unrelated | `Closed ->
        "group:builders.out.task_submitted",
        (if stage = `Closed then "gate=\"false\"\n" else ""), "lead" in
  let target = "keeper:" ^ port ^ ".in.inbox" in
  write_carry_patch ~config_root ~name:"indirect"
    [carry_cable ~id:"indirect" ~from ~to_:target ^ gate; task_carry_cable];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let rows name = List.length (queued_events ~config name) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "builder-a";
    (match stage with
     | `Group | `Idle -> write_raw group "[group\n"
     | `Declaration | `Closed -> write_raw member "[keeper\n"
     | `Unrelated -> write_raw outsider "[keeper\n");
    let actor = if stage = `Unrelated then "worker-1" else "builder-a" in
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:actor ~task_id:"indirect" ()) ());
    let waits = stage <> `Unrelated && stage <> `Closed in
    Alcotest.(check int) "independent cable delivered" 1 (rows "gamma");
    Alcotest.(check int) "no speculative delivery" 0 (rows port);
    Alcotest.(check bool) "only a possible delivery keeps the source" waits (pending ());
    restore ();
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "the source advanced" false (pending ());
    Alcotest.(check int) "independent recipient still holds one" 1 (rows "gamma");
    Alcotest.(check int) "the recovered cable delivered" (if waits then 1 else 0) (rows port))

(* An unread group file does not hide the files in the Keeper directory.
   A Keeper with a declaration outside this group cannot add a seat. *)
let test_group_capacity required () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group = Filename.concat (Filename.concat config_root "groups") "reviewers.toml" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let names = ["rev-a"; "rev-b"] in
  let declare name =
    write_raw (Filename.concat keepers (name ^ ".toml")) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"reviewers\"\ninstructions=\"review\"\n" name) in
  List.iter declare names;
  write_raw group "[group\n";
  write_carry_patch ~config_root ~name:"capacity"
    [carry_cable ~id:"review" ~from:"domain:tasks.out.task_submitted"
       ~to_:(Printf.sprintf "group:reviewers.in.quorum:%d" required);
     task_carry_cable];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let check_receipts count =
    Alcotest.(check int) "other cable holds exactly one" 1
      (List.length (queued_events ~config "gamma"));
    List.iter (fun name -> Alcotest.(check int) "group receipt" count
      (List.length (queued_events ~config name))) names in
  with_installed_runtime ~config (fun () ->
    publish_committed_move config
      (submitted_move ~agent_name:"worker-1" ~task_id:"capacity" ()) ());
  let enough = required = 2 in
  Alcotest.(check bool) "hold only a recoverable quorum" enough (pending ());
  check_receipts 0;
  write_raw group "[group]\nname=\"Reviewers\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
  Alcotest.(check bool) "recovery released the source" false (pending ());
  check_receipts (if enough then 1 else 0)

(* After reserving the only unread file for the sending group, it cannot
   provide an idle member of another group. An independent unread file can. *)
let test_idle_capacity stage () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let group id = Filename.concat (Filename.concat config_root "groups") (id ^ ".toml") in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let file name = Filename.concat keepers (name ^ ".toml") in
  let declare name gid =
    write_raw (file name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"%s\"\ninstructions=\"work\"\n" name gid) in
  let restore id =
    write_raw (group id) (Printf.sprintf
      "[group]\nname=\"%s\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" id) in
  restore "reviewers";
  restore "builders";
  let source, target, condition = match stage with
    | `Sender | `Other | `Utility ->
        write_raw (file "builder-a") "[keeper\n";
        if stage = `Other then write_raw (file "rev-a") "[keeper\n";
        "group:builders.out.task_submitted", "lead",
        "all(true,not(not(group_has_idle:reviewers)))"
    | `Empty | `Negative | `Absent ->
        write_raw (group "reviewers") "[group\n";
        if stage = `Absent then declare "rev-a" "reviewers";
        "domain:tasks.out.task_submitted", (if stage = `Absent then "nobody" else "lead"),
        (if stage = `Negative then "not(group_has_idle:reviewers)" else "group_has_idle:reviewers")
  in
  let to_ = "keeper:" ^ target ^ ".in.inbox" in
  let gate = Printf.sprintf "gate=\"%s\"\n" condition in
  let path = match stage with
    | `Absent | `Utility ->
        ["[[utilities]]\nid=\"check\"\nkind=\"gate\"\n" ^ gate;
         carry_cable ~id:"enter" ~from:source ~to_:"utility:check.in.trigger";
         carry_cable ~id:"leave" ~from:"utility:check.out.fire" ~to_]
    | `Sender | `Other | `Empty | `Negative ->
        [carry_cable ~id:"send" ~from:source ~to_ ^ gate] in
  write_carry_patch ~config_root ~name:"possible-idle" (path @ [task_carry_cable]);
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let count name = List.length (queued_events ~config name) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "rev-a";
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"builder-a" ~task_id:"possible-idle" ()) ());
    Alcotest.(check int) "independent receiver has this submission" 1 (count "gamma");
    Alcotest.(check bool) "a possible receiver can keep the source" (stage = `Other) (pending ());
    Alcotest.(check int) "only the negated empty condition is open"
      (if stage = `Negative then 1 else 0) (count target);
    restore "reviewers";
    declare "builder-a" "builders";
    if stage = `Other then declare "rev-a" "reviewers";
    with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "recovery released the source" false (pending ());
    Alcotest.(check int) "still one delivery" 1 (count "gamma");
    Alcotest.(check int) "an independent recovered member permits delivery"
      (if stage = `Other || stage = `Negative then 1 else 0) (count target))

(* Losing the directory hides a declared receiver, both before and after
   a cable becomes decidable. A retained Task must survive until repair. *)
let test_receiver_directory ~fault path () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let group = Filename.concat (Filename.concat config_root "groups") "builders.toml" in
  write_raw group "[group]\nname=\"Builders\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n";
  write_raw (Filename.concat keepers "builder-a.toml")
    "[keeper]\nname=\"builder-a\"\ngroup=\"builders\"\ninstructions=\"build\"\n";
  let from = match path with
    | `Group -> "group:builders.out.task_submitted"
    | `Direct | `Gate -> "domain:tasks.out.task_submitted" in
  let gate = if path = `Gate then "gate=\"group_has_idle:builders\"\n" else "" in
  write_carry_patch ~config_root ~name:"missing-directory"
    [carry_cable ~id:"to-lead" ~from ~to_:"keeper:lead.in.inbox" ^ gate];
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let queued () = List.length (queued_events ~config "lead") in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    register_running ~config "builder-a";
    let restore =
      match fault with
      | `Unsearchable ->
          let mode = (Unix.stat keepers).Unix.st_perm in
          Unix.chmod keepers 0o600;
          fun () -> Unix.chmod keepers mode
      | `Missing | `Replaced ->
          let saved = keepers ^ ".saved" in
          Unix.rename keepers saved;
          fun () ->
            if fault = `Replaced then Unix.unlink keepers;
            Unix.rename saved keepers
    in
    Fun.protect ~finally:restore (fun () ->
        (match fault with
         | `Unsearchable ->
             (* Privileged runners can still reach this file. *)
             (match Unix.stat (Filename.concat keepers "lead.toml") with
              | (_ : Unix.stats) -> Alcotest.skip ()
              | exception Unix.Unix_error (Unix.EACCES, _, _) -> ())
         | `Missing -> ()
         | `Replaced -> write_raw keepers "");
        with_installed_runtime ~config (fun () ->
          publish_committed_move config
            (submitted_move ~agent_name:"builder-a" ~task_id:"directory" ()) ());
        Alcotest.(check bool) "the directory cannot prove absence" true (pending ());
        Alcotest.(check int) "no speculative queue" 0 (queued ()));
    with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config;
      Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "source passed after repair" false (pending ());
    Alcotest.(check int) "one recovered event" 1 (queued ()))

(* A declaration can fill an idle condition and a receiving seat in
   its own group. It cannot do both for different groups on one path. *)
let test_joint_capacity kind two_files () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups = Filename.concat config_root "groups" in
  let keepers = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  List.iter (fun id ->
    write_raw (Filename.concat groups (id ^ ".toml")) (Printf.sprintf
      "[group]\nname=\"%s\"\ndescription=\"\"\ninstructions=\"\"\ngoals=[]\n" id))
    ["builders"; "reviewers"];
  let path name = Filename.concat keepers (name ^ ".toml") in
  let declare name group =
    write_raw (path name) (Printf.sprintf
      "[keeper]\nname=\"%s\"\ngroup=\"%s\"\ninstructions=\"work\"\n" name group) in
  write_raw (path "builder-a") "[keeper\n";
  if two_files then write_raw (path "rev-a") "[keeper\n";
  if kind = `Quorum then declare "rev-b" "reviewers";
  let from = "domain:tasks.out.task_submitted" in
  let one = "group:reviewers.in.dispatch_one" in
  let fire to_ gate =
    carry_cable ~id:"review" ~from ~to_ ^ Printf.sprintf "gate=\"%s\"\n" gate in
  let idle = "group_has_idle:builders" in
  let cables, receivers = match kind with
    | `Dispatch -> [fire one idle], ["rev-a"]
    | `Nested ->
        [fire one ("not(all(not(" ^ idle ^ "),true))")], ["rev-a"]
    | `Alternative ->
        (* Either group can open the gate. Only the receiving group
           works when there is just one unread declaration. *)
        [fire one "not(all(not(group_has_idle:builders),not(group_has_idle:reviewers)))"],
        ["builder-a"]
    | `Quorum -> [fire "group:reviewers.in.quorum:2" idle], ["rev-a";"rev-b"]
    | `Reuse -> [fire "group:builders.in.dispatch_one" ("all(" ^ idle ^ "," ^ idle ^ ")")],
                ["builder-a"]
    | `Conflict -> [fire "keeper:lead.in.inbox" ("all(" ^ idle ^ ",not(" ^ idle ^ "))")],
                   ["lead"]
    | `Utility ->
        ["[[utilities]]\nid=\"other\"\nkind=\"gate\"\ngate=\"group_has_idle:reviewers\"\n";
         fire "utility:other.in.trigger" idle;
         carry_cable ~id:"after" ~from:"utility:other.out.fire" ~to_:"keeper:lead.in.inbox"],
        ["lead"]
    | `Inner ->
        ["[[utilities]]\nid=\"first\"\nkind=\"gate\"\ngate=\"group_has_idle:builders\"\n";
         carry_cable ~id:"before" ~from ~to_:"utility:first.in.trigger";
         carry_cable ~id:"after" ~from:"utility:first.out.fire" ~to_:one],
        ["rev-a"] in
  write_carry_patch ~config_root ~name:"joint" (cables @ [task_carry_cable]);
  let pending () = Option.is_some (Patchbay_task_input.head
      (Workspace_backlog.read_backlog config).Masc_domain.patchbay_task_inputs) in
  let count name = List.length (queued_events ~config name) in
  let expected = kind = `Reuse || kind = `Alternative || (kind <> `Conflict && two_files) in
  Fun.protect ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ()) (fun () ->
    List.iter (register_running ~config) ["builder-a";"rev-a"];
    with_installed_runtime ~config (fun () ->
      publish_committed_move config
        (submitted_move ~agent_name:"worker-1" ~task_id:"joint" ()) ());
    Alcotest.(check int) "other cable delivered" 1 (count "gamma");
    List.iter (fun name -> Alcotest.(check int) "no premature delivery" 0 (count name)) receivers;
    Alcotest.(check bool) "only jointly satisfiable seats wait" expected (pending ());
    declare "builder-a" (if kind = `Alternative then "reviewers" else "builders");
    if two_files then declare "rev-a" "reviewers";
    with_installed_runtime ~config (fun () ->
      Patchbay_kept_sources.recover_sources ~config;
      Patchbay_kept_sources.recover_sources ~config);
    Alcotest.(check bool) "source settled after recovery" false (pending ());
    Alcotest.(check int) "other cable still holds one" 1 (count "gamma");
    List.iter (fun name -> Alcotest.(check int) "each receiver holds one or none"
      (if expected then 1 else 0) (count name)) receivers)

let suites =
  [ ( "rows kept while a group or a Keeper is unread"
    , [ Alcotest.test_case
            "an event routed again reaches the member that took it" `Quick
            (test_group_replay `Queued)
      ; Alcotest.test_case "an unpublished receipt holds the group member after restart"
            `Quick (test_group_replay `Outbox)
      ; Alcotest.test_case "a published receipt holds the member across a day boundary"
            `Quick (test_group_replay `Ledger)
      ; Alcotest.test_case "an unread declaration cannot redirect a retry to another member"
            `Quick (test_group_replay `Unread_declaration)
      ; Alcotest.test_case "the file identity still holds the receipt after a name mismatch"
            `Quick (test_group_replay `Mismatched_name)
      ; Alcotest.test_case "a missing member reading keeps the submission"
            `Quick (test_group_outbox `Member)
      ; Alcotest.test_case "a possible quorum keeps the submission"
            `Quick (test_group_outbox `Quorum)
      ; Alcotest.test_case "an unread group keeps the submission"
            `Quick (test_group_outbox `Group)
      ; Alcotest.test_case "an unread groups directory keeps the submission"
            `Quick (test_group_outbox `Directory)
      ; Alcotest.test_case "an unavailable Keeper directory keeps the submission"
            `Quick (test_group_outbox `Keepers)
      ; Alcotest.test_case "a group file read failure at the sending jack"
            `Quick (test_indirect_membership `Group)
      ; Alcotest.test_case "a declaration read failure at the sending jack"
            `Quick (test_indirect_membership `Declaration)
      ; Alcotest.test_case "a closed gate rules out an uncertain source"
            `Quick (test_indirect_membership `Closed)
      ; Alcotest.test_case "a broken declaration for someone else cannot stop the source"
            `Quick (test_indirect_membership `Unrelated)
      ; Alcotest.test_case "an unread group gate keeps the submission"
            `Quick (test_indirect_membership `Idle)
      ; Alcotest.test_case "a broken group cannot acquire a third member"
            `Quick (test_group_capacity 3)
      ; Alcotest.test_case "its two known declarations can still form a quorum"
            `Quick (test_group_capacity 2)
      ; Alcotest.test_case "a sender cannot supply an idle Keeper in another group"
            `Quick (test_idle_capacity `Sender)
      ; Alcotest.test_case "the same source reservation reaches utility gates"
            `Quick (test_idle_capacity `Utility)
      ; Alcotest.test_case "an independent unread declaration leaves the gate possible"
            `Quick (test_idle_capacity `Other)
      ; Alcotest.test_case "the unread group has no possible idle member"
            `Quick (test_idle_capacity `Empty)
      ; Alcotest.test_case "the negation of an empty idle test is open"
            `Quick (test_idle_capacity `Negative)
      ; Alcotest.test_case "a missing direct receiver cannot hold a utility gate"
            `Quick (test_idle_capacity `Absent)
      ; Alcotest.test_case "Direct receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Direct)
      ; Alcotest.test_case "Gate receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Gate)
      ; Alcotest.test_case "Group receiver with a missing Keeper directory"
            `Quick (test_receiver_directory ~fault:`Missing `Group)
      ; Alcotest.test_case "Direct receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Direct)
      ; Alcotest.test_case "Gate receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Gate)
      ; Alcotest.test_case "Group receiver with a blocked Keeper directory"
            `Quick (test_receiver_directory ~fault:`Replaced `Group)
      ; Alcotest.test_case "Direct receiver behind an unsearchable Keeper directory"
            `Quick (test_receiver_directory ~fault:`Unsearchable `Direct)
      ; Alcotest.test_case "idle gate and dispatch with one unread file"
            `Quick (test_joint_capacity `Dispatch false)
      ; Alcotest.test_case "idle gate and dispatch with two unread files"
            `Quick (test_joint_capacity `Dispatch true)
      ; Alcotest.test_case "idle gate and quorum with one unread file"
            `Quick (test_joint_capacity `Quorum false)
      ; Alcotest.test_case "idle gate and quorum with two unread files"
            `Quick (test_joint_capacity `Quorum true)
      ; Alcotest.test_case "cable and utility idle conditions with one unread file"
            `Quick (test_joint_capacity `Utility false)
      ; Alcotest.test_case "cable and utility idle conditions with two unread files"
            `Quick (test_joint_capacity `Utility true)
      ; Alcotest.test_case "an unread utility and its group output with one unread file"
            `Quick (test_joint_capacity `Inner false)
      ; Alcotest.test_case "an unread utility and its group output with two unread files"
            `Quick (test_joint_capacity `Inner true)
      ; Alcotest.test_case "opposite idle conditions with two unread files"
            `Quick (test_joint_capacity `Conflict true)
      ; Alcotest.test_case "same group idle and receiving seat with one unread file"
            `Quick (test_joint_capacity `Reuse false)
      ; Alcotest.test_case "an equivalent nested idle test cannot double count"
            `Quick (test_joint_capacity `Nested false)
      ; Alcotest.test_case "two files can satisfy the nested test"
            `Quick (test_joint_capacity `Nested true)
      ; Alcotest.test_case "a feasible alternative keeps the original event"
            `Quick (test_joint_capacity `Alternative false)
      ] )
  ]
