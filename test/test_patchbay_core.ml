(* Where each wake the engine sent stands, as the runtime reads it from
   schedules and Keeper queues ([Patchbay_wake_guard.wake_fates]). A wake is
   a Keeper and a wake id. A [now] wake waits in its Keeper's queue and an
   [at_tick] wake waits for the tick that queues it. A turn takes what the
   queue holds. A wake the world never saw was never sent. *)
type wake_world = {
  scheduled : (string * string, unit) Hashtbl.t;
  queued : (string * string, unit) Hashtbl.t;
  taken : (string * string, unit) Hashtbl.t;
}

let wake_world () =
  {
    scheduled = Hashtbl.create 8;
    queued = Hashtbl.create 8;
    taken = Hashtbl.create 8;
  }

let world_fates w : Patchbay_wake_guard.wake_fates =
 fun ~keeper_name ~wake_id ->
  let key = (keeper_name, wake_id) in
  if Hashtbl.mem w.taken key then Patchbay_wake_guard.Wake_taken
  else if Hashtbl.mem w.queued key || Hashtbl.mem w.scheduled key then
    Patchbay_wake_guard.Wake_waits
  else Patchbay_wake_guard.Wake_never_sent

let world_sent w effects =
  List.iter
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; wake; wake_id; _ } -> (
          let key = (keeper_name, wake_id) in
          match wake with
          | Patchbay_first_class.Wake_now -> Hashtbl.replace w.queued key ()
          | Patchbay_first_class.Wake_at_tick -> Hashtbl.replace w.scheduled key ()
          | Patchbay_first_class.Wake_carry -> ())
      | Patchbay_engine.Enqueued_group_inbox _
      | Patchbay_engine.Announce_stall _
      | Patchbay_engine.Emit_derived_trigger _
      | Patchbay_engine.Quorum_understaffed _
      | Patchbay_engine.Trigger_addon_refresh _
      | Patchbay_engine.Trigger_addon_act _
      | Patchbay_engine.Trigger_fusion_deliberate _ ->
          ())
    effects

(* Each pair of [keeper] in [src] leaves it, for [dst] if there is one. *)
let move ~src ~dst keeper =
  Hashtbl.fold
    (fun ((name, _) as key) () acc ->
      if String.equal name keeper then key :: acc else acc)
    src []
  |> List.iter (fun key ->
         Hashtbl.remove src key;
         Option.iter (fun dst -> Hashtbl.replace dst key ()) dst)

(* A turn of [keeper] starts and takes every wake its queue holds. *)
let turn_starts w keeper = move ~src:w.queued ~dst:(Some w.taken) keeper

(* The wakes [st] still waits on: the Keeper and wake id of every sent wake
   that waits on a turn. *)
let awaited_wakes st =
  let open Yojson.Safe.Util in
  Patchbay_engine.state_to_yojson st
  |> member "sent_wakes" |> to_list
  |> List.concat_map (fun row ->
         let awaiting = member "awaiting" row in
         match member "kind" awaiting |> to_string with
         | "turn" ->
             member "wakes" awaiting |> to_list
             |> List.map (fun wake ->
                    ( member "keeper" wake |> to_string,
                      member "wake_id" wake |> to_string ))
         | "inbox" -> []
         | other -> Alcotest.failf "unknown awaiting kind %s" other)

(* No turn ever starts: a wake [st] still waits on waits, and no other wake
   was ever sent. A test that needs a wake to wait after its slot moved on
   keeps a [wake_world]. *)
let no_turns_in st : Patchbay_wake_guard.wake_fates =
  let waiting = awaited_wakes st in
  fun ~keeper_name ~wake_id ->
    if List.mem (keeper_name, wake_id) waiting then Patchbay_wake_guard.Wake_waits
    else Patchbay_wake_guard.Wake_never_sent

(* [Patchbay_engine.step_trigger] where no turn ever starts. *)
let step_no_turns ~patches ~eval_gate ~rosters ~owner_of_subject ?now_unix st
    env =
  Patchbay_engine.step_trigger ~wakes:(no_turns_in st) ~patches ~eval_gate
    ~rosters ~owner_of_subject ?now_unix st env

(* The world knows of no wake: a Keeper holds no envelope, so it may take any
   inbox item. *)
let no_wakes : Patchbay_wake_guard.wake_fates =
 fun ~keeper_name:_ ~wake_id:_ -> Patchbay_wake_guard.Wake_never_sent

(* The producer's envelope for [event]; a refusal fails the test. *)
let produced event =
  match Patchbay_producer.envelope event with
  | Ok envelope -> envelope
  | Error detail -> Alcotest.failf "the producer refused the event: %s" detail

let must_id raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> id
  | Error msg -> Alcotest.failf "expected valid group id '%s': %s" raw msg

let must_addr raw =
  match Patchbay_first_class.parse_module_addr raw with
  | Ok addr -> addr
  | Error msg -> Alcotest.failf "module address %S: %s" raw msg

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) when code = Unix.ENOENT -> ()
  | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Array.iter
          (fun entry -> rm_rf (Filename.concat path entry))
          (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

let test_group_id_validation () =
  let valid = [ "a"; "reviewers"; "build-group-1"; "x0-y1-z2"; String.make 64 'a' ] in
  List.iter
    (fun raw ->
      match Patchbay_first_class.validate_slug raw with
      | Ok id ->
          Alcotest.(check string)
            "round-trip id" raw
            (Patchbay_first_class.slug_to_string id)
      | Error msg -> Alcotest.failf "expected valid id '%s', got: %s" raw msg)
    valid;
  let invalid =
    [
      "";
      "-lead";
      "trail-";
      "double--hyphen";
      "Upper";
      "has space";
      "under_score";
      "../escape";
      "a/b";
      "a\\b";
      String.make 65 'a';
    ]
  in
  List.iter
    (fun raw ->
      match Patchbay_first_class.validate_slug raw with
      | Ok _ -> Alcotest.failf "expected invalid id '%s' to be rejected" raw
      | Error _ -> ())
    invalid

let test_group_toml_round_trip () =
  let id = must_id "review-group" in
  let sample : Keeper_group_config.t =
    {
      id;
      name = "리뷰 그룹";
      description = "PR with \"quotes\" and \\backslash\\";
      instructions = "줄 1\n줄 2\t탭 포함";
      goals = [ "goal-0193"; "goal-0194" ];
    }
  in
  let rendered = Keeper_group_config.to_toml_string sample in
  match Keeper_group_config.parse_toml ~id rendered with
  | Error err ->
      Alcotest.failf "round-trip failed: %s\nTOML:\n%s"
        (Keeper_group_config.read_error_to_string err)
        rendered
  | Ok parsed ->
      Alcotest.(check string)
        "id"
        (Patchbay_first_class.slug_to_string sample.id)
        (Patchbay_first_class.slug_to_string parsed.id);
      Alcotest.(check string) "name" sample.name parsed.name;
      Alcotest.(check string) "description" sample.description parsed.description;
      Alcotest.(check string)
        "instructions" sample.instructions parsed.instructions;
      Alcotest.(check (list string)) "goals" sample.goals parsed.goals

let test_group_toml_strict_rejections () =
  let id = must_id "builders" in
  let expect_schema label toml =
    match Keeper_group_config.parse_toml ~id toml with
    | Error (Keeper_group_config.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Keeper_group_config.read_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "missing group table" "";
  expect_schema "extra top-level key" "[group]\nname = \"A\"\n[extra]\nx = 1\n";
  expect_schema "embedded id" "[group]\nid = \"builders\"\nname = \"A\"\n";
  expect_schema "unknown key" "[group]\nname = \"A\"\nextra = true\n";
  expect_schema "blank name" "[group]\nname = \"   \"\n";
  expect_schema "non-string goal" "[group]\nname = \"A\"\ngoals = [123]\n";
  expect_schema "duplicate goal"
    "[group]\nname = \"A\"\ngoals = [\"g1\", \"g1\"]\n";
  expect_schema "blank goal" "[group]\nname = \"A\"\ngoals = [\"  \"]\n";
  match Keeper_group_config.parse_toml ~id "[group\nname = \"broken\"" with
  | Error (Keeper_group_config.Invalid_toml _) -> ()
  | Error other ->
      Alcotest.failf "broken toml: expected Invalid_toml, got %s"
        (Keeper_group_config.read_error_to_string other)
  | Ok _ -> Alcotest.fail "broken toml: expected Invalid_toml, got Ok"

let test_group_membership_resolution () =
  let id_ok = must_id "builders" in
  let id_bad = must_id "corrupt" in
  let id_missing = must_id "ghost" in
  let group : Keeper_group_config.t =
    {
      id = id_ok;
      name = "Builders";
      description = "";
      instructions = "";
      goals = [];
    }
  in
  let groups = Hashtbl.create 4 in
  Hashtbl.replace groups id_ok (Ok group);
  Hashtbl.replace groups id_bad (Error (Keeper_group_config.Invalid_toml "bad"));
  (match Keeper_group_config.resolve_membership ~groups ~raw_group:None with
  | Keeper_group_config.No_group -> ()
  | _ -> Alcotest.fail "expected No_group");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "builders")
   with
  | Keeper_group_config.Member g ->
      Alcotest.(check string) "member name" "Builders" g.name
  | _ -> Alcotest.fail "expected Member");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "ghost")
   with
  | Keeper_group_config.Missing_group gid ->
      Alcotest.(check bool)
        "missing id matches" true
        (Patchbay_first_class.equal_slug gid id_missing)
  | _ -> Alcotest.fail "expected Missing_group");
  (match
     Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "Bad Slug")
   with
  | Keeper_group_config.Invalid_group_reference raw ->
      Alcotest.(check string) "raw preserved" "Bad Slug" raw
  | _ -> Alcotest.fail "expected Invalid_group_reference");
  match
    Keeper_group_config.resolve_membership ~groups ~raw_group:(Some "corrupt")
  with
  | Keeper_group_config.Unreadable_group
      (gid, Keeper_group_config.Invalid_toml _) ->
      Alcotest.(check bool)
        "unreadable id matches" true
        (Patchbay_first_class.equal_slug gid id_bad)
  | _ -> Alcotest.fail "expected Unreadable_group"

(* One Keeper's membership read from the file its [keeper.group] names: the
   same five states [resolve_membership] gives over a scanned table. *)
let test_group_membership_loaded_for_one_keeper () =
  with_temp_dir (fun config_root ->
      let id = must_id "builders" in
      let group : Keeper_group_config.t =
        {
          id;
          name = "Builders";
          description = "";
          instructions = "Take the task the signal names.";
          goals = [];
        }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      let broken =
        Keeper_group_config.group_file_path ~config_root ~id:(must_id "corrupt")
      in
      Out_channel.with_open_bin broken (fun oc ->
          output_string oc "[group\nname = \"broken\"");
      let load raw_group =
        Keeper_group_config.load_membership ~config_root ~raw_group
      in
      (match load None with
      | Keeper_group_config.No_group -> ()
      | _ -> Alcotest.fail "expected No_group");
      (match load (Some "builders") with
      | Keeper_group_config.Member g ->
          Alcotest.(check string)
            "instructions" "Take the task the signal names."
            g.Keeper_group_config.instructions
      | _ -> Alcotest.fail "expected Member");
      (match load (Some "ghost") with
      | Keeper_group_config.Missing_group gid ->
          Alcotest.(check string)
            "missing id" "ghost"
            (Patchbay_first_class.slug_to_string gid)
      | _ -> Alcotest.fail "expected Missing_group");
      (match load (Some "Bad Slug") with
      | Keeper_group_config.Invalid_group_reference raw ->
          Alcotest.(check string) "stored text" "Bad Slug" raw
      | _ -> Alcotest.fail "expected Invalid_group_reference");
      match load (Some "corrupt") with
      | Keeper_group_config.Unreadable_group
          (gid, Keeper_group_config.Invalid_toml _) ->
          Alcotest.(check string)
            "unreadable id" "corrupt"
            (Patchbay_first_class.slug_to_string gid)
      | _ -> Alcotest.fail "expected Unreadable_group with Invalid_toml")

(* Every write that stores a [keeper.group] goes through
   [resolve_stored_group], so what it admits is exactly what
   [resolve_membership] later reads as a member. *)
let test_stored_group_resolves_only_to_a_group_file () =
  with_temp_dir (fun config_root ->
      let reviewers = must_id "reviewers" in
      let group : Keeper_group_config.t =
        { id = reviewers; name = "Reviewers"; description = ""; instructions = ""; goals = [] }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      (match Keeper_group_config.resolve_stored_group ~config_root "reviewers" with
      | Ok gid ->
          Alcotest.(check bool) "resolved id is the group file's id" true
            (Patchbay_first_class.equal_slug gid reviewers)
      | Error error ->
          Alcotest.failf "a group with a group file was refused: %s"
            (Keeper_group_config.stored_group_error_to_string error));
      (match Keeper_group_config.resolve_stored_group ~config_root "ghost" with
      | Error (Keeper_group_config.No_group_file gid) ->
          Alcotest.(check bool) "missing id is the stored text" true
            (Patchbay_first_class.equal_slug gid (must_id "ghost"))
      | _ -> Alcotest.fail "expected No_group_file");
      (match Keeper_group_config.resolve_stored_group ~config_root "Reviewers" with
      | Error (Keeper_group_config.Not_a_group_id _) -> ()
      | _ -> Alcotest.fail "expected Not_a_group_id");
      let broken_path =
        Filename.concat (Keeper_group_config.groups_dir ~config_root) "broken.toml"
      in
      (match Fs_compat.save_file_atomic broken_path "[group\nname = \"broken\"" with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "write broken fixture failed: %s" msg);
      match Keeper_group_config.resolve_stored_group ~config_root "broken" with
      | Error
          ( Keeper_group_config.Unreadable_group_file
              (_, Keeper_group_config.Invalid_toml _) ) -> ()
      | _ -> Alcotest.fail "expected Unreadable_group_file")

let test_group_store_and_delete_guard () =
  with_temp_dir (fun config_root ->
      let id = must_id "reviewers" in
      (match Keeper_group_config.load_one ~config_root ~id with
      | Ok None -> ()
      | _ -> Alcotest.fail "expected Ok None for absent group");
      let group : Keeper_group_config.t =
        {
          id;
          name = "Reviewers";
          description = "Code review pool";
          instructions = "Cite exact lines.";
          goals = [ "goal-1" ];
        }
      in
      (match Keeper_group_config.save_atomic ~config_root group with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "save_atomic failed: %s" msg);
      let bad_path =
        Filename.concat
          (Keeper_group_config.groups_dir ~config_root)
          "Bad_Name.toml"
      in
      (match Fs_compat.save_file_atomic bad_path "[group]\nname = \"x\"\n" with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "write bad fixture failed: %s" msg);
      let scan = Keeper_group_config.scan_dir ~config_root in
      Alcotest.(check (option string)) "no dir error" None scan.dir_error;
      Alcotest.(check int) "1 valid group" 1 (List.length scan.groups);
      Alcotest.(check int) "1 invalid filename" 1 (List.length scan.invalid_files);
      (match
         Keeper_group_config.delete_group ~config_root
           ~referenced_by:[ "bob"; "alice"; "bob" ]
           ~id
       with
      | Error (Keeper_group_config.Group_has_members { members; _ }) ->
          Alcotest.(check (list string))
            "sorted unique members" [ "alice"; "bob" ] members
      | _ -> Alcotest.fail "expected Group_has_members refusal");
      (match Keeper_group_config.load_one ~config_root ~id with
      | Ok (Some loaded) ->
          Alcotest.(check string) "still persisted" "Reviewers" loaded.name
      | _ -> Alcotest.fail "group should remain after refused delete");
      (match
         Keeper_group_config.delete_group ~config_root ~referenced_by:[] ~id
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "expected delete Ok, got %s"
            (Keeper_group_config.delete_error_to_string err));
      match
        Keeper_group_config.delete_group ~config_root ~referenced_by:[] ~id
      with
      | Error (Keeper_group_config.Group_not_found _) -> ()
      | _ -> Alcotest.fail "expected Group_not_found on second delete")

let make_cable ~id ~from_owner ~from_port ~to_target ~to_port
    ?(filter = Patchbay_signal.Filter_any) ?(wake = Patchbay_first_class.Wake_now)
    ?(exclude_actor = true) ?(gate = None) () : Patchbay_signal.cable =
  {
    id;
    from_jack = { owner = from_owner; port = from_port };
    to_jack = { target = to_target; port = to_port };
    wake;
    filter;
    exclude_actor;
    gate;
  }

let test_signal_allows_group_feedback_cycle () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let cables =
    [
      make_cable ~id:"submit"
        ~from_owner:(Patchbay_first_class.Mod_group builders)
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref) ();
      make_cable ~id:"reject"
        ~from_owner:(Patchbay_first_class.Mod_group reviewers)
        ~from_port:Patchbay_first_class.Out_verdict_rejected
        ~to_target:(Patchbay_first_class.Mod_group builders)
        ~to_port:Patchbay_first_class.In_group_route_owner
        ~filter:
          (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected) ();
      make_cable ~id:"stalled"
        ~from_owner:(Patchbay_first_class.Mod_group builders)
        ~from_port:Patchbay_first_class.Out_stalled
        ~to_target:(Patchbay_first_class.Mod_group architects)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected feedback cycle to be allowed, got: %s" msg

let test_signal_rejects_utility_combinational_cycle () =
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [
      (must_id "u1", `Gate Patchbay_signal.Gate_approval_clear);
      (must_id "u2", `Gate Patchbay_signal.Gate_approval_clear);
    ]
  in
  let cables =
    [
      make_cable ~id:"c1"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u1"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "u2"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"c2"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u2"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "u1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables with
  | Ok () -> Alcotest.fail "expected combinational cycle to be rejected"
  | Error errs ->
      let has_cycle =
        List.exists
          (function
            | Patchbay_signal.Turnless_cycle
                (Patchbay_first_class.Combinational_utility_cycle
                  {
                    patch_ids = [ "p" ];
                    path = [ "utility:u1"; "utility:u2"; "utility:u1" ];
                  }) ->
                true
            | _ -> false)
          errs
      in
      Alcotest.(check bool) "exact cycle path reported" true has_cycle

let test_signal_rejects_bad_slots_branches_quorum_and_refs () =
  let planners = must_id "planners" in
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [
      (must_id "join-ab", `Join [ "a"; "b" ]);
      (must_id "sw", `Switch [ ("ok", Patchbay_signal.Filter_any) ]);
    ]
  in
  let cables =
    [
      make_cable ~id:"bad-slot"
        ~from_owner:Patchbay_first_class.Mod_artifacts
        ~from_port:Patchbay_first_class.Out_artifact_published
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "join-ab"))
        ~to_port:(Patchbay_first_class.In_utility_slot "missing") ();
      make_cable ~id:"bad-branch"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "sw"))
        ~from_port:(Patchbay_first_class.Out_switch_branch "nope")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-quorum"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "join-ab"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_group planners)
        ~to_port:(Patchbay_first_class.In_group_quorum 0) ();
      make_cable ~id:"bad-ref"
        ~from_owner:
          (Patchbay_first_class.Mod_addon
             { run_id = "run1"; installation_id = "wkbl" })
        ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref) ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables with
  | Ok () -> Alcotest.fail "expected validation errors"
  | Error errs ->
      let exists_err pred = List.exists pred errs in
      Alcotest.(check bool)
        "undeclared join slot" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-slot";
                error = Patchbay_first_class.Undeclared_join_slot { slot = "missing"; _ };
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "undeclared switch branch" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-branch";
                error = Patchbay_first_class.Undeclared_switch_branch { branch = "nope"; _ };
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "invalid quorum" true
        (exists_err (function
          | Patchbay_signal.Invalid_jack
              {
                cable_id = "bad-quorum";
                error = Patchbay_first_class.Invalid_quorum { required = 0 };
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "filter ref never produced" true
        (exists_err (function
          | Patchbay_signal.Filter_ref_never_produced
              { cable_id = "bad-ref"; required = Patchbay_first_class.Task_ref; _ }
            ->
              true
          | _ -> false))

let test_signal_tool_and_bidirectional_addon_jacks () =
  let reviewers = must_id "reviewers" in
  let tool = Patchbay_first_class.Mod_tool "masc_transition" in
  let wkbl =
    Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "wkbl" }
  in
  let pub =
    Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" }
  in
  Alcotest.(check string)
    "tool addr string" "tool:masc_transition"
    (Patchbay_first_class.module_addr_to_string tool);
  Alcotest.(check bool)
    "tool addr equality" true
    (Patchbay_first_class.equal_module_addr tool
       (Patchbay_first_class.Mod_tool "masc_transition"));
  Alcotest.(check bool)
    "tool addr inequality" false
    (Patchbay_first_class.equal_module_addr tool
       (Patchbay_first_class.Mod_keeper "masc_transition"));
  Alcotest.(check string)
    "out tool called" "called"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_called);
  Alcotest.(check string)
    "out tool succeeded" "succeeded"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_succeeded);
  Alcotest.(check string)
    "out tool failed" "failed"
    (Patchbay_first_class.out_port_to_string Patchbay_first_class.Out_tool_failed);
  Alcotest.(check string)
    "out addon action_completed" "action_completed:publish_card"
    (Patchbay_first_class.out_port_to_string
       (Patchbay_first_class.Out_addon_action_completed "publish_card"));
  Alcotest.(check bool)
    "addon output 'all' distinct from Out_all" false
    (Patchbay_first_class.equal_out_port
       (Patchbay_first_class.Out_addon_output "all")
       Patchbay_first_class.Out_all);
  Alcotest.(check bool)
    "addon output distinct from action_completed" false
    (Patchbay_first_class.equal_out_port
       (Patchbay_first_class.Out_addon_output "action_completed:x")
       (Patchbay_first_class.Out_addon_action_completed "x"));
  Alcotest.(check string)
    "in addon refresh" "refresh"
    (Patchbay_first_class.in_port_to_string Patchbay_first_class.In_addon_refresh);
  Alcotest.(check string)
    "in addon act" "act:publish_card"
    (Patchbay_first_class.in_port_to_string
       (Patchbay_first_class.In_addon_act "publish_card"));
  Alcotest.(check bool)
    "equal In_addon_act" true
    (Patchbay_first_class.equal_in_port
       (Patchbay_first_class.In_addon_act "publish_card")
       (Patchbay_first_class.In_addon_act "publish_card"));
  let expected_ref_count = List.length Patchbay_first_class.all_payload_ref_kinds in
  List.iter
    (fun port ->
      Alcotest.(check int)
        ("produced_ref_kinds for " ^ Patchbay_first_class.out_port_to_string port)
        expected_ref_count
        (List.length (Patchbay_first_class.produced_ref_kinds port)))
    [
      Patchbay_first_class.Out_tool_called;
      Patchbay_first_class.Out_tool_succeeded;
      Patchbay_first_class.Out_tool_failed;
      Patchbay_first_class.Out_addon_action_completed "publish_card";
    ];
  List.iter
    (fun port ->
      Alcotest.(check bool)
        ("no required ref for " ^ Patchbay_first_class.in_port_to_string port)
        true
        (match Patchbay_first_class.required_refs_of_in_port port with
        | Patchbay_first_class.Req_any -> true
        | Patchbay_first_class.Req_all_of _ | Patchbay_first_class.Req_at_least_one_of _ -> false))
    [
      Patchbay_first_class.In_addon_refresh;
      Patchbay_first_class.In_addon_act "publish_card";
    ];
  let mk_env source fact : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev";
      source;
      subject_key = "s1";
      fact;
      refs = [];
      actor = None;
    }
  in
  let f_called = Patchbay_signal.Tool_called { tool_name = "masc_transition" } in
  let f_ok = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" } in
  let f_fail = Patchbay_signal.Tool_failed { tool_name = "masc_transition" } in
  let f_act =
    Patchbay_signal.Addon_action_completed { action_id = "publish_card" }
  in
  Alcotest.(check bool)
    "Out_tool_called matches Tool_called" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_called
       f_called);
  Alcotest.(check bool)
    "Out_tool_called rejects Tool_succeeded" false
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_called f_ok);
  Alcotest.(check bool)
    "Out_tool_succeeded matches Tool_succeeded" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_succeeded
       f_ok);
  Alcotest.(check bool)
    "Out_tool_failed matches Tool_failed" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_tool_failed f_fail);
  Alcotest.(check bool)
    "Out_addon_action_completed matches same id" true
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_first_class.Out_addon_action_completed "publish_card")
       f_act);
  Alcotest.(check bool)
    "Out_addon_action_completed rejects other id" false
    (Patchbay_signal.out_port_matches_fact
       (Patchbay_first_class.Out_addon_action_completed "other")
       f_act);
  Alcotest.(check bool)
    "Out_all rejects Patch_stalled" false
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all
       Patchbay_signal.Patch_stalled);
  Alcotest.(check bool)
    "Out_stalled matches Patch_stalled" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_stalled
       Patchbay_signal.Patch_stalled);
  Alcotest.(check bool)
    "Out_all matches non-stall fact" true
    (Patchbay_signal.out_port_matches_fact Patchbay_first_class.Out_all f_ok);
  let tool_filter = Patchbay_signal.Filter_tool_name "masc_transition" in
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_called" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_called));
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_succeeded" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_ok));
  Alcotest.(check bool)
    "Filter_tool_name matches Tool_failed" true
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env tool f_fail));
  Alcotest.(check bool)
    "Filter_tool_name rejects Addon_action_completed" false
    (Patchbay_signal.filter_matches_envelope tool_filter (mk_env pub f_act));
  Alcotest.(check bool)
    "Filter_tool_name rejects different tool" false
    (Patchbay_signal.filter_matches_envelope
       (Patchbay_signal.Filter_tool_name "other_tool")
       (mk_env tool f_ok));
  (* Turnless addon -> gate -> addon cycle is statically rejected *)
  let utilities : (Patchbay_first_class.slug * Patchbay_signal.utility_spec) list =
    [ (must_id "g1", `Gate Patchbay_signal.Gate_approval_clear) ]
  in
  let turnless_addon_cables =
    [
      make_cable ~id:"addon-to-gate" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match
     Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables:turnless_addon_cables
   with
  | Ok () -> Alcotest.fail "expected turnless addon -> gate -> addon cycle to fail"
  | Error errs ->
      Alcotest.(check bool)
        "reports Turnless_async_cycle" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle (Patchbay_first_class.Turnless_async_cycle _) ->
                 true
             | _ -> false)
           errs));
  (* Valid graph: addon -> group -> gate -> addon traverses turn-bearing group *)
  let valid_cables =
    [
      make_cable ~id:"tool-refresh" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ~filter:tool_filter ();
      make_cable ~id:"tool-failed-all" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_failed
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      make_cable ~id:"addon-to-group" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "publish_card")
        ~to_target:(Patchbay_first_class.Mod_group reviewers)
        ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      make_cable ~id:"group-to-gate"
        ~from_owner:(Patchbay_first_class.Mod_group reviewers)
        ~from_port:Patchbay_first_class.Out_turn_closed
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"gate-back-to-addon"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "g1"))
        ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities ~cables:valid_cables with
  | Ok () -> ()
  | Error errs ->
      let msg =
        errs |> List.map Patchbay_signal.validation_error_to_string
        |> String.concat "; "
      in
      Alcotest.failf "expected addon -> group -> gate -> addon cycle valid, got: %s" msg);
  (* Invalid cases: blank tool, bad tool out port, tool as target, blank addon action_id, bad addon in port *)
  let invalid_cables =
    [
      make_cable ~id:"blank-tool"
        ~from_owner:(Patchbay_first_class.Mod_tool "  ")
        ~from_port:Patchbay_first_class.Out_tool_called ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"bad-tool-out" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"tool-as-target"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:tool
        ~to_port:Patchbay_first_class.In_addon_refresh ();
      make_cable ~id:"blank-addon-act-in" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:pub
        ~to_port:(Patchbay_first_class.In_addon_act " ") ();
      make_cable ~id:"blank-addon-act-out" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_action_completed "")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-addon-in" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:pub
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-all" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_output "all")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"reserved-addon-act" ~from_owner:pub
        ~from_port:(Patchbay_first_class.Out_addon_output "action_completed:x")
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"bad-domain-port"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_verdict_approved
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox ();
      make_cable ~id:"conflicting-tool-filter" ~from_owner:tool
        ~from_port:Patchbay_first_class.Out_tool_succeeded ~to_target:wkbl
        ~to_port:Patchbay_first_class.In_addon_refresh
        ~filter:(Patchbay_signal.Filter_tool_name "other_tool") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables:invalid_cables with
  | Ok () -> Alcotest.fail "expected invalid tool/addon cables to fail"
  | Error errs ->
      let has pred = List.exists pred errs in
      Alcotest.(check bool)
        "blank tool rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-tool"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad tool out rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-tool-out"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "tool as target rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "tool-as-target"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act in rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-addon-act-in"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "blank addon act out rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "blank-addon-act-out"
              ; error = Patchbay_first_class.Empty_identifier _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "bad addon in rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-addon-in"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'all' rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "reserved-addon-all"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "reserved addon output 'action_completed:*' rejected" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "reserved-addon-act"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "domain:tasks rejects verdict_approved" true
        (has (function
          | Patchbay_signal.Invalid_jack
              { cable_id = "bad-domain-port"
              ; error = Patchbay_first_class.Incompatible_module_port _
              } ->
              true
          | _ -> false));
      Alcotest.(check bool)
        "conflicting tool filter rejected" true
        (has (function
          | Patchbay_signal.Conflicting_tool_filter
              {
                cable_id = "conflicting-tool-filter";
                source_tool = "masc_transition";
                filter_tool = "other_tool";
              } ->
              true
          | _ -> false)));
  (* Goal-scoped filter allowed on Out_task_submitted and Out_artifact_published *)
  let goal_cables =
    [
      make_cable ~id:"task-goal"
        ~from_owner:Patchbay_first_class.Mod_tasks
        ~from_port:Patchbay_first_class.Out_task_submitted
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
      make_cable ~id:"art-goal"
        ~from_owner:Patchbay_first_class.Mod_artifacts
        ~from_port:Patchbay_first_class.Out_artifact_published
        ~to_target:(Patchbay_first_class.Mod_keeper "alice")
        ~to_port:Patchbay_first_class.In_keeper_inbox
        ~filter:(Patchbay_signal.Filter_goal_id "g-1") ();
    ]
  in
  (match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:[] ~cables:goal_cables with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "expected goal-scoped cables valid, got: %s"
        (errs |> List.map Patchbay_signal.validation_error_to_string
       |> String.concat "; "));
  (* Length-prefixed revision digest avoids ':', '@', '|' delimiter collisions *)
  let d_a =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "a@b";
              revision_digest = "c";
            };
          ];
      }
  in
  let d_b =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "a";
              revision_digest = "b@c";
            };
          ];
      }
  in
  Alcotest.(check bool)
    "digest distinguishes '@' boundary" false (String.equal d_a d_b);
  let d_single_pipe =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            {
              kind = Patchbay_first_class.Task_ref;
              id = "x";
              revision_digest = "1|task:1:y@1:2";
            };
          ];
      }
  in
  let d_two_refs =
    Patchbay_signal.envelope_revision_digest
      {
        (mk_env tool f_ok) with
        refs =
          [
            { kind = Patchbay_first_class.Task_ref; id = "x"; revision_digest = "1" };
            { kind = Patchbay_first_class.Task_ref; id = "y"; revision_digest = "2" };
          ];
      }
  in
  Alcotest.(check bool)
    "digest distinguishes '|' boundary" false
    (String.equal d_single_pipe d_two_refs)

let test_signal_union_tarjan_scc () =
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let c = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "c" } in
  let grp = must_id "g" in
  let gate_spec = `Gate Patchbay_signal.Gate_approval_clear in
  let union entries =
    Patchbay_first_class.validate_turnless_cycles
      (List.map
         (fun (patch_id, cables) -> Patchbay_signal.patch_edges ~patch_id cables)
         entries)
  in
  (* 1. 2-patch turnless cycle: p1: a -> b, p2: b -> a *)
  let p1_ab =
    ( "p1",
      [
        make_cable ~id:"ab" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x") ~to_target:b
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  let p2_ba =
    ( "p2",
      [
        make_cable ~id:"ba" ~from_owner:b
          ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p2_ba; p1_ab ] with
  | Ok () -> Alcotest.fail "expected 2-patch turnless cycle to fail"
  | Error [ (Patchbay_first_class.Turnless_async_cycle { patch_ids; path } as cyc) ] ->
      Alcotest.(check (list string))
        "2-patch sorted patch_ids" [ "p1"; "p2" ] patch_ids;
      Alcotest.(check (list string))
        "2-patch deterministic witness path"
        [ "addon:r/a"; "addon:r/b"; "addon:r/a" ]
        path;
      let msg = Patchbay_first_class.cycle_error_to_string cyc in
      Alcotest.(check bool)
        "message names peer 'p1'" true
        (let sub = "'p1'" in
         let sl = String.length sub and ml = String.length msg in
         let rec f i =
           if i > ml - sl then false
           else if String.equal (String.sub msg i sl) sub then true
           else f (i + 1)
         in
         ml >= sl && f 0)
  | Error other ->
      Alcotest.failf "expected 1 cycle, got %d" (List.length other));
  (* 2. 3-patch cycle via utility: p1: a -> util -> b, p2: b -> c, p3: c -> a *)
  let p1_3 =
    ( "p1",
      [
        make_cable ~id:"au" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_utility (must_id "u"))
          ~to_port:Patchbay_first_class.In_utility_trigger ();
        make_cable ~id:"ub"
          ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u"))
          ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:b
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  let p2_3 =
    ( "p2",
      [
        make_cable ~id:"bc" ~from_owner:b
          ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:c
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  let p3_3 =
    ( "p3",
      [
        make_cable ~id:"ca" ~from_owner:c
          ~from_port:(Patchbay_first_class.Out_addon_output "z") ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_3; p2_3; p3_3 ] with
  | Ok () -> Alcotest.fail "expected 3-patch cycle to fail"
  | Error [ Patchbay_first_class.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string))
        "3-patch sorted patch_ids" [ "p1"; "p2"; "p3" ] patch_ids;
      Alcotest.(check (list string))
        "3-patch witness path scopes utility by patch_id"
        [ "addon:r/a"; "utility:p1/u"; "addon:r/b"; "addon:r/c"; "addon:r/a" ]
        path
  | Error other ->
      Alcotest.failf "expected 1 3-patch cycle, got %d" (List.length other));
  (* 3. Allowed cross-patch feedback through turn-bearing group *)
  let p1_grp =
    ( "p1",
      [
        make_cable ~id:"ag" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_group grp)
          ~to_port:Patchbay_first_class.In_group_dispatch_one ();
      ] )
  in
  let p2_grp =
    ( "p2",
      [
        make_cable ~id:"ga"
          ~from_owner:(Patchbay_first_class.Mod_group grp)
          ~from_port:Patchbay_first_class.Out_turn_closed ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_grp; p2_grp ] with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "expected group-broken cross-patch loop Ok, got %d errs"
        (List.length errs));
  (* 4. Same-named utility:u1 in p1 and p2 do NOT collide across patches *)
  let p1_u =
    ( "p1",
      [
        make_cable ~id:"a-u1" ~from_owner:a
          ~from_port:(Patchbay_first_class.Out_addon_output "x")
          ~to_target:(Patchbay_first_class.Mod_utility (must_id "u1"))
          ~to_port:Patchbay_first_class.In_utility_trigger ();
      ] )
  in
  let p2_u =
    ( "p2",
      [
        make_cable ~id:"u1-a"
          ~from_owner:(Patchbay_first_class.Mod_utility (must_id "u1"))
          ~from_port:Patchbay_first_class.Out_utility_fire ~to_target:a
          ~to_port:Patchbay_first_class.In_addon_refresh ();
      ] )
  in
  (match union [ p1_u; p2_u ] with
  | Ok () -> ()
  | Error _ ->
      Alcotest.fail "same-named utilities in distinct patches must not collide");
  (* 5. Multi-branch single-patch cycle where earlier acyclic branch hits shared node *)
  let mb_utils =
    [
      (must_id "a0", gate_spec);
      (must_id "shared", gate_spec);
      (must_id "sink", gate_spec);
      (must_id "loop", gate_spec);
    ]
  in
  let mb_cables =
    [
      make_cable ~id:"m1"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "a0"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m2"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "sink"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m3"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "loop"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
      make_cable ~id:"m4"
        ~from_owner:(Patchbay_first_class.Mod_utility (must_id "loop"))
        ~from_port:Patchbay_first_class.Out_utility_fire
        ~to_target:(Patchbay_first_class.Mod_utility (must_id "shared"))
        ~to_port:Patchbay_first_class.In_utility_trigger ();
    ]
  in
  match Patchbay_signal.validate_graph ~patch_id:"p" ~utilities:mb_utils ~cables:mb_cables with
  | Ok () -> Alcotest.fail "expected multi-branch utility cycle to be rejected"
  | Error errs ->
      Alcotest.(check bool)
        "multi-branch single-patch cycle caught" true
        (List.exists
           (function
             | Patchbay_signal.Turnless_cycle
                 (Patchbay_first_class.Combinational_utility_cycle
                   {
                     patch_ids = [ "p" ];
                     path = [ "utility:loop"; "utility:shared"; "utility:loop" ];
                   }) ->
                 true
             | _ -> false)
           errs)

(* --- Layer 2: Patchbay_toml tests --- *)

let must_parse_patch ~id toml =
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error err ->
      Alcotest.failf "expected valid patch '%s', got %s" id
        (Patchbay_toml.parse_error_to_string err)

let test_patchbay_toml_round_trip () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let planners = must_id "planners" in
  let nested_gate =
    Patchbay_signal.Gate_all
      [
        Patchbay_signal.Gate_approval_clear;
        Patchbay_signal.Gate_not (Patchbay_signal.Gate_group_has_idle builders);
        Patchbay_signal.Gate_goal_phase_is
          { goal_id = "g1"; phase = Patchbay_signal.Goal_executing };
      ]
  in
  let doc : Patchbay_toml.patch_doc =
    {
      id = "build-review-loop";
      name = "빌드-리뷰 루프";
      description = "Full round-trip with \"quotes\"\nand newline";
      enabled = true;
      operator_authority = true;
      archetype = None;
      cover = None;
      mounted =
        [
          must_addr "schedule:hourly";
          must_addr "goal:g-42";
          must_addr "utility:release-join";
        ];
      bays =
        [
          {
            id = must_id "intake";
            title = "입구 \"quoted\"";
            modules = [ must_addr "group:builders"; must_addr "domain:tasks" ];
          };
          {
            id = must_id "review";
            title = "review";
            modules =
              [ must_addr "group:reviewers"; must_addr "utility:review-gate" ];
          };
        ];
      utilities =
        [
          (must_id "release-join", `Join [ "build"; "qa"; "docs" ]);
          (must_id "review-gate", `Gate nested_gate);
          ( must_id "verdict-sw",
            `Switch
              [
                ( "ok",
                  Patchbay_signal.Filter_verdict
                    Patchbay_signal.Verdict_approved );
                ( "fix",
                  Patchbay_signal.Filter_verdict
                    Patchbay_signal.Verdict_rejected );
              ] );
        ];
      cables =
        [
          make_cable ~id:"submit-to-review"
            ~from_owner:(Patchbay_first_class.Mod_group builders)
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group reviewers)
            ~to_port:Patchbay_first_class.In_group_dispatch_one
            ~wake:Patchbay_first_class.Wake_now
            ~filter:(Patchbay_signal.Filter_has_ref Patchbay_first_class.Task_ref)
            ~exclude_actor:true ();
          make_cable ~id:"reject-to-owner"
            ~from_owner:(Patchbay_first_class.Mod_group reviewers)
            ~from_port:Patchbay_first_class.Out_verdict_rejected
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_route_owner
            ~wake:Patchbay_first_class.Wake_now
            ~filter:
              (Patchbay_signal.Filter_verdict Patchbay_signal.Verdict_rejected)
            ~exclude_actor:true ();
          make_cable ~id:"addon-to-alice"
            ~from_owner:
              (Patchbay_first_class.Mod_addon
                 { run_id = "run1"; installation_id = "wkbl" })
            ~from_port:(Patchbay_first_class.Out_addon_output "boxscore")
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~wake:Patchbay_first_class.Wake_carry ~exclude_actor:false ();
          make_cable ~id:"domain-to-broadcast"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group builders)
            ~to_port:Patchbay_first_class.In_group_broadcast
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false
            ~gate:(Some Patchbay_signal.Gate_approval_clear) ();
          make_cable ~id:"join-to-planners"
            ~from_owner:(Patchbay_first_class.Mod_utility (must_id "release-join"))
            ~from_port:Patchbay_first_class.Out_utility_fire
            ~to_target:(Patchbay_first_class.Mod_group planners)
            ~to_port:(Patchbay_first_class.In_group_quorum 3)
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false ();
          make_cable ~id:"sw-ok-to-slot"
            ~from_owner:(Patchbay_first_class.Mod_utility (must_id "verdict-sw"))
            ~from_port:(Patchbay_first_class.Out_switch_branch "ok")
            ~to_target:(Patchbay_first_class.Mod_utility (must_id "release-join"))
            ~to_port:(Patchbay_first_class.In_utility_slot "qa")
            ~exclude_actor:false ();
        ];
      inserts =
        [
          {
            id = "schema-guard";
            target_scope = `Group builders;
            point =
              Patchbay_signal.Before_tool
                { tool_filter = Some "masc_transition" };
            handler_addon =
              Some
                {
                  run_id = "run1";
                  installation_id = "policy-worker";
                  tool_name = "check_transition";
                };
            gate = Some Patchbay_signal.Gate_approval_clear;
          };
        ];
    }
  in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"build-review-loop" rendered in
  let rerendered = Patchbay_toml.to_toml_string reparsed in
  Alcotest.(check string) "canonical toml stable" rendered rerendered;
  Alcotest.(check (list string))
    "mounted kept in order"
    [ "schedule:hourly"; "goal:g-42"; "utility:release-join" ]
    (List.map Patchbay_first_class.module_addr_to_string reparsed.mounted);
  Alcotest.(check (list (triple string string (list string))))
    "bays kept in order"
    [
      ("intake", "입구 \"quoted\"", [ "group:builders"; "domain:tasks" ]);
      ("review", "review", [ "group:reviewers"; "utility:review-gate" ]);
    ]
    (List.map
       (fun (bay : Patchbay_bay_layout.bay_pin) ->
         ( Patchbay_first_class.slug_to_string bay.id,
           bay.title,
           List.map Patchbay_first_class.module_addr_to_string bay.modules ))
       reparsed.bays);
  Alcotest.(check int) "utilities count" 3 (List.length reparsed.utilities);
  Alcotest.(check int) "cables count" 6 (List.length reparsed.cables);
  Alcotest.(check int) "inserts count" 1 (List.length reparsed.inserts)

let test_patchbay_toml_strict_rejections () =
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"p1" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected failure, got Ok" label
  in
  expect_schema "unknown top-level key" "[patch]\nname = \"x\"\n[foo]\na = 1\n";
  expect_schema "embedded patch id" "[patch]\nid = \"p1\"\nname = \"x\"\n";
  expect_schema "unknown patch key" "[patch]\nname = \"x\"\nextra = 1\n";
  expect_schema "mounted is not an array"
    "[patch]\nname = \"x\"\nmounted = \"keeper:a\"\n";
  expect_schema "mounted address does not parse"
    "[patch]\nname = \"x\"\nmounted = [\"nowhere:a\"]\n";
  expect_schema "mounted names a module twice"
    "[patch]\nname = \"x\"\nmounted = [\"keeper:a\", \"keeper:a\"]\n";
  expect_schema "mounted places an undeclared utility"
    "[patch]\nname = \"x\"\nmounted = [\"utility:nope\"]\n";
  expect_schema "unknown bay key"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\nwidth = 2\n";
  expect_schema "bay without modules"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = []\n";
  expect_schema "bay id is not a slug"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"Bay One\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "two bays share an id"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n";
  expect_schema "a module pinned in two bays"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b1\"\nmodules = [\"keeper:a\"]\n[[bays]]\nid = \"b2\"\nmodules = [\"keeper:a\"]\n";
  expect_schema "a bay places an undeclared utility"
    "[patch]\nname = \"x\"\n[[bays]]\nid = \"b\"\nmodules = [\"utility:nope\"]\n";
  expect_schema "bays is a plain table"
    "[patch]\nname = \"x\"\n[bays]\nid = \"b\"\n";
  (* The keys a patch already had stay readable next to the new ones. *)
  (match
     Patchbay_toml.parse_toml ~id:"p1"
       "[patch]\nname = \"x\"\narchetype = \"pipeline\"\ncover = \"it-studio\"\nmounted = [\"keeper:a\"]\n[[bays]]\nid = \"b\"\nmodules = [\"keeper:b\"]\n"
   with
  | Ok doc ->
      Alcotest.(check int) "mounted next to archetype and cover" 1
        (List.length doc.mounted);
      Alcotest.(check int) "bays next to archetype and cover" 1
        (List.length doc.bays)
  | Error err ->
      Alcotest.failf "archetype, cover, mounted and bays together: %s"
        (Patchbay_toml.parse_error_to_string err));
  expect_schema "unknown cable key"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"keeper:a.in.inbox\"\nbogus = 1\n";
  expect_schema "unknown utility key"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"u\"\nkind = \"join\"\nslots = [\"a\"]\ngate = \"true\"\n";
  expect_schema "inserts without operator_authority"
    "[patch]\nname = \"x\"\noperator_authority = false\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\ngate = \"approval_clear\"\n";
  expect_schema "insert missing addon and gate"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\n";
  expect_schema "duplicate insert id"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_turn\"\ngate = \"true\"\n[[inserts]]\nid = \"g\"\nscope = \"all\"\npoint = \"before_transition\"\ngate = \"true\"\n";
  expect_schema "bad jack prefix"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"unknown:x.out.all\"\nto = \"keeper:a.in.inbox\"\n";
  expect_schema "bad quorum zero"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"group:g.in.quorum:0\"\n";
  expect_schema "unknown wake mode"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.all\"\nto = \"keeper:a.in.inbox\"\nwake = \"later\"\n"

(* The text of a refused save, for a failure message. *)
let save_error_text = function
  | Patchbay_toml.Save_rejected msg -> msg
  | Patchbay_toml.Save_storage_failed { detail; step = _ } -> detail

let test_patchbay_two_tier_authority () =
  let base_doc : Patchbay_toml.patch_doc =
    {
      id = "group-patch";
      name = "Group patch";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"c1"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
      inserts = [];
    }
  in
  let guard_insert : Patchbay_signal.insert_binding =
    {
      id = "ins-1";
      target_scope = `All_keepers;
      point = Patchbay_signal.Before_turn;
      handler_addon = None;
      gate = Some Patchbay_signal.Gate_approval_clear;
    }
  in
  let protected_doc =
    { base_doc with operator_authority = true; inserts = [ guard_insert ] }
  in
  let keeper = Patchbay_toml.Keeper "alice" in
  let op = Patchbay_toml.Operator in
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:base_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "keeper should save ordinary patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with operator_authority = true }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not set operator_authority = true");
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:{ base_doc with inserts = [ guard_insert ] }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire [[inserts]]");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:{ base_doc with inserts = [ guard_insert ] }
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "even operator must set operator_authority = true when adding [[inserts]]");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:protected_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf
        "authorize_write lets the operator write a protected insert patch \
         (save_atomic still refuses its [[inserts]], #58026): %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper
       ~existing:(Some protected_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not disable/overwrite operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:protected_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete operator patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:base_doc with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "keeper should delete unprotected patch: %s"
        (Patchbay_toml.auth_error_to_string e));
  let act_cable =
    make_cable ~id:"act-1"
      ~from_owner:Patchbay_first_class.Mod_verifier
      ~from_port:Patchbay_first_class.Out_verdict_approved
      ~to_target:
        (Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" })
      ~to_port:(Patchbay_first_class.In_addon_act "publish_card") ()
  in
  let unauth_act_doc = { base_doc with cables = [ act_cable ] } in
  let auth_act_doc =
    { base_doc with operator_authority = true; cables = [ act_cable ] }
  in
  Alcotest.(check bool)
    "base doc has no addon act cable" false
    (Patchbay_toml.has_operator_authority_cable base_doc);
  Alcotest.(check bool)
    "act doc has addon act cable" true
    (Patchbay_toml.has_operator_authority_cable auth_act_doc);
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act without operator_authority");
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:None
       ~candidate:auth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ -> Alcotest.fail "keeper must not wire in.act with operator_authority");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:unauth_act_doc
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | _ ->
      Alcotest.fail
        "operator must set operator_authority = true when adding in.act");
  (match
     Patchbay_toml.authorize_write ~caller:op ~existing:None
       ~candidate:auth_act_doc
   with
  | Ok () -> ()
  | Error e ->
      Alcotest.failf "operator should save in.act patch with authority: %s"
        (Patchbay_toml.auth_error_to_string e));
  (match
     Patchbay_toml.authorize_write ~caller:keeper ~existing:(Some auth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not modify existing in.act patch");
  (match
     Patchbay_toml.authorize_write ~caller:keeper
       ~existing:(Some unauth_act_doc)
       ~candidate:{ base_doc with enabled = false }
   with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "is_protected must guard existing in.act even when flag false");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:auth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete existing in.act patch");
  (match Patchbay_toml.authorize_delete ~caller:keeper ~existing:unauth_act_doc with
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper "group-patch") -> ()
  | _ -> Alcotest.fail "keeper must not delete unflagged in.act patch");
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None
           base_doc
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save_atomic failed: %s"
            (save_error_text err));
      let path =
        Patchbay_toml.patch_file_path ~config_root ~id:"group-patch"
      in
      let loaded = must_parse_patch ~id:"group-patch" (Fs_compat.load_file path) in
      Alcotest.(check string) "loaded name" "Group patch" loaded.name)

(* --- Layer 2: Patchbay_engine end-to-end tests --- *)

let task_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Task_ref; id; revision_digest = rev }

let artifact_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Artifact_ref; id; revision_digest = rev }

let verification_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Verification_ref; id; revision_digest = rev }

let woke_keepers effects =
  List.filter_map
    (function
      | Patchbay_engine.Wake_keeper { keeper_name; _ } -> Some keeper_name
      | _ -> None)
    effects

let empty_progress_json : Yojson.Safe.t =
  `Assoc [ ("keepers", `List []); ("last_contents", `List []) ]

(* A wake names the patch and the jack its cable leaves (stages RFC §7.8).
   The jack can name another module than the envelope's source: a member's
   submission leaves domain:tasks and is heard at its group. A queued item
   keeps both, so the member that drains it is woken with them. *)
let only_source label = function
  | ((src : Patchbay_engine.cable_source), []) -> src
  | (_, _ :: _) -> Alcotest.failf "%s: expected one cable" label

let test_a_wake_names_its_patch_and_the_jack_its_cable_leaves () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"wake-names"
      {|
[patch]
name = "Wake names"

[[cables]]
id = "c-lead"
from = "group:builders.out.task_submitted"
to = "keeper:lead.in.inbox"
wake = "now"

[[cables]]
id = "c-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}
  in
  let from_builders =
    match Patchbay_first_class.parse_out_jack "group:builders.out.task_submitted" with
    | Ok jack -> jack
    | Error detail -> Alcotest.fail detail
  in
  let rosters : Patchbay_engine.group_roster list =
    [
      { group_id = builders; members = [ ("m1", Patchbay_engine.Member_busy) ] };
      { group_id = reviewers; members = [ ("r1", Patchbay_engine.Member_busy) ] };
    ]
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "submit-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "rev1" ];
      actor = Some "m1";
    }
  in
  let st1, fx1 =
    step_no_turns ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state env
  in
  let check_wake label ~keeper ~cable = function
    | Patchbay_engine.Wake_keeper wake ->
        Alcotest.(check string) (label ^ ": keeper") keeper wake.keeper_name;
        let src = only_source label wake.sources in
        Alcotest.(check string) (label ^ ": patch") "wake-names" src.patch_id;
        Alcotest.(check string) (label ^ ": cable") cable src.cable_id;
        Alcotest.(check string) (label ^ ": from jack")
          "group:builders.out.task_submitted"
          (Patchbay_first_class.out_jack_to_string src.from_jack);
        Alcotest.(check string) (label ^ ": the envelope keeps its source")
          "domain:tasks"
          (Patchbay_first_class.module_addr_to_string wake.envelope.source)
    | Patchbay_engine.Enqueued_group_inbox _
    | Patchbay_engine.Announce_stall _
    | Patchbay_engine.Emit_derived_trigger _
    | Patchbay_engine.Quorum_understaffed _
    | Patchbay_engine.Trigger_addon_refresh _
    | Patchbay_engine.Trigger_addon_act _
    | Patchbay_engine.Trigger_fusion_deliberate _ ->
        Alcotest.failf "%s: expected a wake" label
  in
  (match
     List.filter
       (function
         | Patchbay_engine.Wake_keeper _ -> true
         | Patchbay_engine.Enqueued_group_inbox _
         | Patchbay_engine.Announce_stall _
         | Patchbay_engine.Emit_derived_trigger _
         | Patchbay_engine.Quorum_understaffed _
         | Patchbay_engine.Trigger_addon_refresh _
         | Patchbay_engine.Trigger_addon_act _
         | Patchbay_engine.Trigger_fusion_deliberate _ ->
             false)
       fx1
   with
  | [ wake ] -> check_wake "the direct wake" ~keeper:"lead" ~cable:"c-lead" wake
  | wakes -> Alcotest.failf "expected one wake, got %d" (List.length wakes));
  (match Patchbay_engine.group_inbox st1 ~group_id:reviewers with
  | [ item ] ->
      Alcotest.(check string) "the queued item keeps the jack"
        (Patchbay_first_class.out_jack_to_string from_builders)
        (Patchbay_first_class.out_jack_to_string
           (only_source "the queued item" item.sources).from_jack)
  | items -> Alcotest.failf "expected one queued item, got %d" (List.length items));
  let reloaded =
    match
      Patchbay_engine.state_of_yojson (Patchbay_engine.state_to_yojson st1)
    with
    | Ok st -> st
    | Error detail -> Alcotest.fail detail
  in
  match
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"r1" reloaded
  with
  | _, Some wake ->
      check_wake "the drained wake, after a reload" ~keeper:"r1" ~cable:"c-review"
        wake
  | _, None -> Alcotest.fail "r1 drains nothing"

let test_engine_dispatch_one_exclude_actor_and_work_stealing () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"review-dispatch"
      {|
[patch]
name = "Dispatch review"

[[cables]]
id = "submit-to-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "has_ref:task"
exclude_actor = true
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  (* Author "r1" is idle in reviewers but excluded -> picks "r2" *)
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [
            ("r1", Patchbay_engine.Member_idle);
            ("r2", Patchbay_engine.Member_idle);
            ("r3", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let env1 : Patchbay_signal.trigger_envelope =
    {
      event_id = "e1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "rev1" ];
      actor = Some "r1";
    }
  in
  let st1, fx1 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state env1
  in
  Alcotest.(check (list string))
    "excludes author r1 and picks r2" [ "r2" ] (woke_keepers fx1);
  (* Next task with author None round-robins past cursor *)
  let env2 : Patchbay_signal.trigger_envelope =
    {
      env1 with
      event_id = "e2";
      subject_key = "task-2";
      refs = [ task_ref "task-2" "rev1" ];
      actor = Some "r1";
    }
  in
  let st2, fx2 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st1 env2
  in
  Alcotest.(check (list string)) "round-robin picks r3" [ "r3" ] (woke_keepers fx2);
  (* All eligible reviewers busy -> enqueued into durable group_inboxes *)
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members =
          [
            ("r1", Patchbay_engine.Member_idle);
            ("r2", Patchbay_engine.Member_busy);
            ("r3", Patchbay_engine.Member_busy);
          ];
      };
    ]
  in
  let env3 : Patchbay_signal.trigger_envelope =
    {
      env1 with
      event_id = "e3";
      subject_key = "task-3";
      refs = [ task_ref "task-3" "rev1" ];
      actor = Some "r1";
    }
  in
  let st3, fx3 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st2 env3
  in
  (match fx3 with
  | [ Patchbay_engine.Enqueued_group_inbox item ] ->
      Alcotest.(check string) "queued patch_id" "review-dispatch"
        (only_source "queued" item.sources).patch_id;
      Alcotest.(check string) "queued task-3" "task-3" item.envelope.subject_key;
      Alcotest.(check (option string))
        "exclude_actor preserved" (Some "r1") item.exclude_actor
  | _ -> Alcotest.fail "expected single Enqueued_group_inbox");
  Alcotest.(check int)
    "inbox depth 1" 1
    (List.length (Patchbay_engine.group_inbox st3 ~group_id:reviewers));
  (* Durable group_inboxes + group_rr_cursor JSON round-trip *)
  let st3_json = Patchbay_engine.state_to_yojson st3 in
  let st3 =
    match Patchbay_engine.state_of_yojson st3_json with
    | Ok restored ->
        Alcotest.(check string)
          "inbox+cursor JSON stable"
          (Yojson.Safe.to_string st3_json)
          (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
        restored
    | Error msg -> Alcotest.failf "inbox state_of_yojson failed: %s" msg
  in
  (* Excluded author r1 turning idle must NOT steal own review *)
  let st3b, drained_author =
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"r1" st3
  in
  Alcotest.(check bool) "author gets None" true (Option.is_none drained_author);
  (* Eligible r3 finishing first steals task-3 *)
  let st4, drained_r3 =
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"r3" st3b
  in
  (match drained_r3 with
  | Some (Patchbay_engine.Wake_keeper { keeper_name = "r3"; sources; envelope; _ })
    ->
      Alcotest.(check string) "from submit-to-review" "submit-to-review"
        (only_source "drained" sources).cable_id;
      Alcotest.(check string) "stole task-3" "task-3" envelope.subject_key
  | _ -> Alcotest.fail "expected Wake_keeper for r3");
  Alcotest.(check int)
    "inbox drained to 0" 0
    (List.length (Patchbay_engine.group_inbox st4 ~group_id:reviewers))

let test_engine_route_owner_broadcast_and_quorum () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let planners = must_id "planners" in
  let patch =
    must_parse_patch ~id:"poly-jacks"
      {|
[patch]
name = "Polyphonic jacks"

[[cables]]
id = "reject-to-owner"
from = "group:reviewers.out.verdict_rejected"
to = "group:builders.in.route_owner"
wake = "now"
when = "verdict:rejected"
exclude_actor = true

[[cables]]
id = "bcast"
from = "domain:artifacts.out.artifact_published"
to = "group:builders.in.broadcast"
wake = "at_tick"
exclude_actor = true

[[cables]]
id = "quorum-2"
from = "domain:tasks.out.task_submitted"
to = "group:planners.in.quorum:2"
wake = "now"
exclude_actor = true
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("b1", Patchbay_engine.Member_idle);
            ("b2", Patchbay_engine.Member_busy);
          ];
      };
      {
        group_id = planners;
        members =
          [
            ("p1", Patchbay_engine.Member_idle);
            ("p2", Patchbay_engine.Member_busy);
            ("p3", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  (* Sticky route_owner picks b2 even though b2 is busy *)
  let rej_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "r1";
      source = Patchbay_first_class.Mod_group reviewers;
      subject_key = "task-9";
      fact =
        Patchbay_signal.Verification_verdict
          { verdict = Patchbay_signal.Verdict_rejected; producer = None };
      refs = [ verification_ref "v1" "vr1" ];
      actor = Some "rev-a";
    }
  in
  let st1, fx_owner =
    step_no_turns ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "b2")
      Patchbay_engine.empty_state rej_env
  in
  Alcotest.(check (list string)) "sticky owner b2" [ "b2" ] (woke_keepers fx_owner);
  (* Missing owner falls back to dispatch_one (picks idle b1) *)
  let rej_env2 = { rej_env with event_id = "r2"; subject_key = "task-10" } in
  let st2, fx_fb =
    step_no_turns ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> Some "outsider")
      st1 rej_env2
  in
  Alcotest.(check (list string)) "fallback idle b1" [ "b1" ] (woke_keepers fx_fb);
  (* Broadcast excludes actor b1 *)
  let bcast_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "bc1";
      source = Patchbay_first_class.Mod_artifacts;
      subject_key = "g-1";
      fact = Patchbay_signal.Artifact_published;
      refs = [ artifact_ref "a1" "ar1" ];
      actor = Some "b1";
    }
  in
  let st3, fx_bc =
    step_no_turns ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st2 bcast_env
  in
  Alcotest.(check (list string)) "broadcast excludes b1" [ "b2" ] (woke_keepers fx_bc);
  (* Quorum:2 picks 2 idle planners p1, p3 *)
  let q_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "q1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "qt-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "qt-1" "rev1" ];
      actor = None;
    }
  in
  let st4, fx_q =
    step_no_turns ~patches ~eval_gate ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st3 q_env
  in
  Alcotest.(check (list string))
    "quorum prefers idle p1, p3" [ "p1"; "p3" ] (woke_keepers fx_q);
  (* Quorum:2 understaffed when roster has only 1 eligible member *)
  let small_roster : Patchbay_engine.group_roster list =
    [ { group_id = planners; members = [ ("p1", Patchbay_engine.Member_idle) ] } ]
  in
  let q_env2 = { q_env with event_id = "q2"; subject_key = "qt-2" } in
  let st5, fx_under =
    step_no_turns ~patches ~eval_gate ~rosters:small_roster
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st4 q_env2
  in
  (match fx_under with
  | [
      Patchbay_engine.Quorum_understaffed
        { required = 2; eligible = 1; cable_id = "quorum-2"; _ };
    ] ->
      ()
  | _ -> Alcotest.fail "expected Quorum_understaffed");
  Alcotest.(check (option string))
    "understaffed does not record sample_hold digest" None
    (Patchbay_engine.last_sample_hold_digest st5 ~patch_id:"poly-jacks"
       ~cable_id:"quorum-2" ~subject_key:"qt-2" ~actor:None);
  (* Duplicate roster entries are deduplicated before quorum sizing *)
  let dup_roster : Patchbay_engine.group_roster list =
    [
      {
        group_id = planners;
        members =
          [
            ("p1", Patchbay_engine.Member_idle);
            ("p1", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let _, fx_dup =
    step_no_turns ~patches ~eval_gate ~rosters:dup_roster
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st5 { q_env with event_id = "q3"; subject_key = "qt-1" }
  in
  match fx_dup with
  | [
      Patchbay_engine.Quorum_understaffed
        { required = 2; eligible = 1; cable_id = "quorum-2"; _ };
    ] ->
      ()
  | _ ->
      Alcotest.fail
        "expected duplicate roster entry to deduplicate and report Quorum_understaffed before S&H"

let stalled_sources effects =
  List.filter_map
    (function
      | Patchbay_engine.Announce_stall { envelope = { source; _ }; _ } ->
          Some (Patchbay_first_class.module_addr_to_string source)
      | _ -> None)
    effects

let test_engine_sample_and_hold_dual_point () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let patch =
    must_parse_patch ~id:"feedback-loop"
      {|
[patch]
name = "Build-review feedback with stall escalation"

[[cables]]
id = "submit-to-review"
from = "group:builders.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "has_ref:task"
exclude_actor = true

[[cables]]
id = "stalled-to-architects"
from = "group:reviewers.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let world = wake_world () in
  let step st env =
    let st', fx =
      Patchbay_engine.step_trigger ~wakes:(world_fates world) ~patches
        ~eval_gate ~rosters ~owner_of_subject st env
    in
    world_sent world fx;
    (st', fx)
  in
  let held st =
    Patchbay_engine.last_sample_hold_digest st ~patch_id:"feedback-loop"
      ~cable_id:"submit-to-review" ~subject_key:"t1" ~actor:(Some "bob")
  in
  let submit_d1 : Patchbay_signal.trigger_envelope =
    {
      event_id = "s1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "t1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t1" "d1" ];
      actor = Some "bob";
    }
  in
  let submit_d2 = { submit_d1 with refs = [ task_ref "t1" "d2" ] } in
  (* 1. The first submit wakes rev-1. *)
  let st1, fx1 = step Patchbay_engine.empty_state submit_d1 in
  Alcotest.(check (list string)) "initial submit wakes rev-1" [ "rev-1" ]
    (woke_keepers fx1);
  (* 2. Until rev-1's turn starts, the cable sends nothing more, not even a new
        revision, and it is not a stall. *)
  let st2, fx2 = step st1 { submit_d2 with event_id = "s2" } in
  Alcotest.(check (list string)) "pending wake coalesces" [] (woke_keepers fx2);
  Alcotest.(check (list string)) "coalescing is not a stall" []
    (stalled_sources fx2);
  Alcotest.(check (option string)) "coalescing keeps the held value" (held st1)
    (held st2);
  (* 3. rev-1's turn starts. The unchanged d1 blocks at group:reviewers and
        escalates to arch-1. *)
  turn_starts world "rev-1";
  let st4, fx4 = step st2 { submit_d1 with event_id = "s3" } in
  Alcotest.(check (list string)) "stall from the target group" [ "group:reviewers" ]
    (stalled_sources fx4);
  Alcotest.(check (list string)) "unchanged d1 escalates to arch-1" [ "arch-1" ]
    (woke_keepers fx4);
  (* 4. The same block again announces nothing. *)
  let st5, fx5 = step st4 { submit_d1 with event_id = "s4" } in
  Alcotest.(check (list string)) "second block is quiet" [] (stalled_sources fx5);
  Alcotest.(check (list string)) "second block wakes nobody" [] (woke_keepers fx5);
  (* 5. A new revision wakes rev-1 again. *)
  let st6, fx6 = step st5 { submit_d2 with event_id = "s5" } in
  Alcotest.(check (list string)) "new rev d2 wakes rev-1" [ "rev-1" ]
    (woke_keepers fx6);
  (* 6. The pending wake survives a JSON round trip. *)
  let restored =
    let j = Patchbay_engine.state_to_yojson st6 in
    match Patchbay_engine.state_of_yojson j with
    | Ok restored ->
        Alcotest.(check string)
          "state JSON stable" (Yojson.Safe.to_string j)
          (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
        restored
    | Error msg -> Alcotest.failf "state_of_yojson failed: %s" msg
  in
  let submit_d3 = { submit_d1 with event_id = "s6"; refs = [ task_ref "t1" "d3" ] } in
  let _, fx7 = step restored submit_d3 in
  Alcotest.(check (list string)) "restored pending wake still coalesces" []
    (woke_keepers fx7);
  (* 7. Only a turn of the Keeper the wake went to releases the cable. *)
  turn_starts world "arch-1";
  let _, fx8 = step restored submit_d3 in
  Alcotest.(check (list string)) "another Keeper's turn releases nothing" []
    (woke_keepers fx8);
  turn_starts world "rev-1";
  let _, fx9 = step restored submit_d3 in
  Alcotest.(check (list string)) "rev-1's turn releases the cable" [ "rev-1" ]
    (woke_keepers fx9)

let test_engine_join_gate_switch_and_json_round_trip () =
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"utilities-e2e"
      {|
[patch]
name = "Join, gate, and switch"

[[utilities]]
id = "release-join"
kind = "join"
slots = ["build", "qa", "docs"]

[[utilities]]
id = "ok-gate"
kind = "gate"
gate = "approval_clear"

[[utilities]]
id = "verdict-sw"
kind = "switch"
branches = ["ok=verdict:approved", "fix=verdict:rejected"]

[[cables]]
id = "build-slot"
from = "keeper:ci-bot.out.artifact_published"
to = "utility:release-join.in.slot:build"
wake = "now"

[[cables]]
id = "qa-slot"
from = "keeper:qa-bot.out.artifact_published"
to = "utility:release-join.in.slot:qa"
wake = "now"

[[cables]]
id = "docs-slot"
from = "keeper:doc-bot.out.artifact_published"
to = "utility:release-join.in.slot:docs"
wake = "now"

[[cables]]
id = "join-out"
from = "utility:release-join.out.fire"
to = "utility:ok-gate.in.trigger"
wake = "now"

[[cables]]
id = "gate-out"
from = "utility:ok-gate.out.fire"
to = "keeper:release-mgr.in.inbox"
wake = "now"

[[cables]]
id = "verdict-in"
from = "group:reviewers.out.all"
to = "utility:verdict-sw.in.trigger"
wake = "now"

[[cables]]
id = "sw-fix"
from = "utility:verdict-sw.out.branch:fix"
to = "keeper:fixer.in.inbox"
wake = "now"
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let rosters = [] in
  let owner_of_subject ~subject_key:_ = None in
  let check_prog label st expected =
    let got =
      Patchbay_engine.join_progress ~patches st ~patch_id:"utilities-e2e"
        ~utility_id:(must_id "release-join") ~subject_key:"rel-1"
    in
    Alcotest.(check (pair int int)) label expected got
  in
  let mk_art bot ev aid =
    {
      Patchbay_signal.event_id = ev;
      source = Patchbay_first_class.Mod_keeper bot;
      subject_key = "rel-1";
      fact = Patchbay_signal.Artifact_published;
      refs = [ artifact_ref aid ("sha-" ^ aid) ];
      actor = Some bot;
    }
  in
  check_prog "initial 0/3" Patchbay_engine.empty_state (0, 3);
  let st1, fx1 =
    step_no_turns ~patches ~eval_gate ~rosters ~owner_of_subject
      Patchbay_engine.empty_state (mk_art "ci-bot" "e1" "build-pkg")
  in
  Alcotest.(check int) "no fire at 1/3" 0 (List.length fx1);
  check_prog "after build 1/3" st1 (1, 3);
  let st2, fx2 =
    step_no_turns ~patches ~eval_gate ~rosters ~owner_of_subject
      st1 (mk_art "qa-bot" "e2" "qa-report")
  in
  Alcotest.(check int) "no fire at 2/3" 0 (List.length fx2);
  check_prog "after qa 2/3" st2 (2, 3);
  (* Switch routes rejected verdict to fixer *)
  let st2b, fx_sw =
    step_no_turns ~patches ~eval_gate ~rosters ~owner_of_subject
      st2
      {
        event_id = "v-rej";
        source = Patchbay_first_class.Mod_group reviewers;
        subject_key = "rel-1";
        fact =
          Patchbay_signal.Verification_verdict
            { verdict = Patchbay_signal.Verdict_rejected; producer = None };
        refs = [ verification_ref "v1" "vr1" ];
        actor = Some "rev-a";
      }
  in
  Alcotest.(check (list string)) "switch fix branch" [ "fixer" ]
    (woke_keepers fx_sw);
  (* JSON state round-trip while barrier is at [2/3] with sample_hold populated *)
  let json = Patchbay_engine.state_to_yojson st2b in
  let st_restored =
    match Patchbay_engine.state_of_yojson json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "state_of_yojson failed: %s" msg
  in
  Alcotest.(check string)
    "canonical JSON round-trip"
    (Yojson.Safe.to_string json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson st_restored));
  check_prog "restored 2/3" st_restored (2, 3);
  (* Unknown field in JSON rejected strictly *)
  (match json with
  | `Assoc fields -> (
      match
        Patchbay_engine.state_of_yojson (`Assoc (("extra", `Bool true) :: fields))
      with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "expected unknown JSON field rejection")
  | _ -> Alcotest.fail "expected JSON object");
  (* 3rd slot completes barrier, emits bundled Barrier_released with all 3 refs, passes Gate -> release-mgr *)
  let st3, fx3 =
    step_no_turns ~patches ~eval_gate ~rosters ~owner_of_subject
      st_restored (mk_art "doc-bot" "e3" "release-notes")
  in
  check_prog "cleared after release 0/3" st3 (0, 3);
  Alcotest.(check (list string))
    "woke release-mgr via gate" [ "release-mgr" ] (woke_keepers fx3);
  let bundled_ref_ids =
    List.find_map
      (function
        | Patchbay_engine.Emit_derived_trigger
            { fact = Patchbay_signal.Barrier_released; refs; _ } ->
            Some (List.map (fun (r : Patchbay_first_class.payload_ref) -> r.id) refs)
        | _ -> None)
      fx3
  in
  Alcotest.(check (option (list string)))
    "bundled 3 artifact refs in slot order"
    (Some [ "build-pkg"; "qa-report"; "release-notes" ])
    bundled_ref_ids

let test_patchbay_toml_tool_and_addon_jacks () =
  let raw =
    {|
[patch]
name = "Tool and bidirectional addon wiring"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-called-audit"
from = "tool:masc_transition.out.called"
to = "keeper:auditor.in.inbox"
wake = "carry"
exclude_actor = false

[[cables]]
id = "tool-failed-alert"
from = "tool:masc_transition.out.failed"
to = "keeper:oncall.in.inbox"
wake = "now"
exclude_actor = false

[[cables]]
id = "publish-card-act"
from = "domain:artifacts.out.artifact_published"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "action-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let doc = must_parse_patch ~id:"tool-addon-wiring" raw in
  let rendered = Patchbay_toml.to_toml_string doc in
  let reparsed = must_parse_patch ~id:"tool-addon-wiring" rendered in
  Alcotest.(check string)
    "tool/addon canonical toml stable" rendered
    (Patchbay_toml.to_toml_string reparsed);
  Alcotest.(check int) "5 cables parsed" 5 (List.length reparsed.cables);
  Alcotest.(check bool)
    "has_operator_authority_cable true" true
    (Patchbay_toml.has_operator_authority_cable reparsed);
  (* Reject tool: as to_jack.target (output-only module) *)
  (match
     Patchbay_toml.parse_toml ~id:"bad-tool-target"
       "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:tasks.out.task_submitted\"\nto = \"tool:masc_transition.in.refresh\"\n"
   with
  | Error (Patchbay_toml.Invalid_schema msg) ->
      Alcotest.(check string)
        "the refusal names the output-only module"
        "[[cables]][0].to: tool:masc_transition is output-only and has no In jacks"
        msg
  | Error other ->
      Alcotest.failf "expected Invalid_schema for a tool in jack, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "expected tool: as to_jack.target to be rejected");
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"bad-schema" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected Invalid_schema, got Ok" label
  in
  expect_schema "blank tool name"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:  .out.called\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_schema "invalid tool out port"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.task_submitted\"\nto = \"addon:run1/wkbl.in.refresh\"\n";
  expect_schema "blank addon action_completed"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.action_completed: \"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "blank addon act"
    "[patch]\nname = \"x\"\noperator_authority = true\n[[cables]]\nid = \"c\"\nfrom = \"tool:masc_transition.out.succeeded\"\nto = \"addon:run1/pub.in.act:\"\n";
  expect_schema "in.act requires operator_authority = true"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"domain:artifacts.out.artifact_published\"\nto = \"addon:run1/pub.in.act:publish_card\"\n";
  (* A '.' separates a module from its port, so no identifier inside a jack
     may hold one, and a utility is named by a slug. *)
  expect_schema "keeper name with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"keeper:dev.one.out.turn_closed\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "tool name with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"tool:fs.read.out.succeeded\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "addon output_id with '.'"
    "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"addon:run1/pub.out.report.v1\"\nto = \"keeper:alice.in.inbox\"\n";
  expect_schema "utility id that is not a slug"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"join_a\"\nkind = \"join\"\nslots = [\"a\", \"b\"]\n";
  (* A slot or branch no jack can name is refused where it is declared. *)
  expect_schema "join slot with '.'"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"j\"\nkind = \"join\"\nslots = [\"a.b\", \"c\"]\n";
  expect_schema "switch branch with '.'"
    "[patch]\nname = \"x\"\n[[utilities]]\nid = \"sw\"\nkind = \"switch\"\nbranches = [\"ok.x=verdict:approved\", \"fix=verdict:rejected\"]\n";
  ignore
    (must_parse_patch ~id:"plain-utilities"
       "[patch]\nname = \"x\"\n[[utilities]]\nid = \"j\"\nkind = \"join\"\nslots = [\"a\", \"b\"]\n[[utilities]]\nid = \"sw\"\nkind = \"switch\"\nbranches = [\"ok=verdict:approved\", \"fix=verdict:rejected\"]\n");
  (* in.route_owner sends to the owner of a task, so its source has to carry
     a task pointer. *)
  let route_owner_from source =
    Patchbay_toml.parse_toml ~id:"route-owner"
      (Printf.sprintf
         "[patch]\nname = \"x\"\n[[cables]]\nid = \"c\"\nfrom = \"%s\"\nto = \"group:reviewers.in.route_owner\"\n"
         source)
  in
  (match route_owner_from "group:builders.out.all_idle" with
  | Error
      (Patchbay_toml.Invalid_graph
        [
          Patchbay_signal.Invalid_jack
            {
              cable_id = "c";
              error = Patchbay_first_class.Disjoint_payload_refs _;
            };
        ]) ->
      ()
  | Error other ->
      Alcotest.failf "route_owner without a task pointer: got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ ->
      Alcotest.fail "route_owner from a source with no task pointer was accepted");
  (match route_owner_from "domain:tasks.out.task_submitted" with
  | Ok _ -> ()
  | Error err ->
      Alcotest.failf "route_owner from a task source: %s"
        (Patchbay_toml.parse_error_to_string err))

let test_engine_tool_addon_actuation_and_json_round_trip () =
  let builders = must_id "builders" in
  let reviewers = must_id "reviewers" in
  let architects = must_id "architects" in
  let patch =
    must_parse_patch ~id:"tool-addon-e2e"
      {|
[patch]
name = "Tools and bidirectional addon routing"
operator_authority = true

[[cables]]
id = "tool-refresh"
from = "tool:masc_transition.out.succeeded"
to = "addon:run1/wkbl.in.refresh"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-failed-queue"
from = "tool:masc_transition.out.failed"
to = "group:reviewers.in.dispatch_one"
wake = "now"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "tool-ok-queue"
from = "tool:masc_transition.out.succeeded"
to = "group:reviewers.in.dispatch_one"
wake = "carry"
when = "tool:masc_transition"
exclude_actor = false

[[cables]]
id = "builder-act-pub"
from = "group:builders.out.artifact_published"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"
exclude_actor = false

[[cables]]
id = "builder-stalled-esc"
from = "group:builders.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
exclude_actor = false

[[cables]]
id = "pub-done-review"
from = "addon:run1/pub.out.action_completed:publish_card"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
  in
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_idle : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_idle) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  let rosters_busy : Patchbay_engine.group_roster list =
    [
      {
        group_id = reviewers;
        members = [ ("rev-1", Patchbay_engine.Member_busy) ];
      };
      {
        group_id = architects;
        members = [ ("arch-1", Patchbay_engine.Member_idle) ];
      };
    ]
  in
  (* 1. tool:masc_transition.out.succeeded -> Trigger_addon_refresh *)
  let tool_ok_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-42";
      fact = Patchbay_signal.Tool_succeeded { tool_name = "masc_transition" };
      refs = [ task_ref "task-42" "rev-1" ];
      actor = Some "bob";
    }
  in
  let st1, fx1 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject Patchbay_engine.empty_state tool_ok_env
  in
  let has_refresh fx =
    List.exists
      (function
        | Patchbay_engine.Trigger_addon_refresh
            { run_id = "run1"; installation_id = "wkbl"; cable_id = "tool-refresh"; _ }
          ->
            true
        | _ -> false)
      fx
  in
  Alcotest.(check bool) "emits Trigger_addon_refresh" true (has_refresh fx1);
  Alcotest.(check (option string))
    "records sample_hold digest for addon refresh"
    (Some "task:7:task-42@5:rev-1")
    (Patchbay_engine.last_sample_hold_digest st1 ~patch_id:"tool-addon-e2e"
       ~cable_id:"tool-refresh" ~subject_key:"task-42" ~actor:(Some "bob"));
  (* 2. Duplicate digest on tool-refresh suppresses Trigger_addon_refresh and emits Patch_stalled *)
  let st2, fx2 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st1 { tool_ok_env with event_id = "te-2" }
  in
  Alcotest.(check bool) "duplicate refresh suppressed" false (has_refresh fx2);
  let has_stalled fx =
    List.exists
      (function
        | Patchbay_engine.Announce_stall _ -> true
        | _ -> false)
      fx
  in
  Alcotest.(check bool) "duplicate refresh emits Patch_stalled" true
    (has_stalled fx2);
  (* 3. Advancing digest re-enables Trigger_addon_refresh *)
  let st3, fx3 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st2
      { tool_ok_env with event_id = "te-3"; refs = [ task_ref "task-42" "rev-2" ] }
  in
  Alcotest.(check bool) "new digest fires Trigger_addon_refresh" true
    (has_refresh fx3);
  (* A carry wake starts no turn, so rev-1 stays idle for te-3 too. *)
  Alcotest.(check (list string))
    "rev-1, idle now, takes the succeeded item that waited, then te-3"
    [ "rev-1<te-1>"; "rev-1<te-3>" ]
    (List.filter_map
       (function
         | Patchbay_engine.Wake_keeper { keeper_name; envelope; _ } ->
             Some (keeper_name ^ "<" ^ envelope.event_id ^ ">")
         | _ -> None)
       fx3);
  (* 4. group:builders.out.artifact_published -> Trigger_addon_act + S&H out.stalled escalation *)
  let art_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ae-1";
      source = Patchbay_first_class.Mod_group builders;
      subject_key = "card-7";
      fact = Patchbay_signal.Artifact_published;
      refs = [ artifact_ref "card-7" "sha-1" ];
      actor = Some "bob";
    }
  in
  let st4, fx4 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st3 art_env
  in
  let extract_acts fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_addon_act
            {
              patch_id;
              authority;
              run_id;
              installation_id;
              action_id;
              subject_key;
              revision_digest;
              request_id;
              cable_id;
              envelope = _;
            } ->
            Some
              ( patch_id,
                authority,
                run_id,
                installation_id,
                action_id,
                subject_key,
                revision_digest,
                request_id,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_fusion_deliberate _
        | Patchbay_engine.Trigger_addon_refresh _ ->
            None)
      fx
  in
  let act4_req_id =
    match extract_acts fx4 with
    | [
        ( patch_id,
          authority,
          run_id,
          installation_id,
          action_id,
          subject_key,
          revision_digest,
          request_id,
          cable_id );
      ] ->
        Alcotest.(check string) "act patch_id" "tool-addon-e2e" patch_id;
        Alcotest.(check bool) "act authority is Operator_declared" true
          (match authority with Patchbay_engine.Operator_declared -> true);
        Alcotest.(check string) "act run_id" "run1" run_id;
        Alcotest.(check string) "act installation_id" "pub" installation_id;
        Alcotest.(check string) "act action_id" "publish_card" action_id;
        Alcotest.(check string) "act cable_id" "builder-act-pub" cable_id;
        Alcotest.(check string) "act subject_key" "card-7" subject_key;
        Alcotest.(check string) "act revision_digest"
          "artifact:6:card-7@5:sha-1" revision_digest;
        Alcotest.(check bool) "act request_id has patchbay: prefix" true
          (String.starts_with ~prefix:"patchbay:" request_id);
        Alcotest.(check int) "act request_id sha256 hex length" (9 + 64)
          (String.length request_id);
        request_id
    | other ->
        Alcotest.failf "expected exactly 1 Trigger_addon_act, got %d"
          (List.length other)
  in
  let _, fx4_fresh =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state
      { art_env with event_id = "ae-replay-after-restart" }
  in
  (match extract_acts fx4_fresh with
  | [ (_, _, _, _, _, _, _, fresh_req_id, _) ] ->
      Alcotest.(check string)
        "deterministic request_id across fresh states" act4_req_id fresh_req_id
  | other ->
      Alcotest.failf "expected 1 fresh Trigger_addon_act, got %d"
        (List.length other));
  let _, fx4_next_rev =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject Patchbay_engine.empty_state
      { art_env with event_id = "ae-rev2"; refs = [ artifact_ref "card-7" "sha-2" ] }
  in
  (match extract_acts fx4_next_rev with
  | [ (_, _, _, _, _, _, _, rev2_req_id, _) ] ->
      Alcotest.(check bool)
        "distinct request_id for distinct revision" false
        (String.equal act4_req_id rev2_req_id)
  | other ->
      Alcotest.failf "expected 1 rev2 Trigger_addon_act, got %d"
        (List.length other));
  let has_act fx = extract_acts fx <> [] in
  let st5, fx5 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st4 { art_env with event_id = "ae-2" }
  in
  Alcotest.(check bool) "duplicate addon act suppressed" false (has_act fx5);
  Alcotest.(check (list string))
    "addon act stall escalates via out.stalled to arch-1" [ "arch-1" ]
    (woke_keepers fx5);
  (* 4b. Re-injected Patch_stalled cannot fire out.all -> in.act / in.refresh *)
  let stall_guard_patch =
    must_parse_patch ~id:"stall-reentry-guard"
      {|
[patch]
name = "Stall re-entry guard"
operator_authority = true

[[cables]]
id = "addon-all-to-act"
from = "addon:run1/wkbl.out.all"
to = "addon:run1/pub.in.act:publish_card"
wake = "now"

[[cables]]
id = "group-all-to-refresh"
from = "group:builders.out.all"
to = "addon:run1/wkbl.in.refresh"
wake = "now"

[[cables]]
id = "group-stalled-esc"
from = "group:builders.out.stalled"
to = "group:architects.in.dispatch_one"
wake = "now"
|}
  in
  let _, fx_stall_addon =
    step_no_turns ~patches:[ stall_guard_patch ] ~eval_gate
      ~rosters:rosters_idle ~owner_of_subject Patchbay_engine.empty_state
      {
        event_id = "st-addon";
        source =
          Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "wkbl" };
        subject_key = "card-7";
        fact = Patchbay_signal.Patch_stalled;
        refs = [ artifact_ref "card-7" "sha-1" ];
        actor = None;
      }
  in
  Alcotest.(check int)
    "re-injected Patch_stalled does not fire addon out.all -> in.act" 0
    (List.length fx_stall_addon);
  let _, fx_stall_group =
    step_no_turns ~patches:[ stall_guard_patch ] ~eval_gate
      ~rosters:rosters_idle ~owner_of_subject Patchbay_engine.empty_state
      {
        event_id = "st-group";
        source = Patchbay_first_class.Mod_group builders;
        subject_key = "card-7";
        fact = Patchbay_signal.Patch_stalled;
        refs = [ artifact_ref "card-7" "sha-1" ];
        actor = None;
      }
  in
  Alcotest.(check bool)
    "re-injected Patch_stalled does not fire group out.all -> in.refresh" false
    (List.exists
       (function
         | Patchbay_engine.Trigger_addon_refresh _ -> true
         | _ -> false)
       fx_stall_group);
  Alcotest.(check (list string))
    "re-injected Patch_stalled still routes to Out_stalled" [ "arch-1" ]
    (woke_keepers fx_stall_group);
  (* 5. addon:run1/pub.out.action_completed:publish_card -> group:reviewers.in.dispatch_one *)
  let act_other_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ac-0";
      source =
        Patchbay_first_class.Mod_addon { run_id = "run1"; installation_id = "pub" };
      subject_key = "card-7";
      fact = Patchbay_signal.Addon_action_completed { action_id = "other" };
      refs = [ artifact_ref "card-7" "sha-1" ];
      actor = None;
    }
  in
  let st5b, fx_other =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st5 act_other_env
  in
  Alcotest.(check int) "other action_id ignored" 0 (List.length fx_other);
  let act_done_env =
    {
      act_other_env with
      event_id = "ac-1";
      fact =
        Patchbay_signal.Addon_action_completed { action_id = "publish_card" };
    }
  in
  let st6, fx6 =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_idle
      ~owner_of_subject st5b act_done_env
  in
  Alcotest.(check (list string))
    "action_completed wakes rev-1" [ "rev-1" ] (woke_keepers fx6);
  (* 6. Queue Tool_failed and Addon_action_completed envelopes into inbox for full JSON round-trip *)
  let tool_fail_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "tf-1";
      source = Patchbay_first_class.Mod_tool "masc_transition";
      subject_key = "task-99";
      fact = Patchbay_signal.Tool_failed { tool_name = "masc_transition" };
      refs = [ task_ref "task-99" "rev-1" ];
      actor = Some "bob";
    }
  in
  let st7, _ =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st6 tool_fail_env
  in
  let st8, _ =
    step_no_turns ~patches ~eval_gate ~rosters:rosters_busy
      ~owner_of_subject st7
      {
        act_done_env with
        event_id = "ac-2";
        subject_key = "card-8";
        refs = [ artifact_ref "card-8" "sha-2" ];
      }
  in
  (* Inbox now holds Tool_failed (st7) and Addon_action_completed (st8): rev-1
     took Tool_succeeded (st1) at step 3 *)
  Alcotest.(check int)
    "2 queued envelopes in reviewers inbox" 2
    (List.length (Patchbay_engine.group_inbox st8 ~group_id:reviewers));
  let json = Patchbay_engine.state_to_yojson st8 in
  let restored =
    match Patchbay_engine.state_of_yojson json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "tool/addon state_of_yojson failed: %s" msg
  in
  Alcotest.(check string)
    "Mod_tool + new facts canonical JSON round-trip"
    (Yojson.Safe.to_string json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
  (* 7. Programmatic cable targeting Mod_tool is output-only no-op in engine *)
  let tool_target_patch : Patchbay_toml.patch_doc =
    {
      id = "prog-tool-target";
      name = "Programmatic tool target";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"noop-tool"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_transition")
            ~from_port:Patchbay_first_class.Out_tool_succeeded
            ~to_target:(Patchbay_first_class.Mod_tool "other_tool")
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let _, fx_noop =
    step_no_turns ~patches:[ tool_target_patch ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state tool_ok_env
  in
  Alcotest.(check int) "Mod_tool target is no-op" 0 (List.length fx_noop)

let test_engine_multi_patch_scoping_stall_isolation_and_strict_json () =
  (* Two enabled patches sharing identical cable/utility ids stay isolated *)
  let make_p id =
    must_parse_patch ~id
      {|
[patch]
name = "Scoped patch"

[[utilities]]
id = "j"
kind = "join"
slots = ["a", "b"]

[[cables]]
id = "c-all"
from = "keeper:alice.out.all"
to = "keeper:bob.in.inbox"
wake = "now"

[[cables]]
id = "c-join-a"
from = "keeper:alice.out.artifact_published"
to = "utility:j.in.slot:a"
wake = "now"
|}
  in
  let p1 = make_p "patch-one" in
  let p2 = make_p "patch-two" in
  let p_off = { (make_p "patch-off") with enabled = false } in
  let patches = [ p1; p2; p_off ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "e1";
      source = Patchbay_first_class.Mod_keeper "alice";
      subject_key = "s1";
      fact = Patchbay_signal.Artifact_published;
      refs = [ artifact_ref "a1" "r1" ];
      actor = Some "alice";
    }
  in
  let st1, fx1 =
    step_no_turns ~patches ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state env
  in
  (* Both enabled patches record join/activity independently while merging
     Wake_keeper per (keeper_name, wake_id); disabled patch skipped *)
  Alcotest.(check (list string))
    "two enabled patches merge duplicate wake for (bob, e1)" [ "bob" ]
    (woke_keepers fx1);
  Alcotest.(check (pair int int))
    "patch-one join 1/2" (1, 2)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-one"
       ~utility_id:(must_id "j") ~subject_key:"s1");
  Alcotest.(check (pair int int))
    "patch-two join 1/2" (1, 2)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-two"
       ~utility_id:(must_id "j") ~subject_key:"s1");
  Alcotest.(check (pair int int))
    "disabled patch join returns 0/0" (0, 0)
    (Patchbay_engine.join_progress ~patches st1 ~patch_id:"patch-off"
       ~utility_id:(must_id "j") ~subject_key:"s1");
  (* Derived Patch_stalled does NOT re-wake Out_all cable 'c-all' *)
  let _, fx_dup =
    step_no_turns ~patches:[ p1 ] ~eval_gate ~rosters:[]
      ~owner_of_subject st1 { env with event_id = "e2" }
  in
  Alcotest.(check (list string))
    "Out_all not re-woken by derived Patch_stalled" []
    (woke_keepers fx_dup);
  (* Duplicate keys and blank identifiers rejected by state_of_yojson *)
  let dup_digest_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("join_arrivals", `List []);
        ( "sample_hold_digests",
          `List
            [
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "c1");
                  ("subject_key", `String "s1");
                  ("actor", `Null);
                  ("digest", `String "d1");
                  ("announced", `Bool false);
                ];
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "c1");
                  ("subject_key", `String "s1");
                  ("actor", `Null);
                  ("digest", `String "d2");
                  ("announced", `Bool false);
                ];
            ] );
        ("sent_wakes", `List []);
        ("progress", empty_progress_json);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
        ("group_woken_refs", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson dup_digest_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected duplicate sample_hold_digests rejected");
  let blank_digest_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("join_arrivals", `List []);
        ( "sample_hold_digests",
          `List
            [
              `Assoc
                [
                  ("patch_id", `String "p1");
                  ("cable_id", `String "  ");
                  ("subject_key", `String "s1");
                  ("actor", `Null);
                  ("digest", `String "d1");
                  ("announced", `Bool false);
                ];
            ] );
        ("sent_wakes", `List []);
        ("progress", empty_progress_json);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
        ("group_woken_refs", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson blank_digest_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected blank cable_id in sample_hold_digests rejected");
  (* save_atomic validates canonical TOML round-trip before touching
     filesystem. Only the round-trip parse checks a cover, so an external
     cover URL reaches it; a blank insert id no longer does, because a patch
     with [[inserts]] is refused before the round-trip (#58026). *)
  with_temp_dir (fun config_root ->
      let bad_cover_doc : Patchbay_toml.patch_doc =
        {
          id = "bad-cover";
          name = "Bad cover";
          description = "";
          enabled = true;
          operator_authority = false;
          archetype = None;
          cover = Some "https://evil.example/x.png";
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      match
        Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
          ~existing:None bad_cover_doc
      with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "the round-trip parse names the cover" true
            (let needle = "cover" in
             let nl = String.length needle and ml = String.length msg in
             let rec loop i =
               i + nl <= ml
               && (String.equal (String.sub msg i nl) needle || loop (i + 1))
             in
             loop 0);
          Alcotest.(check bool)
            "patches dir not created on rejected save" false
            (Sys.file_exists (Patchbay_toml.patches_dir ~config_root))
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "an external cover is a rejection, not a disk failure: %s"
            msg
      | Ok () -> Alcotest.fail "expected an external cover rejected by save_atomic")

(* #58023: a disk the server cannot use is a storage failure, not a fault in
   the patch. A regular file sits where the patches directory belongs: the
   enabled save fails reading that directory for cross-patch cycles, the
   disabled save fails creating it, and each failure names its own step. *)
let test_save_atomic_storage_failure_is_not_a_rejection () =
  with_temp_dir (fun config_root ->
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patches_dir ~config_root)
           "not a directory"
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "seed a file at patches/ failed: %s" msg);
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
          description = "";
          enabled = true;
          operator_authority = false;
          archetype = None;
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      let step_name = function
        | Patchbay_toml.Read_patches_dir -> "Read_patches_dir"
        | Patchbay_toml.Make_patches_dir -> "Make_patches_dir"
        | Patchbay_toml.Write_patch_file -> "Write_patch_file"
      in
      List.iter
        (fun (enabled, expected) ->
          match
            Patchbay_toml.save_atomic ~config_root
              ~caller:Patchbay_toml.Operator ~existing:None
              { doc with enabled }
          with
          | Error (Patchbay_toml.Save_storage_failed { step; detail = _ }) ->
              Alcotest.(check string)
                (Printf.sprintf "enabled=%b names the failed step" enabled)
                (step_name expected) (step_name step)
          | Error (Patchbay_toml.Save_rejected msg) ->
              Alcotest.failf
                "enabled=%b: a disk failure came back as a rejection: %s"
                enabled msg
          | Ok () ->
              Alcotest.failf "enabled=%b: a save over a patches file succeeded"
                enabled)
        [
          (true, Patchbay_toml.Read_patches_dir);
          (false, Patchbay_toml.Make_patches_dir);
        ])

(* #58023: the write step itself fails. A directory sits where
   patches/<id>.toml belongs, so the atomic rename cannot replace it. The
   disabled save skips the cycle scan and reaches the write. *)
let test_save_atomic_write_failure_names_the_write_step () =
  with_temp_dir (fun config_root ->
      let path = Patchbay_toml.patch_file_path ~config_root ~id:"disk" in
      Fs_compat.mkdir_p path;
      let doc : Patchbay_toml.patch_doc =
        {
          id = "disk";
          name = "Disk";
          description = "";
          enabled = false;
          operator_authority = false;
          archetype = None;
          cover = None;
          mounted = [];
          bays = [];
          utilities = [];
          cables = [];
          inserts = [];
        }
      in
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None doc
       with
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.Write_patch_file; detail = _ }) ->
          ()
      | Error
          (Patchbay_toml.Save_storage_failed
             { step = Patchbay_toml.(Read_patches_dir | Make_patches_dir); detail })
        ->
          Alcotest.failf "the failure should name the write step: %s" detail
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf "a failed write came back as a rejection: %s" msg
      | Ok () -> Alcotest.fail "a save over a directory at <id>.toml succeeded");
      Alcotest.(check bool)
        "the directory at <id>.toml is still a directory" true
        (Sys.is_directory path))

let test_cross_patch_union_save_scan_and_engine () =
  let has_sub ~sub text =
    let sl = String.length sub and tl = String.length text in
    let rec loop i =
      if i > tl - sl then false
      else if String.equal (String.sub text i sl) sub then true
      else loop (i + 1)
    in
    sl = 0 || (tl >= sl && loop 0)
  in
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let p1 : Patchbay_toml.patch_doc =
    {
      id = "p1";
      name = "P1 a to b";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"ab" ~from_owner:a
            ~from_port:(Patchbay_first_class.Out_addon_output "x") ~to_target:b
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p2 : Patchbay_toml.patch_doc =
    {
      id = "p2";
      name = "P2 b to a";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"ba" ~from_owner:b
            ~from_port:(Patchbay_first_class.Out_addon_output "y") ~to_target:a
            ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p3 : Patchbay_toml.patch_doc =
    {
      id = "p3";
      name = "P3 healthy";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:"tk"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "alice")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
      inserts = [];
    }
  in
  let keeper = Patchbay_toml.Keeper "alice" in
  with_temp_dir (fun config_root ->
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p1
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p1 failed: %s"
            (save_error_text err));
      (* Enabled p2 closing cycle with p1 is refused naming 'p1' *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p2
       with
      | Ok () -> Alcotest.fail "expected cross-patch cycle save p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "save error names peer 'p1'" true (has_sub ~sub:"'p1'" msg);
          Alcotest.(check bool)
            "p2.toml not written on rejection" false
            (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p2")));
      (* Disabled p2 skips union-graph check and succeeds *)
      let p2_disabled = { p2 with enabled = false } in
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None
           p2_disabled
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save disabled p2 failed: %s"
            (save_error_text err));
      (* Toggling p2 enabled = false -> true is refused naming 'p1' *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper
           ~existing:(Some p2_disabled) p2
       with
      | Ok () -> Alcotest.fail "expected re-enable p2 to fail"
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a cross-patch cycle is a rejection, not a disk failure: %s"
            msg
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            "re-enable error names peer 'p1'" true (has_sub ~sub:"'p1'" msg));
      (* Offline cyclic p1.toml + p2.toml quarantined by scan_dir; p3 stays active *)
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:keeper ~existing:None p3
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "save p3 failed: %s"
            (save_error_text err));
      (match
         Fs_compat.save_file_atomic
           (Patchbay_toml.patch_file_path ~config_root ~id:"p2")
           (Patchbay_toml.to_toml_string p2)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "offline write p2 failed: %s" msg);
      let scan = Patchbay_toml.scan_dir ~config_root in
      Alcotest.(check (list string))
        "scan_dir keeps only unrelated p3 active" [ "p3" ]
        (List.map (fun (d : Patchbay_toml.patch_doc) -> d.id) scan.active_patches);
      let find_refused id =
        List.find_opt
          (fun (r : Patchbay_toml.refused_patch) -> String.equal r.id_or_file id)
          scan.refused_patches
      in
      (match find_refused "p1" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p1 names 'p2'" true (has_sub ~sub:"'p2'" detail)
      | _ -> Alcotest.fail "expected p1 quarantined with Refused_invalid_graph");
      (match find_refused "p2" with
      | Some { reason = Patchbay_toml.Refused_invalid_graph; detail; _ } ->
          Alcotest.(check bool)
            "quarantined p2 names 'p1'" true (has_sub ~sub:"'p1'" detail)
      | _ -> Alcotest.fail "expected p2 quarantined with Refused_invalid_graph"));
  (* step_trigger defense-in-depth skips cyclic p1/p2 while routing healthy p3 *)
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let _, fx_cyc =
    step_no_turns ~patches:[ p1; p2; p3 ] ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state
      {
        event_id = "ev-cyc";
        source = a;
        subject_key = "s1";
        fact = Patchbay_signal.Addon_output_committed { output_id = "x" };
        refs = [];
        actor = None;
      }
  in
  Alcotest.(check int)
    "step_trigger excludes cyclic p1/p2" 0 (List.length fx_cyc);
  let _, fx_ok =
    step_no_turns ~patches:[ p1; p2; p3 ] ~eval_gate ~rosters:[]
      ~owner_of_subject Patchbay_engine.empty_state
      {
        event_id = "ev-ok";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t1";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t1" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check (list string))
    "step_trigger still routes healthy p3" [ "alice" ] (woke_keepers fx_ok);
  (* Unflagged in-memory in.act patch fails closed in step_trigger *)
  let unflagged_act : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "unflagged";
      operator_authority = false;
      cables =
        [
          make_cable ~id:"bad-act"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted ~to_target:b
            ~to_port:(Patchbay_first_class.In_addon_act "do_it") ();
        ];
    }
  in
  let _, fx_unflagged =
    step_no_turns ~patches:[ unflagged_act ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state
      {
        event_id = "ev-unflagged";
        source = Patchbay_first_class.Mod_tasks;
        subject_key = "t2";
        fact = Patchbay_signal.Task_submitted;
        refs = [ task_ref "t2" "r1" ];
        actor = None;
      }
  in
  Alcotest.(check int)
    "unflagged in-memory in.act emits no effect" 0 (List.length fx_unflagged);
  (* Duplicate patch.id among enabled in-memory patches fails closed *)
  let dup_a : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-a-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "bob")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_b : Patchbay_toml.patch_doc =
    {
      p3 with
      id = "dup-patch";
      cables =
        [
          make_cable ~id:"dup-b-wake"
            ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "carol")
            ~to_port:Patchbay_first_class.In_keeper_inbox ();
        ];
    }
  in
  let dup_env : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-dup";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "t3";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t3" "r1" ];
      actor = None;
    }
  in
  let _, fx_dup =
    step_no_turns ~patches:[ dup_a; dup_b; p3 ] ~eval_gate
      ~rosters:[] ~owner_of_subject Patchbay_engine.empty_state dup_env
  in
  Alcotest.(check (list string))
    "duplicate patch.id excluded while distinct p3 still routes" [ "alice" ]
    (woke_keepers fx_dup)

let test_engine_cable_last_activity_and_json_compat () =
  let reviewers = must_id "reviewers" in
  let activity_testable =
    Alcotest.(option (triple string string (option (float 0.0))))
  in
  let patch_a =
    must_parse_patch ~id:"act-alpha"
      {|
[patch]
name = "Activity alpha"

[[utilities]]
id = "gate-u"
kind = "gate"
gate = "approval_clear"

[[cables]]
id = "c-direct"
from = "domain:tasks.out.task_submitted"
to = "keeper:alice.in.inbox"
wake = "now"
exclude_actor = true

[[cables]]
id = "c-filtered"
from = "domain:tasks.out.task_submitted"
to = "keeper:bob.in.inbox"
when = "goal:only-g9"
wake = "now"

[[cables]]
id = "c-gated"
from = "domain:tasks.out.task_submitted"
to = "utility:gate-u.in.trigger"
wake = "now"

[[cables]]
id = "c-after-gate"
from = "utility:gate-u.out.fire"
to = "keeper:carol.in.inbox"
wake = "now"

[[cables]]
id = "c-group"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = true
|}
  in
  let patch_b =
    must_parse_patch ~id:"act-beta"
      {|
[patch]
name = "Activity beta"

[[cables]]
id = "c-direct"
from = "domain:tasks.out.task_submitted"
to = "keeper:dave.in.inbox"
wake = "now"
|}
  in
  let owner_of_subject ~subject_key:_ = None in
  let env1 : Patchbay_signal.trigger_envelope =
    {
      event_id = "act-e1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = Some "alice";
    }
  in
  let d1 = Patchbay_signal.envelope_revision_digest env1 in
  (* 1. Closed gate + filtered-out + excluded actor do NOT record activity;
        patch_b.c-direct records None timestamp when ~now_unix is omitted. *)
  let rosters_busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let st1, _ =
    step_no_turns ~patches:[ patch_a; patch_b ]
      ~eval_gate:(fun _ -> false) ~rosters:rosters_busy ~owner_of_subject
      Patchbay_engine.empty_state env1
  in
  Alcotest.check activity_testable
    "excluded actor alice leaves act-alpha/c-direct None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "filtered-out cable leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-filtered");
  Alcotest.check activity_testable
    "closed gate utility cable leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-gated");
  Alcotest.check activity_testable
    "downstream of closed gate leaves None" None
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-after-gate");
  Alcotest.check activity_testable
    "act-beta/c-direct scoped separately with fired_at=None"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "enqueued group cable records activity with fired_at=None"
    (Some ("task-1", d1, None))
    (Patchbay_engine.cable_last_activity st1 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* 2. Open gate + non-excluded actor with ~now_unix populates fired_at *)
  let env2 : Patchbay_signal.trigger_envelope =
    { env1 with event_id = "act-e2"; actor = Some "erin" }
  in
  let st2, _ =
    step_no_turns ~patches:[ patch_a; patch_b ]
      ~eval_gate:(fun _ -> true) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000100.5 st1 env2
  in
  Alcotest.check activity_testable
    "act-alpha/c-direct records Some timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  Alcotest.check activity_testable
    "open gate incoming cable records timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-gated");
  Alcotest.check activity_testable
    "open gate outgoing cable records timestamp"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-alpha"
       ~cable_id:"c-after-gate");
  (* act-beta/c-direct delivered alice's d1 in step 1. erin is another
     sender, so the cable compares erin's d1 in a slot of its own and
     delivers it once (cable RFC §6.2-1, user decision 2026-12-09). *)
  Alcotest.check activity_testable
    "another sender's same digest is delivered once"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st2 ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  (* 3. Sample-hold suppression on act-alpha/c-direct at later time does NOT overwrite timestamp *)
  let st3, _ =
    step_no_turns ~patches:[ patch_a ]
      ~eval_gate:(fun _ -> true) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000999.0 st2 { env2 with event_id = "act-e3" }
  in
  Alcotest.check activity_testable
    "suppressed duplicate leaves 1700000100.5 intact"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"act-alpha"
       ~cable_id:"c-direct");
  (* 4. drain_group_on_member_idle updates fired_at when ~now_unix is supplied, preserves when omitted *)
  let st4, drained_opt =
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"rev-1" ~now_unix:1700000250.25 st3
  in
  Alcotest.(check bool) "drained queued task-1" true (Option.is_some drained_opt);
  Alcotest.check activity_testable
    "drain ~now_unix updates act-alpha/c-group fired_at"
    (Some ("task-1", d1, Some 1700000250.25))
    (Patchbay_engine.cable_last_activity st4 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* Enqueue task-2 with timestamp 1700000300.0, then drain WITHOUT ~now_unix -> preserves 1700000300.0 *)
  let env_t2 : Patchbay_signal.trigger_envelope =
    {
      event_id = "act-e4";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-2";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-2" "r2" ];
      actor = Some "erin";
    }
  in
  let d2 = Patchbay_signal.envelope_revision_digest env_t2 in
  let st5, _ =
    step_no_turns ~patches:[ patch_a ]
      ~eval_gate:(fun _ -> false) ~rosters:rosters_busy ~owner_of_subject
      ~now_unix:1700000300.0 st4 env_t2
  in
  let st6, drained2 =
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"rev-1" st5
  in
  Alcotest.(check bool) "drained queued task-2" true (Option.is_some drained2);
  Alcotest.check activity_testable
    "drain without ~now_unix preserves fired_at 1700000300.0"
    (Some ("task-2", d2, Some 1700000300.0))
    (Patchbay_engine.cable_last_activity st6 ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  (* 5. state_to_yojson / state_of_yojson round-trip preserves cable_activity *)
  let st6_json = Patchbay_engine.state_to_yojson st6 in
  let restored =
    match Patchbay_engine.state_of_yojson st6_json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "cable_activity round-trip failed: %s" msg
  in
  Alcotest.(check string)
    "canonical JSON with cable_activity stable"
    (Yojson.Safe.to_string st6_json)
    (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
  Alcotest.check activity_testable
    "restored act-alpha/c-group"
    (Some ("task-2", d2, Some 1700000300.0))
    (Patchbay_engine.cable_last_activity restored ~patch_id:"act-alpha"
       ~cable_id:"c-group");
  Alcotest.check activity_testable
    "restored act-beta/c-direct"
    (Some ("task-1", d1, Some 1700000100.5))
    (Patchbay_engine.cable_last_activity restored ~patch_id:"act-beta"
       ~cable_id:"c-direct");
  (* 6. Missing required "cable_activity" field is strictly rejected *)
  let missing_activity_json : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("sent_wakes", `List []);
        ("progress", empty_progress_json);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
        ("group_woken_refs", `List []);
      ]
  in
  (match Patchbay_engine.state_of_yojson missing_activity_json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected missing required cable_activity rejected");
  (* 7. Strictly reject duplicate (patch_id, cable_id) and unknown key inside cable_activity *)
  let mk_state_with_activity rows : Yojson.Safe.t =
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("sent_wakes", `List []);
        ("progress", empty_progress_json);
        ("cable_activity", `List rows);
        ("group_rr_cursor", `List []);
        ("group_inboxes", `List []);
        ("group_woken_refs", `List []);
      ]
  in
  let valid_row : Yojson.Safe.t =
    `Assoc
      [
        ("patch_id", `String "act-alpha");
        ("cable_id", `String "c-direct");
        ("subject_key", `String "task-1");
        ("digest", `String "d1");
        ("fired_at", `Int 1700000000);
      ]
  in
  (match Patchbay_engine.state_of_yojson (mk_state_with_activity [ valid_row ]) with
  | Ok s ->
      Alcotest.check activity_testable
        "integer JSON timestamp decoded as float"
        (Some ("task-1", "d1", Some 1700000000.0))
        (Patchbay_engine.cable_last_activity s ~patch_id:"act-alpha"
           ~cable_id:"c-direct")
  | Error msg -> Alcotest.failf "expected int fired_at accepted, got: %s" msg);
  (match
     Patchbay_engine.state_of_yojson
       (mk_state_with_activity [ valid_row; valid_row ])
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected duplicate (patch_id, cable_id) rejected");
  let unknown_key_row : Yojson.Safe.t =
    `Assoc
      [
        ("patch_id", `String "act-alpha");
        ("cable_id", `String "c-direct");
        ("subject_key", `String "task-1");
        ("digest", `String "d1");
        ("fired_at", `Null);
        ("extra", `Bool true);
      ]
  in
  match
    Patchbay_engine.state_of_yojson (mk_state_with_activity [ unknown_key_row ])
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "expected unknown key in cable_activity row rejected"

let test_engine_cross_patch_shared_cable_id_drain () =
  let reviewers = must_id "reviewers" in
  let activity_testable =
    Alcotest.(option (triple string string (option (float 0.0))))
  in
  let patch_a =
    must_parse_patch ~id:"patch-a"
      {|
[patch]
name = "Patch A"

[[cables]]
id = "c"
from = "domain:tasks.out.task_submitted"
to = "group:reviewers.in.dispatch_one"
wake = "now"
|}
  in
  let patch_b =
    must_parse_patch ~id:"patch-b"
      {|
[patch]
name = "Patch B"

[[cables]]
id = "c"
from = "domain:tasks.out.task_submitted"
to = "keeper:dave.in.inbox"
wake = "now"
|}
  in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let rosters_busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let env_r1 : Patchbay_signal.trigger_envelope =
    {
      event_id = "ev-r1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-1";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "task-1" "r1" ];
      actor = None;
    }
  in
  let d1 = Patchbay_signal.envelope_revision_digest env_r1 in
  (* Step 1: Both patch-a and patch-b receive r1 (task-1): A queues, B dispatches to dave *)
  let st1, _ =
    step_no_turns ~patches:[ patch_a; patch_b ] ~eval_gate
      ~rosters:rosters_busy ~owner_of_subject ~now_unix:1700001000.0
      Patchbay_engine.empty_state env_r1
  in
  (* Step 2: Only patch-a receives r2 (task-1) while r1 still waits in the
     inbox. The queued wake has not turned into a turn, so r2 is not queued:
     the member who takes r1 reads task-1 as it is then. *)
  let env_r2 =
    { env_r1 with event_id = "ev-r2"; refs = [ task_ref "task-1" "r2" ] }
  in
  let st2, _ =
    step_no_turns ~patches:[ patch_a ] ~eval_gate
      ~rosters:rosters_busy ~owner_of_subject ~now_unix:1700001100.0 st1 env_r2
  in
  Alcotest.(check int)
    "patch-a inbox holds only r1" 1
    (List.length (Patchbay_engine.group_inbox st2 ~group_id:reviewers));
  (* Step 3: drain pops r1 with t_drain -> updates patch-a/c, leaves patch-b/c untouched! *)
  let st2_json = Patchbay_engine.state_to_yojson st2 in
  let st2_restored =
    match Patchbay_engine.state_of_yojson st2_json with
    | Ok s -> s
    | Error msg -> Alcotest.failf "shared-cable state round-trip failed: %s" msg
  in
  let t_drain = 1700001500.5 in
  let st3, drained =
    Patchbay_engine.drain_group_on_member_idle ~wakes:no_wakes ~rosters:[] ~group_id:reviewers
      ~keeper_name:"rev-1" ~now_unix:t_drain st2_restored
  in
  (match drained with
  | Some
      (Patchbay_engine.Wake_keeper
        { envelope; sources = ({ patch_id = "patch-a"; cable_id = "c"; _ }, []); _ })
    ->
      Alcotest.(check string) "popped r1 first" "ev-r1" envelope.event_id
  | _ -> Alcotest.fail "expected Wake_keeper for r1");
  Alcotest.check activity_testable
    "patch-a/c updated to t_drain with d1"
    (Some ("task-1", d1, Some t_drain))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"patch-a" ~cable_id:"c");
  Alcotest.check activity_testable
    "patch-b/c untouched at 1700001000.0"
    (Some ("task-1", d1, Some 1700001000.0))
    (Patchbay_engine.cable_last_activity st3 ~patch_id:"patch-b" ~cable_id:"c");
  (* Reject blank or missing patch_id in group_inboxes JSON *)
  let bad_inbox_item ~with_patch_id : Yojson.Safe.t =
    let source_fields =
      [
        ("cable_id", `String "c");
        ("from_jack", `String "domain:tasks.out.task_submitted");
      ]
    in
    let source_fields =
      match with_patch_id with
      | None -> source_fields
      | Some pid -> ("patch_id", `String pid) :: source_fields
    in
    let item_fields =
      [
        ( "envelope",
          `Assoc
            [
              ("event_id", `String "ev-r1");
              ("source", `String "domain:tasks");
              ("subject_key", `String "task-1");
              ("fact", `Assoc [ ("kind", `String "task_submitted") ]);
              ("refs", `List []);
              ("actor", `Null);
            ] );
        ("wake", `String "now");
        ("exclude_actor", `Null);
        ("sources", `List [ `Assoc source_fields ]);
      ]
    in
    `Assoc
      [
        ("version", `Int Patchbay_engine.state_version);
        ("join_arrivals", `List []);
        ("sample_hold_digests", `List []);
        ("sent_wakes", `List []);
        ("progress", empty_progress_json);
        ("cable_activity", `List []);
        ("group_rr_cursor", `List []);
        ( "group_inboxes",
          `List
            [
              `Assoc
                [
                  ("group_id", `String "reviewers");
                  ("items", `List [ `Assoc item_fields ]);
                ];
            ] );
        ("group_woken_refs", `List []);
      ]
  in
  let refused label json =
    match Patchbay_engine.state_of_yojson json with
    | Error detail ->
        let mentions_patch_id =
          let needle = "patch_id" in
          let n = String.length needle in
          let rec scan i =
            i + n <= String.length detail
            && (String.equal (String.sub detail i n) needle || scan (i + 1))
          in
          scan 0
        in
        Alcotest.(check bool) (label ^ " names patch_id") true mentions_patch_id
    | Ok _ -> Alcotest.failf "expected %s rejected" label
  in
  refused "a missing source patch_id" (bad_inbox_item ~with_patch_id:None);
  refused "a blank source patch_id" (bad_inbox_item ~with_patch_id:(Some "  "))

let test_patchbay_toml_archetype_and_cover () =
  (* All 4 closed-sum lane_archetype constructors round-trip *)
  List.iter
    (fun (wire, expected) ->
      match Patchbay_toml.parse_lane_archetype wire with
      | Ok parsed ->
          Alcotest.(check string)
            ("archetype wire " ^ wire) wire
            (Patchbay_toml.lane_archetype_to_string parsed);
          Alcotest.(check bool)
            ("archetype matches " ^ wire) true (parsed = expected)
      | Error msg -> Alcotest.failf "expected archetype '%s': %s" wire msg)
    [
      ("goal", Patchbay_toml.Archetype_goal);
      ("pipeline", Patchbay_toml.Archetype_pipeline);
      ("watch", Patchbay_toml.Archetype_watch);
      ("solo", Patchbay_toml.Archetype_solo);
    ];
  (* Omission round-trip: neither archetype nor cover emitted when None *)
  let minimal = must_parse_patch ~id:"plain" "[patch]\nname = \"Plain\"\n" in
  Alcotest.(check bool) "archetype absent" true (Option.is_none minimal.archetype);
  Alcotest.(check (option string)) "cover absent" None minimal.cover;
  let rendered_min = Patchbay_toml.to_toml_string minimal in
  let has_substr needle hay =
    let nlen = String.length needle in
    let hlen = String.length hay in
    let rec loop i =
      if i + nlen > hlen then
        false
      else if String.equal (String.sub hay i nlen) needle then
        true
      else
        loop (i + 1)
    in
    loop 0
  in
  Alcotest.(check bool)
    "omits archetype when None" false (has_substr "archetype =" rendered_min);
  Alcotest.(check bool)
    "omits cover when None" false (has_substr "cover =" rendered_min);
  (* Valid slugs & root-relative paths round-trip without operator_authority *)
  let valid_covers =
    [
      ("goal", "it-studio");
      ("pipeline", "publishing-house");
      ("watch", "music-studio");
      ("solo", "goal-campaign");
      ("goal", "/assets/covers/it-studio.svg");
      ("pipeline", "/img/foo..bar_1.0-x.png");
      ("solo", "/" ^ String.make 255 'a');
    ]
  in
  List.iter
    (fun (arch_s, cov_s) ->
      let raw =
        Printf.sprintf
          "[patch]\nname = \"Decorated\"\narchetype = \"%s\"\ncover = \"%s\"\n"
          arch_s cov_s
      in
      let doc = must_parse_patch ~id:"decorated" raw in
      Alcotest.(check bool)
        "operator_authority stays false" false doc.operator_authority;
      Alcotest.(check (option string))
        "archetype string" (Some arch_s)
        (Option.map Patchbay_toml.lane_archetype_to_string doc.archetype);
      Alcotest.(check (option string)) "cover preserved" (Some cov_s) doc.cover;
      let rendered = Patchbay_toml.to_toml_string doc in
      let reparsed = must_parse_patch ~id:"decorated" rendered in
      Alcotest.(check string)
        "canonical toml round-trip" rendered
        (Patchbay_toml.to_toml_string reparsed);
      match
        Patchbay_toml.authorize_write ~caller:(Patchbay_toml.Keeper "alice")
          ~existing:None ~candidate:doc
      with
      | Ok () -> ()
      | Error e ->
          Alcotest.failf "keeper should set archetype/cover: %s"
            (Patchbay_toml.auth_error_to_string e))
    valid_covers;
  (* Invalid covers and archetypes rejected with Invalid_schema *)
  let expect_schema label toml =
    match Patchbay_toml.parse_toml ~id:"bad-meta" toml with
    | Error (Patchbay_toml.Invalid_schema _) -> ()
    | Error other ->
        Alcotest.failf "%s: expected Invalid_schema, got %s" label
          (Patchbay_toml.parse_error_to_string other)
    | Ok _ -> Alcotest.failf "%s: expected Invalid_schema, got Ok" label
  in
  expect_schema "unknown archetype"
    "[patch]\nname = \"x\"\narchetype = \"daemon\"\n";
  expect_schema "blank archetype" "[patch]\nname = \"x\"\narchetype = \"\"\n";
  expect_schema "non-string archetype"
    "[patch]\nname = \"x\"\narchetype = 1\n";
  expect_schema "non-string cover" "[patch]\nname = \"x\"\ncover = true\n";
  List.iter
    (fun (label, bad_cov) ->
      let raw =
        Printf.sprintf "[patch]\nname = \"x\"\ncover = \"%s\"\n" bad_cov
      in
      expect_schema ("bad cover: " ^ label) raw)
    [
      ("relative parent", "../x");
      ("root parent", "/../x");
      ("mid parent segment", "/a/../b.png");
      ("trailing parent segment", "/a/..");
      ("protocol-relative", "//evil/a.png");
      ("mid double slash", "/a//b.png");
      ("bare root slash", "/");
      ("https scheme", "https://evil.example/x.png");
      ("http scheme", "http://evil.example/x.png");
      ("javascript scheme", "javascript:alert(1)");
      ("data scheme", "data:image/png;base64,AA");
      ("empty", "");
      ("blank whitespace", "   ");
      ("space in path", "/a b.png");
      ("query string", "/a.png?x=1");
      ("uppercase slug", "ItStudio");
      ("slug over 64", String.make 65 'a');
      ("path over 256", "/" ^ String.make 256 'a');
    ]

(* --- First-class modules through TOML, the engine and the state file --- *)

let goal_ref id rev : Patchbay_first_class.payload_ref =
  { kind = Patchbay_first_class.Goal_ref; id; revision_digest = rev }

let first_class_patch_toml ~operator_authority =
  Printf.sprintf
    {|
[patch]
name = "Done task to fusion, goal to group"
operator_authority = %b

[[cables]]
id = "done-deliberate"
from = "domain:tasks.out.task_done"
to = "fusion:joj.in.deliberate"
wake = "now"
exclude_actor = false

[[cables]]
id = "goal-group"
from = "goal:g-1.out.verifying"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false

[[cables]]
id = "settled-group"
from = "fusion:joj.out.settled"
to = "group:reviewers.in.dispatch_one"
wake = "now"
exclude_actor = false
|}
    operator_authority

let test_first_class_modules_parse_route_and_persist () =
  let reviewers = must_id "reviewers" in
  let patch =
    must_parse_patch ~id:"task-fusion"
      (first_class_patch_toml ~operator_authority:true)
  in
  Alcotest.(check int) "3 cables parsed" 3 (List.length patch.cables);
  Alcotest.(check bool)
    "in.deliberate needs operator authority" true
    (Patchbay_toml.has_operator_authority_cable patch);
  let rendered = Patchbay_toml.to_toml_string patch in
  Alcotest.(check string)
    "canonical toml stable" rendered
    (Patchbay_toml.to_toml_string (must_parse_patch ~id:"task-fusion" rendered));
  (match
     Patchbay_toml.parse_toml ~id:"task-fusion"
       (first_class_patch_toml ~operator_authority:false)
   with
  | Error (Patchbay_toml.Invalid_schema _) -> ()
  | Error other ->
      Alcotest.failf "expected Invalid_schema without operator authority, got %s"
        (Patchbay_toml.parse_error_to_string other)
  | Ok _ -> Alcotest.fail "in.deliberate without operator authority must fail");
  (match
     Patchbay_toml.authorize_write ~caller:(Patchbay_toml.Keeper "alice")
       ~existing:None ~candidate:patch
   with
  | Error (Patchbay_toml.Operator_authority_required _) -> ()
  | Error (Patchbay_toml.Protected_patch_immutable_by_keeper _) | Ok () ->
      Alcotest.fail "a Keeper must not wire in.deliberate");
  (* A goal_phase gate reads only a known phase. *)
  (match Patchbay_toml.parse_gate "goal_phase:g-1=verifying" with
  | Ok
      (Patchbay_signal.Gate_goal_phase_is
         { goal_id = "g-1"; phase = Patchbay_signal.Goal_verifying } as gate) ->
      Alcotest.(check string)
        "gate round-trip" "goal_phase:g-1=verifying"
        (Patchbay_toml.gate_to_string gate)
  | Ok _ -> Alcotest.fail "expected Gate_goal_phase_is g-1 verifying"
  | Error msg -> Alcotest.failf "expected a goal_phase gate, got %s" msg);
  (match Patchbay_toml.parse_gate "goal_phase:g-1=active" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown goal phase must be refused");
  let patches = [ patch ] in
  let eval_gate _ = true in
  let owner_of_subject ~subject_key:_ = None in
  let busy : Patchbay_engine.group_roster list =
    [ { group_id = reviewers; members = [ ("rev-1", Patchbay_engine.Member_busy) ] } ]
  in
  let deliberations fx =
    List.filter_map
      (function
        | Patchbay_engine.Trigger_fusion_deliberate
            {
              patch_id;
              authority = Patchbay_engine.Operator_declared;
              preset;
              subject_key;
              revision_digest;
              envelope = _;
              cable_id;
            } ->
            Some
              ( patch_id,
                Patchbay_first_class.slug_to_string preset,
                subject_key,
                revision_digest,
                cable_id )
        | Patchbay_engine.Wake_keeper _
        | Patchbay_engine.Enqueued_group_inbox _
        | Patchbay_engine.Announce_stall _
        | Patchbay_engine.Emit_derived_trigger _
        | Patchbay_engine.Quorum_understaffed _
        | Patchbay_engine.Trigger_addon_refresh _
        | Patchbay_engine.Trigger_addon_act _ ->
            None)
      fx
  in
  let task_env transition : Patchbay_signal.trigger_envelope =
    {
      event_id = "te-1";
      source = Patchbay_first_class.Mod_tasks;
      subject_key = "task-9";
      fact = Patchbay_signal.Task_transitioned transition;
      refs = [ task_ref "task-9" "rev-1" ];
      actor = Some "bob";
    }
  in
  (* A started Task does not fire out.task_done. *)
  let st0, fx0 =
    step_no_turns ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject Patchbay_engine.empty_state
      (task_env Patchbay_signal.Task_started)
  in
  Alcotest.(check int) "task_started fires nothing" 0 (List.length fx0);
  let st1, fx1 =
    step_no_turns ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st0
      (task_env Patchbay_signal.Task_done)
  in
  (match deliberations fx1 with
  | [ (patch_id, preset, subject_key, revision_digest, cable_id) ] ->
      Alcotest.(check string) "deliberate patch_id" "task-fusion" patch_id;
      Alcotest.(check string) "deliberate preset" "joj" preset;
      Alcotest.(check string) "deliberate subject" "task-9" subject_key;
      Alcotest.(check string)
        "deliberate revision digest" "task:6:task-9@5:rev-1" revision_digest;
      Alcotest.(check string) "deliberate cable" "done-deliberate" cable_id
  | other ->
      Alcotest.failf "expected one Trigger_fusion_deliberate, got %d"
        (List.length other));
  (* The same revision again is held and reported as stalled. *)
  let st2, fx2 =
    step_no_turns ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st1
      { (task_env Patchbay_signal.Task_done) with event_id = "te-2" }
  in
  Alcotest.(check int)
    "same revision does not deliberate twice" 0
    (List.length (deliberations fx2));
  Alcotest.(check bool)
    "same revision reports Patch_stalled" true
    (List.exists
       (function
         | Patchbay_engine.Announce_stall _ -> true
         | _ -> false)
       fx2);
  (* goal:g-1.out.verifying hears that Goal entering Verifying, not Paused. *)
  let goal_env phase : Patchbay_signal.trigger_envelope =
    {
      event_id = "ge-1";
      source = Patchbay_first_class.Mod_goal (Patchbay_first_class.Specific_goal "g-1");
      subject_key = "g-1";
      fact = Patchbay_signal.Goal_phase_changed phase;
      refs = [ goal_ref "g-1" "phase-2" ];
      actor = None;
    }
  in
  let st3, fx3 =
    step_no_turns ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st2
      (goal_env Patchbay_signal.Goal_paused)
  in
  Alcotest.(check int) "paused does not fire out.verifying" 0 (List.length fx3);
  let st4, fx4 =
    step_no_turns ~patches ~eval_gate ~rosters:busy
      ~owner_of_subject st3
      (goal_env Patchbay_signal.Goal_verifying)
  in
  (match fx4 with
  | [ Patchbay_engine.Enqueued_group_inbox item ] ->
      Alcotest.(check string) "goal cable queued" "goal-group"
        (only_source "goal" item.sources).cable_id
  | _ -> Alcotest.fail "expected the busy group to queue the goal signal");
  (* The state file keeps the goal address and the typed facts. *)
  let wire = Patchbay_engine.state_to_yojson st4 in
  (match Patchbay_engine.state_of_yojson wire with
  | Error msg -> Alcotest.failf "state round-trip failed: %s" msg
  | Ok restored -> (
      Alcotest.(check string)
        "state round-trip stable"
        (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored));
      match Patchbay_engine.group_inbox restored ~group_id:reviewers with
      | [ item ] ->
          Alcotest.(check string)
            "restored source" "goal:g-1"
            (Patchbay_first_class.module_addr_to_string item.envelope.source);
          Alcotest.(check string)
            "restored fact" "goal_phase_changed:verifying"
            (Patchbay_signal.trigger_fact_to_string item.envelope.fact)
      | other ->
          Alcotest.failf "expected one restored inbox item, got %d"
            (List.length other)));
  (* No older layout is read. *)
  let older =
    match wire with
    | `Assoc fields ->
        `Assoc
          (List.map
             (fun (key, value) ->
               if String.equal key "version" then
                 (key, `Int (Patchbay_engine.state_version - 1))
               else (key, value))
             fields)
    | other -> other
  in
  match Patchbay_engine.state_of_yojson older with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an older state version must be refused"

let test_wake_decision_table_matches_extraction () =
  let module FC = Patchbay_first_class in
  let module W = Patchbay_wake_laws in
  (* The engine keeps no announced/pending marks yet (state v3 is task-4537),
     so every call site passes announced=false and pending=false. This table
     enumerates the whole cross product anyway and names the cells no call site
     can build, so a future port change cannot quietly drop a stall. *)
  let wake_of = function
    | W.Wake_now -> FC.Wake_now
    | W.Wake_at_tick -> FC.Wake_at_tick
    | W.Wake_carry -> FC.Wake_carry
  in
  let kind_of_target target = Patchbay_engine.wake_target_kind target in
  let hold_of = function
    | W.No_hold -> `No_hold
    | W.Held_same _ -> `Held_same
    | W.Held_other -> `Held_other
  in
  let label_hold = function
    | W.No_hold -> "no_hold"
    | W.Held_same false -> "held_same(announced=false)"
    | W.Held_same true -> "held_same(announced=true)"
    | W.Held_other -> "held_other"
  in
  let label_kind = function
    | W.Turn_bearing -> "turn_bearing"
    | W.Turnless -> "turnless"
  in
  let label_wake = function
    | W.Wake_now -> "now"
    | W.Wake_at_tick -> "at_tick"
    | W.Wake_carry -> "carry"
  in
  (* Which (wake, kind, hold) cells the engine's 8 sample-hold call sites can
     actually construct today. keeper/group inboxes are turn bearing; addon
     refresh, addon act and fusion deliberate are turnless. Every port can be
     reached with any of the three wake modes, and the digest comparison yields
     the three holds. The "already announced" hold is not reachable yet: the
     engine keeps no announced mark, so it always passes announced=false. *)
  let constructible _wake kind hold =
    match (kind, hold) with
    | ( W.Turn_bearing,
        (W.No_hold | W.Held_same false | W.Held_other) )
    | ( W.Turnless,
        (W.No_hold | W.Held_same false | W.Held_other) ) ->
        true
    | _, W.Held_same true -> false
  in
  let verdict_of_decision = function
    | W.Deliver | W.Coalesce -> "deliver"
    | W.Block_announce -> "stalled"
    | W.Block_quiet -> "quiet"
  in
  (* What the engine did before the extraction was wired: any repeat of the
     same digest stalled, and carry did not get its own quiet verdict. *)
  let verdict_before = function
    | W.No_hold | W.Held_other -> "deliver"
    | W.Held_same _ -> "stalled"
  in
  let rows = ref [] in
  let diffs = ref [] in
  List.iter
    (fun wake ->
      List.iter
        (fun kind ->
          List.iter
            (fun hold ->
              let decision = W.decide wake kind false hold in
              let now = verdict_of_decision decision in
              let before = verdict_before hold in
              let cell =
                Printf.sprintf "%s/%s/%s" (label_wake wake)
                  (label_kind kind) (label_hold hold)
              in
              let note =
                if not (constructible wake kind hold) then
                  " (no call site builds this)" else ""
              in
              rows := Printf.sprintf "%s -> %s%s" cell now note :: !rows;
              if constructible wake kind hold && not (String.equal now before)
              then
                diffs :=
                  Printf.sprintf "%s: was %s, now %s" cell before now :: !diffs)
            W.all_holds)
        W.all_target_kinds)
    W.all_wake_modes;
  (* Guard the two mappings the engine relies on. *)
  List.iter
    (fun wake ->
      Alcotest.(check bool)
        (Printf.sprintf "wake %s maps to the same constructor" (label_wake wake))
        true
        (match (wake_of wake, wake) with
        | FC.Wake_now, W.Wake_now -> true
        | FC.Wake_at_tick, W.Wake_at_tick -> true
        | FC.Wake_carry, W.Wake_carry -> true
        | _ -> false))
    W.all_wake_modes;
  Alcotest.(check int)
    "every wake x kind x hold cell is listed" 24 (List.length !rows);
  Alcotest.(check (list string))
    "the only behavior change is carry on a turn-bearing target, which now \
     blocks quietly instead of announcing a stall"
    [ "carry/turn_bearing/held_same(announced=false): was stalled, now quiet" ]
    (List.rev !diffs);
  (* Spot-check the three verdicts the call sites branch on. *)
  Alcotest.(check string)
    "turn bearing norepeat delivers" "deliver"
    (verdict_of_decision (W.decide W.Wake_now W.Turn_bearing false W.No_hold));
  Alcotest.(check string)
    "turn bearing now repeat announces" "stalled"
    (verdict_of_decision
       (W.decide W.Wake_now W.Turn_bearing false (W.Held_same false)));
  Alcotest.(check string)
    "turn bearing carry repeat is quiet"
    "quiet"
    (verdict_of_decision
       (W.decide W.Wake_carry W.Turn_bearing false (W.Held_same false)));
  Alcotest.(check string)
    "turnless repeat announces" "stalled"
    (verdict_of_decision
       (W.decide W.Wake_now W.Turnless false (W.Held_same false)));
  (* The classifier the engine passes must agree with the RFC's four targets. *)
  Alcotest.(check bool)
    "keeper is turn bearing" true
    (match kind_of_target (FC.Mod_keeper "k") with
    | W.Turn_bearing -> true
    | W.Turnless -> false);
  Alcotest.(check bool)
    "group is turn bearing" true
    (match kind_of_target (FC.Mod_group (must_id "g")) with
    | W.Turn_bearing -> true
    | W.Turnless -> false);
  Alcotest.(check bool)
    "addon is turnless" true
    (match
       kind_of_target
         (FC.Mod_addon { run_id = "r"; installation_id = "i" })
     with
    | W.Turnless -> true
    | W.Turn_bearing -> false);
  Alcotest.(check bool)
    "fusion is turnless" true
    (match kind_of_target (FC.Mod_fusion (must_id "f")) with
    | W.Turnless -> true
    | W.Turn_bearing -> false);
  ignore hold_of

(* The one behaviour change, seen from the engine rather than the table: a
   repeated revision on a turn-bearing target's [wake = "carry"] cable used to
   emit [Patch_stalled]; now it emits nothing at all and records no dispatch. *)
let test_engine_carry_repeat_is_quiet () =
  let patch =
    must_parse_patch ~id:"carry-quiet"
      {|
[patch]
name = "carry repeat stays quiet"

[[cables]]
id = "carry-inbox"
from = "group:builders.out.task_submitted"
to = "keeper:bob.in.inbox"
wake = "carry"
exclude_actor = false

[[cables]]
id = "stalled-esc"
from = "group:builders.out.stalled"
to = "keeper:arch.in.inbox"
wake = "now"
exclude_actor = false
|}
  in
  let env : Patchbay_signal.trigger_envelope =
    {
      event_id = "carry-1";
      source = Patchbay_first_class.Mod_group (must_id "builders");
      subject_key = "t-carry";
      fact = Patchbay_signal.Task_submitted;
      refs = [ task_ref "t-carry" "d1" ];
      actor = Some "carol";
    }
  in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state env
  in
  Alcotest.(check (list string))
    "a carry cable still delivers the first revision" [ "bob" ] (woke_keepers fx1);
  let st2, fx2 =
    Patchbay_engine.step_trigger ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters:[] ~owner_of_subject:(fun ~subject_key:_ -> None) st1
      { env with event_id = "carry-2" }
  in
  Alcotest.(check (list string))
    "a repeated revision on the carry cable wakes nobody" [] (woke_keepers fx2);
  Alcotest.(check bool)
    "a repeated revision on the carry cable emits no Patch_stalled" false
    (List.exists
       (function
         | Patchbay_engine.Emit_derived_trigger
             { fact = Patchbay_signal.Patch_stalled; _ } ->
             true
         | _ -> false)
       fx2);
  Alcotest.(check int)
    "a repeated revision on the carry cable emits no effect at all" 0
    (List.length fx2);
  Alcotest.(check (option string))
    "the recorded Sample & Hold digest is unchanged by the quiet repeat"
    (Patchbay_engine.last_sample_hold_digest st1 ~patch_id:"carry-quiet"
       ~cable_id:"carry-inbox" ~subject_key:"t-carry")
    (Patchbay_engine.last_sample_hold_digest st2 ~patch_id:"carry-quiet"
       ~cable_id:"carry-inbox" ~subject_key:"t-carry");
  Alcotest.(check bool)
    "the first revision did record a Sample & Hold digest" true
    (Option.is_some
       (Patchbay_engine.last_sample_hold_digest st2 ~patch_id:"carry-quiet"
          ~cable_id:"carry-inbox" ~subject_key:"t-carry"))

let test_heard_at_address_sets_and_wake_deduplication () =
  let module FC = Patchbay_first_class in
  let builders = must_id "builders" in
  let rfc_board = must_id "rfc" in
  let rosters : Patchbay_engine.group_roster list =
    [
      {
        group_id = builders;
        members =
          [
            ("alice", Patchbay_engine.Member_idle);
            ("bob", Patchbay_engine.Member_idle);
          ];
      };
    ]
  in
  let heard_strings env =
    Patchbay_engine.heard_at ~rosters env
    |> List.map FC.module_addr_to_string
  in
  (* 1. goal:<id> -> [goal:<id>; domain:goals] *)
  Alcotest.(check (list string))
    "goal:<id> heard at goal:<id> and domain:goals"
    [ "goal:g-42"; "domain:goals" ]
    (heard_strings
       {
         Patchbay_signal.event_id = "e-goal";
         source = FC.Mod_goal (FC.Specific_goal "g-42");
         subject_key = "g-42";
         fact = Patchbay_signal.Goal_phase_changed Patchbay_signal.Goal_verifying;
         refs = [ goal_ref "g-42" "rev-1" ];
         actor = None;
       });
  (* 2. board:<slug> -> [board:<slug>; domain:board] *)
  Alcotest.(check (list string))
    "board:<slug> heard at board:<slug> and domain:board"
    [ "board:rfc"; "domain:board" ]
    (heard_strings
       {
         Patchbay_signal.event_id = "e-board";
         source = FC.Mod_board (FC.Sub_board rfc_board);
         subject_key = "post-1";
         fact = Patchbay_signal.Turn_opened;
         refs = [];
         actor = Some "alice";
       });
  (* 3. domain:tasks Task_submitted (grouped vs ungrouped) vs other transitions *)
  let submit_alice =
    produced
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-a";
           task_id = "t-1";
           move = Patchbay_producer.Submitted;
           revision_digest = "rev-sub-a";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by grouped alice"
    [ "domain:tasks"; "keeper:alice"; "group:builders" ]
    (heard_strings submit_alice);
  let submit_solo =
    produced
      (Patchbay_producer.Task_moved
         {
           event_id = "e-sub-s";
           task_id = "t-2";
           move = Patchbay_producer.Submitted;
           revision_digest = "rev-sub-s";
           actor = Some "solo";
         })
  in
  Alcotest.(check (list string))
    "Task_submitted by ungrouped solo"
    [ "domain:tasks"; "keeper:solo" ]
    (heard_strings submit_solo);
  let done_alice =
    produced
      (Patchbay_producer.Task_moved
         {
           event_id = "e-done";
           task_id = "t-1";
           move =
             Patchbay_producer.Transitioned Patchbay_signal.Task_done;
           revision_digest = "rev-done";
           actor = Some "alice";
         })
  in
  Alcotest.(check (list string))
    "Task_done stays at domain:tasks only" [ "domain:tasks" ]
    (heard_strings done_alice);
  (* 4. domain:verifier verdict with producer P keeps judge actor *)
  let verdict_env =
    produced
      (Patchbay_producer.Verdict_given
         {
           event_id = "e-ver";
           task_id = "t-1";
           verification_id = "ver-1";
           verdict = Patchbay_signal.Verdict_approved;
           producer = Some "alice";
           actor = Some "judge-rt";
         })
  in
  Alcotest.(check (option string))
    "verdict actor remains judge-rt" (Some "judge-rt") verdict_env.actor;
  Alcotest.(check (list string))
    "verdict heard at domain:verifier, keeper:alice, group:builders"
    [ "domain:verifier"; "keeper:alice"; "group:builders" ]
    (heard_strings verdict_env);
  (* 5. keeper:K Turn_closed & Patch_stalled -> [keeper:K; group:G(K)] *)
  let turn_env =
    produced
      (Patchbay_producer.Keeper_turn_closed
         { event_id = "e-turn"; keeper_name = "alice" })
  in
  Alcotest.(check (list string))
    "keeper turn_closed heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings turn_env);
  let stalled_alice : Patchbay_signal.trigger_envelope =
    {
      event_id = "e-stall";
      source = FC.Mod_keeper "alice";
      subject_key = "t-1";
      fact = Patchbay_signal.Patch_stalled;
      refs = [];
      actor = Some "alice";
    }
  in
  Alcotest.(check (list string))
    "keeper stalled heard at keeper and group"
    [ "keeper:alice"; "group:builders" ]
    (heard_strings stalled_alice);
  (* 6. Single-routing wake merge upgrades Wake_carry + Wake_now -> single Wake_now,
        and a blocked Keeper cable stalls at its target Keeper *)
  let patch =
    must_parse_patch ~id:"heard-merge"
      {|
[patch]
name = "Heard-at and wake merge"

[[cables]]
id = "c-keeper-carry"
from = "keeper:alice.out.task_submitted"
to = "keeper:watcher.in.inbox"
wake = "carry"

[[cables]]
id = "c-group-now"
from = "group:builders.out.all"
to = "keeper:watcher.in.inbox"
wake = "now"

[[cables]]
id = "c-group-verdict"
from = "group:builders.out.verdict_approved"
to = "keeper:lead.in.inbox"
wake = "at_tick"

[[cables]]
id = "c-stall-esc"
from = "keeper:watcher.out.stalled"
to = "keeper:arch.in.inbox"
wake = "now"
|}
  in
  let world = wake_world () in
  let st1, fx1 =
    Patchbay_engine.step_trigger ~wakes:(world_fates world) ~patches:[ patch ]
      ~eval_gate:(fun _ -> true) ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state submit_alice
  in
  world_sent world fx1;
  let watcher_wakes =
    List.filter_map
      (function
        | Patchbay_engine.Wake_keeper { keeper_name; wake; sources; _ }
          when String.equal keeper_name "watcher" ->
            let first, rest = sources in
            Some
              ( FC.wake_mode_to_string wake,
                List.sort String.compare
                  (List.map
                     (fun (src : Patchbay_engine.cable_source) -> src.cable_id)
                     (first :: rest)) )
        | _ -> None)
      fx1
  in
  Alcotest.(check (list (pair string (list string))))
    "one Wake_now for (watcher, e-sub-a) that names both cables"
    [ ("now", [ "c-group-now"; "c-keeper-carry" ]) ]
    watcher_wakes;
  (* After watcher's turn takes the wake, submit_alice read again blocks
     c-group-now at keeper:watcher, which escalates to arch. The carry cable
     blocks without a notice. *)
  turn_starts world "watcher";
  let st2, fx2 =
    Patchbay_engine.step_trigger ~wakes:(world_fates world) ~patches:[ patch ]
      ~eval_gate:(fun _ -> true) ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      st1 submit_alice
  in
  Alcotest.(check (list string))
    "one stall, from the target Keeper" [ "keeper:watcher" ]
    (stalled_sources fx2);
  Alcotest.(check (list string))
    "watcher's stall escalates to arch" [ "arch" ] (woke_keepers fx2);
  (* The verdict is heard at group:builders (producer=alice), so both the
     group out.all cable (-> watcher) and out.verdict_approved (-> lead) ring. *)
  let _, fx3 =
    step_no_turns ~patches:[ patch ] ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) st2 verdict_env
  in
  Alcotest.(check (list string))
    "verdict producer fires group:builders.out.verdict_approved"
    [ "watcher"; "lead" ]
    (woke_keepers fx3);
  (* JSON round-trip with producer on queued verdict envelope *)
  let busy_rosters : Patchbay_engine.group_roster list =
    [ { group_id = builders; members = [ ("bob", Patchbay_engine.Member_busy) ] } ]
  in
  let q_patch =
    must_parse_patch ~id:"q-verdict"
      "[patch]\nname = \"Q\"\n[[cables]]\nid = \"qv\"\nfrom = \"domain:verifier.out.verdict_approved\"\nto = \"group:builders.in.dispatch_one\"\nexclude_actor = false\n"
  in
  let st_q, _ =
    step_no_turns ~patches:[ q_patch ]
      ~eval_gate:(fun _ -> true) ~rosters:busy_rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      Patchbay_engine.empty_state verdict_env
  in
  let wire = Patchbay_engine.state_to_yojson st_q in
  match Patchbay_engine.state_of_yojson wire with
  | Error msg -> Alcotest.failf "verdict producer JSON round-trip failed: %s" msg
  | Ok restored ->
      Alcotest.(check string)
        "verdict producer JSON canonical round-trip"
        (Yojson.Safe.to_string wire)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored))

(* #58026: nothing runs [[inserts]] until RFC-a-patch-cable Stage 3, so the
   one writer of patch files refuses a patch that declares them, even from an
   Operator. A file that already holds one still parses and loads. *)
let test_save_atomic_refuses_inserts_until_they_run () =
  let hook : Patchbay_signal.insert_binding =
    {
      id = "guard";
      target_scope = `All_keepers;
      point = Patchbay_signal.Before_turn;
      handler_addon = None;
      gate = Some Patchbay_signal.Gate_approval_clear;
    }
  in
  let hooked : Patchbay_toml.patch_doc =
    {
      id = "hooked";
      name = "Hooked";
      description = "";
      enabled = true;
      operator_authority = true;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables = [];
      inserts = [ hook ];
    }
  in
  let path config_root = Patchbay_toml.patch_file_path ~config_root ~id:"hooked" in
  let names needle msg =
    let nl = String.length needle and ml = String.length msg in
    let rec loop i =
      i + nl <= ml && (String.equal (String.sub msg i nl) needle || loop (i + 1))
    in
    loop 0
  in
  let refused_for_inserts ~label result =
    match result with
    | Error (Patchbay_toml.Save_rejected msg) ->
        Alcotest.(check bool)
          (Printf.sprintf "%s: the refusal names [[inserts]]: %s" label msg)
          true
          (names "[[inserts]] do not run yet" msg)
    | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
        Alcotest.failf "%s: [[inserts]] came back as a storage failure: %s" label
          msg
    | Ok () -> Alcotest.failf "%s: a patch that declares [[inserts]] was saved" label
  in
  with_temp_dir (fun config_root ->
      (* The authority check runs first: a Keeper hears that the patch needs
         the Operator, not that its hooks do not run. *)
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None hooked
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "a Keeper is refused for authority first: %s" msg)
            true
            (names "requires Operator" msg
            && not (names "[[inserts]] do not run yet" msg))
      | Error (Patchbay_toml.Save_storage_failed { detail = msg; step = _ }) ->
          Alcotest.failf "a Keeper's refusal came back as a storage failure: %s" msg
      | Ok () -> Alcotest.fail "a Keeper saved a patch that declares [[inserts]]");
      refused_for_inserts ~label:"Operator, new patch"
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None hooked);
      Alcotest.(check bool)
        "hooked.toml is not written" false (Sys.file_exists (path config_root));
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:None { hooked with inserts = [] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "the same patch without [[inserts]] should save: %s"
            (save_error_text err));
      (match
         Fs_compat.save_file_atomic (path config_root)
           (Patchbay_toml.to_toml_string hooked)
       with
      | Ok () -> ()
      | Error msg -> Alcotest.failf "offline write failed: %s" msg);
      let on_disk =
        match (Patchbay_toml.scan_dir ~config_root).active_patches with
        | [ ({ id = "hooked"; _ } as d) ] -> d
        | docs ->
            Alcotest.failf "scan_dir should load the one hooked file, got %d"
              (List.length docs)
      in
      Alcotest.(check int)
        "scan_dir still loads a file that holds [[inserts]]" 1
        (List.length on_disk.inserts);
      (* Switching the stored patch off while it keeps its hooks is refused too,
         and the file is left as it was. Saving it without the hooks works. *)
      let before = In_channel.with_open_bin (path config_root) In_channel.input_all in
      refused_for_inserts ~label:"Operator, disabling a stored patch with hooks"
        (Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk) { on_disk with enabled = false });
      Alcotest.(check string)
        "the stored file is unchanged" before
        (In_channel.with_open_bin (path config_root) In_channel.input_all);
      (match
         Patchbay_toml.save_atomic ~config_root ~caller:Patchbay_toml.Operator
           ~existing:(Some on_disk)
           { on_disk with enabled = false; inserts = [] }
       with
      | Ok () -> ()
      | Error err ->
          Alcotest.failf "the stored patch without [[inserts]] should save: %s"
            (save_error_text err));
      Alcotest.(check bool)
        "the saved file declares no [[inserts]]" false
        (names "[[inserts]]"
           (In_channel.with_open_bin (path config_root) In_channel.input_all)))

(* --- #58027: values the parser accepts but no event can match --- *)

(* A tool fact reaches a patch only from a [tool:<name>] cable, and that
   address refuses '.' and whitespace. A tool filter holding either can never
   match. A goal id may hold inner whitespace (Goal_store refuses only blank
   and padded ids), so [g 1] stays valid while a padded id never matches. *)
let test_parser_refuses_filter_and_gate_values_that_never_match () =
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "filter %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_filter raw)))
    [ "tool:fs.read"; "tool: masc_tasks" ];
  Alcotest.(check bool)
    "filter tool:masc_tasks is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "tool:masc_tasks"));
  Alcotest.(check bool)
    "filter on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_filter "goal: g1"));
  Alcotest.(check bool)
    "filter on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_filter "goal:g 1"));
  Alcotest.(check bool)
    "gate on a padded goal id is refused" true
    (Result.is_error (Patchbay_toml.parse_gate "goal_phase: g1=executing"));
  Alcotest.(check bool)
    "gate on a goal id with inner whitespace is accepted" true
    (Result.is_ok (Patchbay_toml.parse_gate "goal_phase:g 1=executing"))

(* A gate string comes from savePatch (CanBroadcast) and is parsed again by
   every scan of the patches directory. The same shape parsed at depth N and
   at depth 2N tells the two growths apart without an absolute number: work
   that grows with the input about doubles, work that grows with its square
   about quadruples. The old parser copied the inner string at every level
   and grew about 4 times (a copy of it allocated 25 GB in 5.7 s for 100,000
   levels). The bound 3 sits between the two. The shape nests both [all(]
   and [not(]. *)
let test_parse_gate_work_grows_linearly_with_nesting () =
  let nested depth =
    String.concat "" (List.init depth (fun _ -> "all(true,not("))
    ^ "approval_clear"
    ^ String.concat "" (List.init depth (fun _ -> "))"))
  in
  let allocated depth =
    let input = nested depth in
    let before = Gc.allocated_bytes () in
    let parsed = Patchbay_toml.parse_gate input in
    let after = Gc.allocated_bytes () in
    (match parsed with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "a depth %d gate should parse: %s" depth msg);
    after -. before
  in
  let depth = 2_000 in
  let single = allocated depth in
  let double = allocated (2 * depth) in
  Alcotest.(check bool)
    (Printf.sprintf
       "doubling the nesting multiplies parse_gate allocation by %.2f (< 3)"
       (double /. single))
    true
    (double /. single < 3.0)

(* save_atomic checks a new enabled patch against enabled peers. Peers that
   scan_dir quarantined for an offline cycle are enabled on disk, so a patch
   that closes a cycle with one of them is quarantined by the next scan. The
   save has to refuse it instead of reporting success. *)
let test_save_atomic_sees_enabled_peers_in_quarantine () =
  let a = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "a" } in
  let b = Patchbay_first_class.Mod_addon { run_id = "r"; installation_id = "b" } in
  let addon_patch ~id ~from_owner ~output ~to_target : Patchbay_toml.patch_doc =
    {
      id;
      name = id;
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          make_cable ~id:(id ^ "-cable") ~from_owner
            ~from_port:(Patchbay_first_class.Out_addon_output output)
            ~to_target ~to_port:Patchbay_first_class.In_addon_refresh ();
        ];
      inserts = [];
    }
  in
  let p1 = addon_patch ~id:"p1" ~from_owner:a ~output:"x" ~to_target:b in
  let p2 = addon_patch ~id:"p2" ~from_owner:b ~output:"y" ~to_target:a in
  let p4 = addon_patch ~id:"p4" ~from_owner:b ~output:"z" ~to_target:a in
  with_temp_dir (fun config_root ->
      Unix.mkdir (Patchbay_toml.patches_dir ~config_root) 0o755;
      List.iter
        (fun (doc : Patchbay_toml.patch_doc) ->
          match
            Fs_compat.save_file_atomic
              (Patchbay_toml.patch_file_path ~config_root ~id:doc.id)
              (Patchbay_toml.to_toml_string doc)
          with
          | Ok () -> ()
          | Error msg -> Alcotest.failf "offline write %s failed: %s" doc.id msg)
        [ p1; p2 ];
      Alcotest.(check (list string))
        "offline p1 and p2 are both quarantined" []
        (List.map
           (fun (d : Patchbay_toml.patch_doc) -> d.id)
           (Patchbay_toml.scan_dir ~config_root).active_patches);
      let names needle msg =
        let nl = String.length needle and ml = String.length msg in
        let rec loop i =
          i + nl <= ml
          && (String.equal (String.sub msg i nl) needle || loop (i + 1))
        in
        loop 0
      in
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None p4
       with
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.(check bool)
            (Printf.sprintf "the refusal names p1 and p4: %s" msg)
            true
            (names "'p1'" msg && names "'p4'" msg)
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "p4's cycle came back as a storage failure: %s" detail
      | Ok () ->
          Alcotest.fail
            "save_atomic accepted p4, which closes a cycle with enabled p1");
      Alcotest.(check bool)
        "p4.toml is not written" false
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p4"));
      (* A cycle among peers alone stays the scan's to quarantine: an enabled
         patch that is not on it still saves. *)
      let p5 =
        {
          (addon_patch ~id:"p5" ~from_owner:a ~output:"w" ~to_target:b) with
          cables =
            [
              make_cable ~id:"p5-cable"
                ~from_owner:Patchbay_first_class.Mod_tasks
                ~from_port:Patchbay_first_class.Out_task_submitted
                ~to_target:(Patchbay_first_class.Mod_keeper "alice")
                ~to_port:Patchbay_first_class.In_keeper_inbox ();
            ];
        }
      in
      (match
         Patchbay_toml.save_atomic ~config_root
           ~caller:(Patchbay_toml.Keeper "alice") ~existing:None p5
       with
      | Ok () -> ()
      | Error (Patchbay_toml.Save_rejected msg) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle was refused: %s" msg
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf
            "an enabled patch off the p1-p2 cycle hit a storage failure: %s"
            detail);
      Alcotest.(check bool)
        "p5.toml is written" true
        (Sys.file_exists (Patchbay_toml.patch_file_path ~config_root ~id:"p5")))

(* The one-pass parser builds the tree the recursive one built: a canonical
   gate prints back to the same text, and spaces around tokens read the same.
   Malformed gates stay refused. *)
let test_parse_gate_keeps_shape_and_refuses_malformed () =
  let prints_back ~label raw expected =
    match Patchbay_toml.parse_gate raw with
    | Ok gate ->
        Alcotest.(check string) label expected (Patchbay_toml.gate_to_string gate)
    | Error msg -> Alcotest.failf "%s: refused: %s" label msg
  in
  let canonical =
    "all(true,not(all(group_has_idle:builders,not(all(goal_phase:g \
     1=executing,approval_clear,false)))))"
  in
  prints_back ~label:"a canonical gate prints back" canonical canonical;
  prints_back ~label:"spaces around tokens"
    " not( all( true , false ) ) " "not(all(true,false))";
  List.iter
    (fun raw ->
      Alcotest.(check bool)
        (Printf.sprintf "gate %S is refused" raw)
        true
        (Result.is_error (Patchbay_toml.parse_gate raw)))
    [ ""; " "; "all()"; "all( )"; "all(,true)"; "all(true,)"; "all(true";
      "all(true))"; "not()"; "not(true)x"; "(true)"; "all((true))";
      "true,false"; "not (true)"; "all(true),all(false)" ]

(* One fact of every constructor and every case, and a verdict with and
   without its producer. *)
let fact_samples : Patchbay_signal.trigger_fact list =
  let open Patchbay_signal in
  [
    Turn_opened;
    Tool_called { tool_name = "t" };
    Tool_succeeded { tool_name = "t" };
    Tool_failed { tool_name = "t" };
    Turn_closed;
    Task_submitted;
    Task_created;
  ]
  @ List.map
      (fun transition -> Task_transitioned transition)
      [ Task_claimed; Task_started; Task_done; Task_cancelled; Task_released ]
  @ List.map
      (fun phase -> Goal_phase_changed phase)
      [
        Goal_executing;
        Goal_verifying;
        Goal_awaiting_confirmation;
        Goal_completed;
        Goal_dropped;
        Goal_paused;
        Goal_blocked;
      ]
  @ [ Goal_criterion_reviewed ]
  @ List.map
      (fun verdict -> Verification_verdict { verdict; producer = None })
      [ Verdict_approved; Verdict_rejected ]
  @ [
      Verification_verdict { verdict = Verdict_approved; producer = Some "w1" };
    ]
  @ [
      Artifact_published;
      Addon_output_committed { output_id = "rows" };
      Addon_action_completed { action_id = "compose" };
      Group_all_idle;
      Patch_stalled;
      Barrier_released;
      Quorum_settled;
    ]

(* A new fact constructor stops this match from compiling. Give it the next
   rank, a sample in [fact_samples], and count it in [fact_constructor_count]. *)
let fact_constructor_rank : Patchbay_signal.trigger_fact -> int = function
  | Patchbay_signal.Turn_opened -> 0
  | Patchbay_signal.Tool_called _ -> 1
  | Patchbay_signal.Tool_succeeded _ -> 2
  | Patchbay_signal.Tool_failed _ -> 3
  | Patchbay_signal.Turn_closed -> 4
  | Patchbay_signal.Task_submitted -> 5
  | Patchbay_signal.Task_created -> 6
  | Patchbay_signal.Task_transitioned _ -> 7
  | Patchbay_signal.Goal_phase_changed _ -> 8
  | Patchbay_signal.Goal_criterion_reviewed -> 9
  | Patchbay_signal.Verification_verdict _ -> 10
  | Patchbay_signal.Artifact_published -> 11
  | Patchbay_signal.Addon_output_committed _ -> 12
  | Patchbay_signal.Addon_action_completed _ -> 13
  | Patchbay_signal.Group_all_idle -> 14
  | Patchbay_signal.Patch_stalled -> 15
  | Patchbay_signal.Barrier_released -> 16
  | Patchbay_signal.Quorum_settled -> 17

let fact_constructor_count = 18

let test_every_fact_constructor_has_a_sample () =
  Alcotest.(check (list int))
    "one rank per constructor, each sampled"
    (List.init fact_constructor_count Fun.id)
    (List.sort_uniq Int.compare (List.map fact_constructor_rank fact_samples))

(* Every fact survives the state file: each sample waits in a busy group's
   inbox, and the state written and read back holds the same envelopes. *)
let test_every_queued_fact_survives_the_state_file () =
  let workers = must_id "workers" in
  let cable id port : Patchbay_signal.cable =
    {
      id;
      from_jack = { owner = Patchbay_first_class.Mod_tasks; port };
      to_jack =
        {
          target = Patchbay_first_class.Mod_group workers;
          port = Patchbay_first_class.In_group_dispatch_one;
        };
      wake = Patchbay_first_class.Wake_now;
      filter = Patchbay_signal.Filter_any;
      exclude_actor = false;
      gate = None;
    }
  in
  let patch : Patchbay_toml.patch_doc =
    {
      id = "queue-every-fact";
      name = "Queue every fact";
      description = "";
      enabled = true;
      operator_authority = false;
      archetype = None;
      cover = None;
      mounted = [];
      bays = [];
      utilities = [];
      cables =
        [
          cable "c-all" Patchbay_first_class.Out_all;
          cable "c-stalled" Patchbay_first_class.Out_stalled;
        ];
      inserts = [];
    }
  in
  let rosters : Patchbay_engine.group_roster list =
    [ { group_id = workers; members = [ ("w1", Patchbay_engine.Member_busy) ] } ]
  in
  let state, _ =
    List.fold_left
      (fun (state, index) fact ->
        let env : Patchbay_signal.trigger_envelope =
          {
            event_id = Printf.sprintf "e%d" index;
            source = Patchbay_first_class.Mod_tasks;
            subject_key = Printf.sprintf "s%d" index;
            fact;
            refs = [];
            actor = None;
          }
        in
        let state, (_ : Patchbay_engine.dispatched_effect list) =
          Patchbay_engine.step_trigger ~patches:[ patch ]
            ~eval_gate:(fun (_ : Patchbay_signal.gate_condition) -> true)
            ~rosters
            ~owner_of_subject:(fun ~subject_key:_ -> None)
            state env
        in
        (state, index + 1))
      (Patchbay_engine.empty_state, 0)
      fact_samples
  in
  let queued state =
    List.map
      (fun (item : Patchbay_engine.group_inbox_item) -> item.envelope.fact)
      (Patchbay_engine.group_inbox state ~group_id:workers)
  in
  Alcotest.(check int)
    "every fact waits in the inbox" (List.length fact_samples)
    (List.length (queued state));
  let json = Patchbay_engine.state_to_yojson state in
  match Patchbay_engine.state_of_yojson json with
  | Error detail -> Alcotest.failf "the state file does not read back: %s" detail
  | Ok restored ->
      Alcotest.(check bool)
        "the facts read back" true
        (queued restored = fact_samples);
      Alcotest.(check string)
        "the state writes back the same"
        (Yojson.Safe.to_string json)
        (Yojson.Safe.to_string (Patchbay_engine.state_to_yojson restored))

(* --- #58026: Sample & Hold as RFC-a-patch-cable §6.2 (2026-12-09) states it.

   Between rounds the woken Keepers start a turn, which clears the pending
   wake of their cables (§6.2-2). The next arrival then meets the Sample &
   Hold decision itself, so each check names the one outcome §6.2 gives. *)

let audit_patch ?(utilities = []) ~id cables : Patchbay_toml.patch_doc =
  {
    id;
    name = id;
    description = "";
    enabled = true;
    operator_authority = false;
    archetype = None;
    cover = None;
    mounted = [];
    bays = [];
    utilities;
    cables;
    inserts = [];
  }

(* With [world], the step reads it and hands its wakes over; without, no
   turn ever starts. *)
let audit_step ?(rosters = []) ?world patches st env =
  let wakes = Option.fold ~none:(no_turns_in st) ~some:world_fates world in
  let st', fx =
    Patchbay_engine.step_trigger ~wakes ~patches ~eval_gate:(fun _ -> true)
      ~rosters ~owner_of_subject:(fun ~subject_key:_ -> None) st env
  in
  Option.iter (fun w -> world_sent w fx) world;
  (st', fx)

let audit_task_submitted ~event_id ~rev : Patchbay_signal.trigger_envelope =
  {
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = "t1";
    fact = Patchbay_signal.Task_submitted;
    refs = [ task_ref "t1" rev ];
    actor = Some "bob";
  }

let audit_turn_closed keeper_name : Patchbay_signal.trigger_envelope =
  produced
    (Patchbay_producer.Keeper_turn_closed
       { event_id = "turn-" ^ keeper_name; keeper_name })

let audit_tool ~event_id ~outcome : Patchbay_signal.trigger_envelope =
  produced
    (Patchbay_producer.Tool_settled
       { event_id; tool_name = "masc_tasks"; outcome; actor = Some "k" })

let after_turns ~world patches st keepers =
  List.fold_left
    (fun st keeper ->
      turn_starts world keeper;
      fst (audit_step ~world patches st (audit_turn_closed keeper)))
    st keepers

(* §6.2-2: a carry cable never sends Patch_stalled; carry wakes nobody. *)
let test_engine_carry_cable_never_sends_stalled () =
  let patches =
    [
      audit_patch ~id:"carry-only"
        [
          make_cable ~id:"to-k-carry" ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "k")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~wake:Patchbay_first_class.Wake_carry ~exclude_actor:false ();
        ];
    ]
  in
  let st1, _ =
    audit_step patches Patchbay_engine.empty_state
      (audit_task_submitted ~event_id:"e1" ~rev:"d1")
  in
  let st2, fx2 =
    audit_step patches st1 (audit_task_submitted ~event_id:"e2" ~rev:"d1")
  in
  let _, fx3 =
    audit_step patches st2 (audit_task_submitted ~event_id:"e3" ~rev:"d1")
  in
  Alcotest.(check (list string))
    "a blocked carry cable sends no Patch_stalled" []
    (stalled_sources (fx2 @ fx3))

(* §6.2-1: a blocked cable into keeper:K or group:G sends Patch_stalled from
   that module. §6.2-2: once per stored value. *)
let test_engine_stall_comes_from_the_target_once () =
  let world = wake_world () in
  let rev = must_id "rev" in
  let patches =
    [
      audit_patch ~id:"stall-target"
        [
          make_cable ~id:"to-k" ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "k")
            ~to_port:Patchbay_first_class.In_keeper_inbox ~exclude_actor:false
            ();
          make_cable ~id:"to-rev" ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_group rev)
            ~to_port:Patchbay_first_class.In_group_dispatch_one
            ~exclude_actor:false ();
        ];
    ]
  in
  let rosters : Patchbay_engine.group_roster list =
    [ { group_id = rev; members = [ ("rev-1", Patchbay_engine.Member_idle) ] } ]
  in
  let st1, fx1 =
    audit_step ~rosters ~world patches Patchbay_engine.empty_state
      (audit_task_submitted ~event_id:"e1" ~rev:"d1")
  in
  Alcotest.(check (list string))
    "the first submit wakes k and rev-1" [ "k"; "rev-1" ]
    (List.sort String.compare (woke_keepers fx1));
  let st1 = after_turns ~world patches st1 [ "k"; "rev-1" ] in
  let st2, fx2 =
    audit_step ~rosters ~world patches st1
      (audit_task_submitted ~event_id:"e2" ~rev:"d1")
  in
  let _, fx3 =
    audit_step ~rosters ~world patches st2
      (audit_task_submitted ~event_id:"e3" ~rev:"d1")
  in
  Alcotest.(check (list string))
    "the second submit stalls at each blocked target, not at domain:tasks"
    [ "group:rev"; "keeper:k" ]
    (List.sort String.compare (stalled_sources fx2));
  Alcotest.(check (list string)) "and wakes nobody" [] (woke_keepers fx2);
  Alcotest.(check (list string))
    "the third submit of the same value stalls nowhere again" []
    (stalled_sources fx3 @ woke_keepers fx3)

(* §6.2-1: an envelope without refs is not compared by its event id. A tool
   loop and a Join of ref-less envelopes stop after one round when nothing
   new was left. *)
let test_engine_refless_loops_stop_without_progress () =
  let world = wake_world () in
  let tool_loop =
    [
      audit_patch ~id:"tool-loop"
        [
          make_cable ~id:"tool-to-k"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_tasks")
            ~from_port:Patchbay_first_class.Out_tool_succeeded
            ~to_target:(Patchbay_first_class.Mod_keeper "k")
            ~to_port:Patchbay_first_class.In_keeper_inbox ~exclude_actor:false
            ();
        ];
    ]
  in
  let st1, fx1 =
    audit_step ~world tool_loop Patchbay_engine.empty_state
      (audit_tool ~event_id:"tool-1" ~outcome:Patchbay_producer.Succeeded)
  in
  Alcotest.(check (list string)) "the first tool event wakes k" [ "k" ]
    (woke_keepers fx1);
  let st1 = after_turns ~world tool_loop st1 [ "k" ] in
  let _, fx2 =
    audit_step ~world tool_loop st1
      (audit_tool ~event_id:"tool-2" ~outcome:Patchbay_producer.Succeeded)
  in
  Alcotest.(check (list string))
    "a second tool event with no progress does not wake k again" []
    (woke_keepers fx2);
  Alcotest.(check (list string)) "it stalls at keeper:k instead" [ "keeper:k" ]
    (stalled_sources fx2);
  let pair = must_id "pair" in
  let join_loop =
    [
      audit_patch ~id:"join-loop"
        ~utilities:[ (pair, `Join [ "ok"; "failed" ]) ]
        [
          make_cable ~id:"ok-in"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_tasks")
            ~from_port:Patchbay_first_class.Out_tool_succeeded
            ~to_target:(Patchbay_first_class.Mod_utility pair)
            ~to_port:(Patchbay_first_class.In_utility_slot "ok")
            ~exclude_actor:false ();
          make_cable ~id:"failed-in"
            ~from_owner:(Patchbay_first_class.Mod_tool "masc_tasks")
            ~from_port:Patchbay_first_class.Out_tool_failed
            ~to_target:(Patchbay_first_class.Mod_utility pair)
            ~to_port:(Patchbay_first_class.In_utility_slot "failed")
            ~exclude_actor:false ();
          make_cable ~id:"fire-to-k"
            ~from_owner:(Patchbay_first_class.Mod_utility pair)
            ~from_port:Patchbay_first_class.Out_utility_fire
            ~to_target:(Patchbay_first_class.Mod_keeper "k")
            ~to_port:Patchbay_first_class.In_keeper_inbox ~exclude_actor:false
            ();
        ];
    ]
  in
  let round st ~ok_id ~failed_id =
    let st, fx_ok =
      audit_step ~world join_loop st
        (audit_tool ~event_id:ok_id ~outcome:Patchbay_producer.Succeeded)
    in
    let st, fx_failed =
      audit_step ~world join_loop st
        (audit_tool ~event_id:failed_id ~outcome:Patchbay_producer.Failed)
    in
    (st, fx_ok @ fx_failed)
  in
  let st1, fx1 =
    round Patchbay_engine.empty_state ~ok_id:"join-ok-1" ~failed_id:"join-failed-1"
  in
  Alcotest.(check (list string)) "the first Join release wakes k" [ "k" ]
    (woke_keepers fx1);
  let st1 = after_turns ~world join_loop st1 [ "k" ] in
  let _, fx2 = round st1 ~ok_id:"join-ok-2" ~failed_id:"join-failed-2" in
  Alcotest.(check (list string))
    "a second ref-less Join release with no progress does not wake k again" []
    (woke_keepers fx2);
  Alcotest.(check (list string)) "the Join release stalls at keeper:k"
    [ "keeper:k" ] (stalled_sources fx2)

(* §6.2-2: while a wake sent on a cable has not run as a turn, a new envelope
   on that cable sends no new wake and no Patch_stalled. An at_tick wake waits
   for the tick. *)
let test_engine_pending_at_tick_wake_holds_the_cable () =
  let patches =
    [
      audit_patch ~id:"tick"
        [
          make_cable ~id:"to-k-tick" ~from_owner:Patchbay_first_class.Mod_tasks
            ~from_port:Patchbay_first_class.Out_task_submitted
            ~to_target:(Patchbay_first_class.Mod_keeper "k")
            ~to_port:Patchbay_first_class.In_keeper_inbox
            ~wake:Patchbay_first_class.Wake_at_tick ~exclude_actor:false ();
        ];
    ]
  in
  let st1, fx1 =
    audit_step patches Patchbay_engine.empty_state
      (audit_task_submitted ~event_id:"e1" ~rev:"d1")
  in
  Alcotest.(check (list string)) "the first submit wakes k at the tick" [ "k" ]
    (woke_keepers fx1);
  let _, fx2 =
    audit_step patches st1 (audit_task_submitted ~event_id:"e2" ~rev:"d2")
  in
  Alcotest.(check (list string))
    "a new revision before the pending wake runs sends no second wake" []
    (woke_keepers fx2);
  Alcotest.(check (list string))
    "and no Patch_stalled" [] (stalled_sources fx2)

let () =
  Alcotest.run "patchbay_core"
    [
      ( "keeper_group_config",
        [
          Alcotest.test_case "id validation" `Quick test_group_id_validation;
          Alcotest.test_case "toml round-trip" `Quick test_group_toml_round_trip;
          Alcotest.test_case "toml strict rejections" `Quick
            test_group_toml_strict_rejections;
          Alcotest.test_case "membership resolution 5 cases" `Quick
            test_group_membership_resolution;
          Alcotest.test_case "membership loaded for one keeper" `Quick
            test_group_membership_loaded_for_one_keeper;
          Alcotest.test_case "stored group resolves to a group file" `Quick
            test_stored_group_resolves_only_to_a_group_file;
          Alcotest.test_case "store and delete guard" `Quick
            test_group_store_and_delete_guard;
        ] );
      ( "patchbay_signal",
        [
          Alcotest.test_case "allows group feedback cycle" `Quick
            test_signal_allows_group_feedback_cycle;
          Alcotest.test_case "rejects 0-delay utility cycle" `Quick
            test_signal_rejects_utility_combinational_cycle;
          Alcotest.test_case "rejects bad slots, branches, quorum, refs" `Quick
            test_signal_rejects_bad_slots_branches_quorum_and_refs;
          Alcotest.test_case "tool and bidirectional addon jacks" `Quick
            test_signal_tool_and_bidirectional_addon_jacks;
          Alcotest.test_case "union graph Tarjan SCC cycles" `Quick
            test_signal_union_tarjan_scc;
        ] );
      ( "patchbay_toml",
        [
          Alcotest.test_case "full TOML round-trip" `Quick
            test_patchbay_toml_round_trip;
          Alcotest.test_case "strict schema rejections" `Quick
            test_patchbay_toml_strict_rejections;
          Alcotest.test_case "2-tier authority enforcement" `Quick
            test_patchbay_two_tier_authority;
          Alcotest.test_case "tool and bidirectional addon TOML" `Quick
            test_patchbay_toml_tool_and_addon_jacks;
          Alcotest.test_case "optional archetype and CSP-safe cover" `Quick
            test_patchbay_toml_archetype_and_cover;
          Alcotest.test_case "save_atomic refuses [[inserts]] until they run"
            `Quick test_save_atomic_refuses_inserts_until_they_run;
        ] );
      ( "patchbay_engine",
        [
          Alcotest.test_case "dispatch_one, exclude_actor, work-stealing drain"
            `Quick test_engine_dispatch_one_exclude_actor_and_work_stealing;
          Alcotest.test_case "a wake names its patch and the jack it leaves"
            `Quick test_a_wake_names_its_patch_and_the_jack_its_cable_leaves;
          Alcotest.test_case "route_owner, broadcast, quorum" `Quick
            test_engine_route_owner_broadcast_and_quorum;
          Alcotest.test_case "dual-point sample & hold feedback guard" `Quick
            test_engine_sample_and_hold_dual_point;
          Alcotest.test_case "join barrier, gate, switch, JSON round-trip"
            `Quick test_engine_join_gate_switch_and_json_round_trip;
          Alcotest.test_case "tool, addon actuation, S&H, JSON round-trip"
            `Quick test_engine_tool_addon_actuation_and_json_round_trip;
          Alcotest.test_case
            "multi-patch scoping, stall isolation, strict JSON, save round-trip"
            `Quick
            test_engine_multi_patch_scoping_stall_isolation_and_strict_json;
          Alcotest.test_case
            "cross-patch union save_atomic, scan_dir quarantine, engine defense"
            `Quick test_cross_patch_union_save_scan_and_engine;
          Alcotest.test_case
            "save_atomic storage failure is not a rejection" `Quick
            test_save_atomic_storage_failure_is_not_a_rejection;
          Alcotest.test_case "save_atomic write failure names the write step"
            `Quick test_save_atomic_write_failure_names_the_write_step;
          Alcotest.test_case
            "per-cable last activity, ?now_unix, strict cable_activity" `Quick
            test_engine_cable_last_activity_and_json_compat;
          Alcotest.test_case
            "cross-patch shared cable_id inbox drain activity" `Quick
            test_engine_cross_patch_shared_cable_id_drain;
          Alcotest.test_case
            "first-class modules: TOML, fusion deliberate, goal port, state"
            `Quick test_first_class_modules_parse_route_and_persist;
          Alcotest.test_case
            "heard_at address sets, verdict producer, and (keeper, wake id) wake merge"
            `Quick test_heard_at_address_sets_and_wake_deduplication;
          Alcotest.test_case
            "wake decision table is the extraction, not a copy in the engine"
            `Quick test_wake_decision_table_matches_extraction;
          Alcotest.test_case
            "a repeated revision on a carry cable is quiet, not stalled"
            `Quick test_engine_carry_repeat_is_quiet;
        ] );
      ( "fact_codecs",
        [
          Alcotest.test_case "every fact constructor has a sample" `Quick
            test_every_fact_constructor_has_a_sample;
          Alcotest.test_case "every queued fact survives the state file"
            `Quick test_every_queued_fact_survives_the_state_file;
        ] );
      ( "patchbay_toml_dead_values",
        [
          Alcotest.test_case "filter and gate values that never match" `Quick
            test_parser_refuses_filter_and_gate_values_that_never_match;
          Alcotest.test_case "parse_gate work grows linearly with nesting"
            `Quick test_parse_gate_work_grows_linearly_with_nesting;
          Alcotest.test_case "save_atomic sees enabled peers in quarantine"
            `Quick test_save_atomic_sees_enabled_peers_in_quarantine;
          Alcotest.test_case "parse_gate keeps shape and refuses malformed"
            `Quick test_parse_gate_keeps_shape_and_refuses_malformed;
        ] );
      ( "patchbay_engine_rfc_6_2",
        [
          Alcotest.test_case "a carry cable never sends Patch_stalled" `Quick
            test_engine_carry_cable_never_sends_stalled;
          Alcotest.test_case "a stall comes from the target, once per value"
            `Quick test_engine_stall_comes_from_the_target_once;
          Alcotest.test_case "ref-less loops stop without progress" `Quick
            test_engine_refless_loops_stop_without_progress;
          Alcotest.test_case "a pending at_tick wake holds its cable" `Quick
            test_engine_pending_at_tick_wake_holds_the_cable;
        ] );
    ]
