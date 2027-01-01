open Test_patchbay_runtime_fixture

module Patchbay_routing = Masc.Patchbay_routing

module Workspace = Masc.Workspace

module FC = Patchbay_first_class

(* The dataset frames an observer hears while [f] runs, oldest first. *)
let observed_dataset_frames ~id f =
  let heard = ref [] in
  Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id
    ~callback:(fun (event : Masc.Sse.external_event) ->
      match event.ext_payload with
      | `Assoc fields
        when List.assoc_opt "type" fields
             = Some (`String Masc.Workspace_dataset_event.event_type) ->
          heard := fields :: !heard
      | _ -> ())
    ();
  Fun.protect
    ~finally:(fun () -> Masc.Sse.unsubscribe_external id)
    (fun () ->
      f ();
      List.rev !heard)

let task_submitted_envelope ~event_id : Patchbay_signal.trigger_envelope =
  {
    event_id;
    source = Patchbay_first_class.Mod_tasks;
    subject_key = "task-7";
    fact = Patchbay_signal.Task_submitted;
    refs = [];
    actor = None;
  }

(* A pass that fires tells the observers to read the patchbay again, in the
   frame every observer reader admits. A pass with no patch tells nothing. *)
let test_a_pass_that_fires_announces_the_patchbay () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let now = 1_700_000_200.0 in
  let quiet =
    observed_dataset_frames ~id:"patchbay-announce-quiet" (fun () ->
        match
          Patchbay_routing.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-quiet")
        with
        | [] -> ()
        | _ :: _ -> Alcotest.fail "no patch, yet the pass fired")
  in
  Alcotest.(check int) "no patch: nothing announced" 0 (List.length quiet);
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "announce.toml")
    "[patch]\nname = \"Announce\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-carry\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"keeper:alpha.in.inbox\"\nwake = \"carry\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let fired =
    observed_dataset_frames ~id:"patchbay-announce-fired" (fun () ->
        match
          Patchbay_routing.emit_trigger ~config ~now
            (task_submitted_envelope ~event_id:"ev-fired")
        with
        | [ _ ] -> ()
        | effects ->
            Alcotest.failf "expected one wake, got %d" (List.length effects))
  in
  match fired with
  | [ fields ] ->
      Alcotest.(check bool)
        "the frame names the patchbay dataset" true
        (Masc.Workspace_dataset_event.of_fields fields
         = Ok Masc.Workspace_dataset_event.Patchbay);
      Alcotest.(check bool)
        "every observer reader admits it" true
        (Masc.Sse.event_visibility (`Assoc fields) = Masc.Sse.Unrestricted)
  | frames ->
      Alcotest.failf "expected one announcement, heard %d" (List.length frames)

let read_enabled_patch ~config_root id =
  match List.find_opt (fun (doc : Patchbay_toml.patch_doc) -> String.equal id doc.id)
          (Patchbay_routing.read_patches ~config_root ()).enabled with
  | Some patch -> patch
  | None -> Alcotest.failf "missing patch %s" id

let test_coalesced_wake_keeps_each_planned_revision () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let cable = carry_cable ~id:"shared" ~from:"domain:tasks.out.task_submitted"
      ~to_:"keeper:watcher.in.inbox" in
  List.iter (fun name -> write_carry_patch ~config_root ~name [ cable ]) [ "first"; "second" ];
  let read = read_enabled_patch ~config_root in
  let plan event_id =
    Patchbay_routing.plan ~config ~subject_owner:Patchbay_routing.Owner_in_backlog
      (task_submitted_envelope ~event_id)
  in
  let run (pass : Patchbay_routing.pass) =
    Alcotest.(check int) "only one wake" 1 (List.length (pass.run pass.effects))
  in
  let first, second = read "first", read "second" in
  let pending = plan "before" in
  let changed = { first with description = "edited after planning" } in
  write_raw (Filename.concat (Filename.concat config_root "patches") "first.toml")
    (Patchbay_toml.to_toml_string changed);
  run pending;
  run (plan "after");
  let lines = passage_lines ~config in
  let version (doc : Patchbay_toml.patch_doc) =
    Some (Agent_core_sha256.hex (Patchbay_toml.to_toml_string doc))
  in
  let line_for event_id (patch : Patchbay_toml.patch_doc) =
    match List.filter (fun (line : Patchbay_passage.t) ->
      String.equal line.envelope.event_id event_id && String.equal line.patch_id patch.id) lines with
    | [ line ] ->
      Alcotest.(check (option string)) "version from this patch at planning time"
        (version patch) (Option.map Agent_core_sha256.to_hex line.patch_revision);
      line
    | found -> Alcotest.failf "%s/%s: expected one line, got %d"
        event_id patch.id (List.length found)
  in
  let original = line_for "before" first in
  let other = line_for "before" second in
  Alcotest.(check bool) "both lines describe a single delivered row" true
    (match original.outcome, other.outcome with
     | Delivered { row_id = Some a }, Delivered { row_id = Some b } -> String.equal a b
     | _ -> false);
  let _updated = line_for "after" changed in
  let _unchanged = line_for "after" second in
  let fields = Patchbay_passage.to_yojson original |> Yojson.Safe.Util.to_assoc
    |> List.remove_assoc "patch_revision" in
  (match Patchbay_passage.of_yojson (`Assoc fields) with
   | Ok { patch_revision = None; _ } -> ()
   | _ -> Alcotest.fail "legacy lines must stay readable without inventing revisions");
  List.iter (fun invalid ->
    Alcotest.(check bool) "malformed revisions are not legacy records" true
      (Result.is_error (Patchbay_passage.of_yojson (`Assoc (("patch_revision", invalid) :: fields)))))
    [ `Null; `String "not-a-revision"; `String (String.make 64 'z') ]

(* A Task submission told through the hook the backlog calls, on two cables:
   one to a Keeper, one to a name no Keeper has. The first adds a queue row
   and a line that names the row. The second adds no row, and a line that
   says why. Query.patchbay tells the two apart from the record. *)
let test_a_delivery_is_a_line_of_the_passage_record () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-told" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-nobody" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:nobody.in.inbox"
    ];
  let revision = Patchbay_toml.revision (read_enabled_patch ~config_root "told") in
  let deliveries = ref [] in
  Otel_spans.with_test_event_emitter ~enabled:true ~emit_event:(fun ~name:_ ~attrs:_ -> ())
    ~emit_attrs:(fun ~attrs ->
      match List.assoc_opt "masc.patchbay.outcome" attrs with
      | Some (`String outcome) -> deliveries := outcome :: !deliveries
      | Some _ | None -> ())
    (fun () -> with_installed_runtime ~config (fun () ->
      publish_committed_move
        config
        (submitted_move ~agent_name:"worker-1" ~task_id:"task-7" ()) ()));
  Alcotest.(check (list string)) "delivery outcomes agree with queue and passage records"
    ["delivered"; "withheld"] (List.sort String.compare !deliveries);
  let row_id, event_id =
    match queued_row_ids ~config "watcher" with
    | [ row ] -> row
    | rows ->
        Alcotest.failf "expected one row for the watcher, got %d"
          (List.length rows)
  in
  check_rows "a name no Keeper has gets no row" []
    (queued_events ~config "nobody");
  let lines = passage_lines ~config in
  let line_of cable_id =
    match
      List.filter
        (fun (line : Patchbay_passage.t) -> String.equal line.cable_id cable_id)
        lines
    with
    | [ line ] ->
        Alcotest.(check (option string)) ("planned revision on " ^ cable_id)
          (Some (Agent_core_sha256.to_hex revision))
          (Option.map Agent_core_sha256.to_hex line.patch_revision);
        line
    | found ->
        Alcotest.failf "expected one line for %s, got %d" cable_id
          (List.length found)
  in
  let told = line_of "c-told" in
  Alcotest.(check string) "the line names its patch" "told" told.patch_id;
  Alcotest.(check string) "and the event it carried" event_id
    told.envelope.event_id;
  Alcotest.(check bool) "it was for the watcher's next turn" true
    (told.receiver
    = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry });
  Alcotest.(check bool) "and it names the row the queue holds" true
    (told.outcome = Patchbay_passage.Delivered { row_id = Some row_id });
  let nobody = line_of "c-nobody" in
  Alcotest.(check bool) "the other line is for the name no Keeper has" true
    (nobody.receiver
    = Patchbay_passage.Keeper { name = "nobody"; wake = FC.Wake_carry });
  Alcotest.(check bool) "and says so" true
    (nobody.outcome = Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent);
  let cables = queried_cables ~config in
  let open Yojson.Safe.Util in
  let told_answer = List.assoc "c-told" cables in
  Alcotest.(check (option string))
    "the delivering cable last carried the Task" (Some "task-7")
    (to_string_option (member "lastSubjectKey" told_answer));
  Alcotest.(check (option (float 0.001)))
    "at the time its line records" (Some told.at)
    (to_number_option (member "lastFiredAt" told_answer));
  Alcotest.check json "nothing undelivered, and its row still waits"
    (Yojson.Safe.from_string {|{"undelivered":[],"waiting":{"rowCount":1}}|})
    (member "passage" told_answer);
  let nobody_answer = List.assoc "c-nobody" cables in
  Alcotest.(check (option string))
    "the other cable delivered nothing" None
    (to_string_option (member "lastSubjectKey" nobody_answer));
  Alcotest.check json "and counts the line with its reason"
    (Yojson.Safe.from_string
       {|{"undelivered":[{"reason":"KEEPER_ABSENT","count":1}],"waiting":{"rowCount":0}}|})
    (member "passage" nobody_answer);
  (* Both cables are changed under their ids. The one that delivered nothing
     now ends at a group's jack, and the one that delivered starts at another
     port. A line carries the two ends its cable had, so neither cable
     answers for the line written before, nor for the row that line added. *)
  write_raw
    (Filename.concat (Filename.concat config_root "groups") "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-told" ~from:"domain:tasks.out.task_done"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-nobody" ~from:"domain:tasks.out.task_submitted"
        ~to_:"group:reviewers.in.dispatch_one"
    ];
  let changed = queried_cables ~config in
  let no_line =
    Yojson.Safe.from_string {|{"undelivered":[],"waiting":{"rowCount":0}}|}
  in
  Alcotest.check json "a cable moved to a group's jack has no line yet" no_line
    (member "passage" (List.assoc "c-nobody" changed));
  Alcotest.check json "a cable moved to another port has no line and no row"
    no_line
    (member "passage" (List.assoc "c-told" changed))

(* A row stays in the queue until the turn that took it ends, so the answer
   says which rows a running turn has: the cable that added one is at work.
   Another cable to the same Keeper is not, and neither is any cable during a
   turn the Keeper's own cadence started. *)
let test_a_cable_names_the_running_turn_that_took_its_row () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  write_carry_patch ~config_root ~name:"told"
    [ carry_cable ~id:"c-submitted" ~from:"domain:tasks.out.task_submitted"
        ~to_:"keeper:watcher.in.inbox"
    ; carry_cable ~id:"c-done" ~from:"domain:tasks.out.task_done"
        ~to_:"keeper:watcher.in.inbox"
    ];
  let base_path = config.base_path in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear ())
    (fun () ->
      register_running ~config "watcher";
      with_installed_runtime ~config (fun () ->
          publish_committed_move
            config
            (submitted_move ~agent_name:"worker-1" ~task_id:"task-7" ()) ());
      let taken =
        match
          Masc.Keeper_registry_event_queue.snapshot_result ~base_path "watcher"
        with
        | Error detail -> Alcotest.fail detail
        | Ok queue ->
            List.map
              (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.payload)
              (Keeper_event_queue.to_list queue)
      in
      Alcotest.(check int) "the watcher's queue holds one row" 1
        (List.length taken);
      let waiting_at cable_id =
        let cable =
          List.assoc cable_id
            (queried_cables_with ~waiting:"rowCount turns { keeperName startedAt }"
               ~config)
        in
        Yojson.Safe.Util.(member "waiting" (member "passage" cable))
      in
      let row_with_no_turn = Yojson.Safe.from_string {|{"rowCount":1,"turns":[]}|} in
      let no_row = Yojson.Safe.from_string {|{"rowCount":0,"turns":[]}|} in
      let during wake check_answer =
        let observation_token = Masc.Keeper_turn_observation_token.fresh () in
        Masc.Keeper_registry.mark_turn_started ~observation_token ~base_path
          ~wake ~turn_id:1 "watcher";
        check_answer ();
        Masc.Keeper_registry.mark_turn_finished ~observation_token ~base_path
          "watcher"
      in
      Alcotest.check json "a row no turn has taken" row_with_no_turn
        (waiting_at "c-submitted");
      during Masc.Keeper_registry.Proactive_tick (fun () ->
          Alcotest.check json "a turn that took no row lights no cable"
            row_with_no_turn
            (waiting_at "c-submitted"));
      during (Masc.Keeper_registry.Woken taken) (fun () ->
          let started_at =
            match Masc.Keeper_registry.get ~base_path "watcher" with
            | Some { current_turn_observation = Some turn; _ } -> turn.started_at
            | Some { current_turn_observation = None; _ } | None ->
                Alcotest.fail "the watcher is in no turn"
          in
          Alcotest.check json "the cable that added the row names the turn"
            (`Assoc
               [ ("rowCount", `Int 1)
               ; ( "turns"
                 , `List
                     [ `Assoc
                         [ ("keeperName", `String "watcher")
                         ; ("startedAt", `Float started_at)
                         ]
                     ] )
               ])
            (waiting_at "c-submitted");
          Alcotest.check json "the Keeper's other cable does not" no_row
            (waiting_at "c-done"));
      Alcotest.check json "the turn's end leaves no turn" row_with_no_turn
        (waiting_at "c-submitted"))

(* A group nobody is found in is not called empty while a Keeper's
   declaration does not load: that Keeper may name the group. *)
let test_an_unread_declaration_is_not_an_empty_group () =
  with_workspace @@ fun ~base_path ~config_root ~config ->
  let groups_dir = Filename.concat config_root "groups" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  write_raw (Filename.concat groups_dir "reviewers.toml")
    "[group]\nname = \"Reviewers\"\ndescription = \"\"\ninstructions = \"\"\ngoals = []\n";
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "to-reviewers.toml")
    "[patch]\nname = \"To reviewers\"\ndescription = \"\"\nenabled = true\n\
     operator_authority = false\n\n\
     [[cables]]\nid = \"c-review\"\nfrom = \"domain:tasks.out.task_submitted\"\n\
     to = \"group:reviewers.in.dispatch_one\"\nwake = \"now\"\nwhen = \"any\"\n\
     exclude_actor = false\n";
  let outcome_of event_id =
    emit ~config ~now:t0 (task_submitted ~event_id ~task_id:"task-1");
    match
      List.filter
        (fun (line : Patchbay_passage.t) ->
          String.equal line.envelope.event_id event_id)
        (passage_lines ~config)
    with
    | [ line ] -> line.outcome
    | lines ->
        Alcotest.failf "expected one line for %s, got %d" event_id
          (List.length lines)
  in
  Alcotest.(check bool) "every file was read: the group has no member" true
    (outcome_of "ev-empty"
    = Patchbay_passage.Not_delivered Patchbay_passage.No_group_member);
  write_raw (Filename.concat keepers_dir "rev-a.toml") "[keeper\n";
  Alcotest.(check bool)
    "a declaration that does not load may name the group" true
    (outcome_of "ev-unread"
    = Patchbay_passage.Not_delivered Patchbay_passage.Group_members_unread)

(* The newest lines of one cable come first and reach into the day before.
   Another cable's lines, and the same cable id in another patch, are not
   among them. *)
let test_a_cables_newest_lines_come_first () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let seconds_per_day = 86_400.0 in
  let yesterday = now -. seconds_per_day in
  let line ~at ~patch_id ~cable_id ~n : Patchbay_passage.t =
    {
      at;
      patch_id;
      cable_id;
      ends =
        {
          from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted };
          to_end =
            { FC.target = FC.Mod_keeper "watcher"; port = FC.In_keeper_inbox };
        };
      envelope =
        task_submitted
          ~event_id:(Printf.sprintf "ev-%d" n)
          ~task_id:(Printf.sprintf "task-%d" n);
      receiver = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry };
      outcome = Patchbay_passage.Delivered { row_id = None };
      patch_revision = None;
      origin_turn_ref = None;
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:yesterday ~patch_id:"p" ~cable_id:"c" ~n:1
    ; line ~at:(yesterday +. 1.0) ~patch_id:"p" ~cable_id:"other" ~n:2
    ; line ~at:(yesterday +. 2.0) ~patch_id:"q" ~cable_id:"c" ~n:3
    ; line ~at:(yesterday +. 3.0) ~patch_id:"p" ~cable_id:"c" ~n:4
    ; line ~at:(now -. 2.0) ~patch_id:"p" ~cable_id:"c" ~n:5
    ; line ~at:(now -. 1.0) ~patch_id:"p" ~cable_id:"c" ~n:6
    ];
  let read ~limit =
    match
      Masc.Patchbay_passage_store.cable_lines ~masc_root ~now ~patch_id:"p"
        ~cable_id:"c" ~limit
    with
    | Ok lines -> lines
    | Error detail -> Alcotest.failf "cable_lines: %s" detail
  in
  let events (lines : Masc.Patchbay_passage_store.cable_lines) =
    List.map
      (fun (line : Patchbay_passage.t) -> line.envelope.event_id)
      lines.newest
  in
  let three = read ~limit:3 in
  Alcotest.(check (list string))
    "newest first, into the day before" [ "ev-6"; "ev-5"; "ev-4" ]
    (events three);
  Alcotest.(check int) "total counts every line of the cable" 4 three.total;
  Alcotest.(check (list string))
    "every line of the cable when the limit is larger"
    [ "ev-6"; "ev-5"; "ev-4"; "ev-1" ]
    (events (read ~limit:10));
  let module Store = Masc.Patchbay_passage_store in
  let duplicate = line ~at:(now -. 1.) ~patch_id:"p" ~cable_id:"c" ~n:6 in
  let page ?cursor ?since ?until ?(accept = Fun.const true) ?(patch_id = "p") limit =
    Store.page_at ~masc_root ~now ~patch_id ~cable_id:"c" ~ends:duplicate.ends
      ~limit ~cursor ~since ~until ~accept
  in
  let result = function Ok p -> p | Error msg -> Alcotest.fail msg in
  let append () = result (Store.append ~masc_root duplicate) in
  append ();
  let first = result (page 1) in
  let cursor = Option.get first.next_cursor in
  append ();
  let second = result (page ~cursor 2) in
  Alcotest.(check (list string)) "identical lines stay distinct through a concurrent append"
    ["ev-6"; "ev-5"] (events second.lines);
  Alcotest.(check bool) "a pinned page does not follow the new head" true
    (second.current_cursor = Some cursor && cursor <> Option.get first.current_cursor);
  let previous_day = result (page ~cursor:(Option.get second.next_cursor) 2) in
  Alcotest.(check (list string)) "continue across files" ["ev-4"; "ev-1"] (events previous_day.lines);
  Alcotest.(check (option string)) "no empty last page" None previous_day.next_cursor;
  let filtered = result (page ~since:yesterday ~until:(now -. 1.)
      ~accept:(fun item -> item.envelope.event_id <> "ev-5") 1) in
  Alcotest.(check (list string)) "filter before the limit, upper bound excluded"
    ["ev-4"] (events filtered.lines);
  Alcotest.(check int) "unfiltered size of this wiring" 6 filtered.lines.total;
  Alcotest.(check bool) "different wiring or missing anchor cannot jump to a new row" true
    (Result.is_error (page ~cursor ~patch_id:"q" 1)
     && Result.is_error (page ~cursor:(cursor ^ "changed") 1))

(* Reusing a cable id with different jacks keeps each wiring's passage lines
   and waiting count separate: [cable_lines_at] and [waiting_at] match both
   ends, as [tally_of] and [waiting_of] do on the rack. *)
let test_reused_cable_id_keeps_passage_lines_apart_by_ends () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let old_ends : Patchbay_signal.cable_ends =
    {
      from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted };
      to_end = { FC.target = FC.Mod_keeper "alpha"; port = FC.In_keeper_inbox };
    }
  in
  let new_ends : Patchbay_signal.cable_ends =
    {
      from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_created };
      to_end = { FC.target = FC.Mod_keeper "beta"; port = FC.In_keeper_inbox };
    }
  in
  let line ~at ~ends ~keeper ~event_id : Patchbay_passage.t =
    {
      at;
      patch_id = "p";
      cable_id = "cable-1";
      ends;
      envelope = task_submitted ~event_id ~task_id:("task-" ^ event_id);
      receiver = Patchbay_passage.Keeper { name = keeper; wake = FC.Wake_carry };
      outcome = Patchbay_passage.Delivered { row_id = Some event_id };
      patch_revision = None;
      origin_turn_ref = None;
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:(now -. 3.0) ~ends:old_ends ~keeper:"alpha" ~event_id:"ev-old-1"
    ; line ~at:(now -. 2.0) ~ends:old_ends ~keeper:"alpha" ~event_id:"ev-old-2"
    ; line ~at:(now -. 1.0) ~ends:new_ends ~keeper:"beta" ~event_id:"ev-new-1"
    ];
  let read_at ends =
    match
      Masc.Patchbay_passage_store.cable_lines_at ~masc_root ~now ~patch_id:"p"
        ~cable_id:"cable-1" ~ends ~limit:10
    with
    | Ok lines -> lines
    | Error detail -> Alcotest.failf "cable_lines_at: %s" detail
  in
  let events (lines : Masc.Patchbay_passage_store.cable_lines) =
    List.map
      (fun (line : Patchbay_passage.t) -> line.envelope.event_id)
      lines.newest
  in
  let for_new = read_at new_ends in
  Alcotest.(check (list string))
    "new ends see only lines written for those ends" [ "ev-new-1" ]
    (events for_new);
  Alcotest.(check int) "new ends total excludes old wiring" 1 for_new.total;
  let for_old = read_at old_ends in
  Alcotest.(check (list string))
    "old ends keep their own lines newest first" [ "ev-old-2"; "ev-old-1" ]
    (events for_old);
  Alcotest.(check int) "old ends total counts only old wiring" 2 for_old.total;
  match
    Masc.Patchbay_passage_store.waiting ~masc_root
      ~pending:
        [
          {
            Patchbay_passage.keeper = "alpha";
            event_id = "ev-old-1";
            arrived_at = now -. 3.0;
            turn_started_at = None;
          };
        ]
  with
  | Error detail -> Alcotest.failf "waiting: %s" detail
  | Ok waitings ->
      Alcotest.(check bool)
        "old wiring's queued row does not count under new ends" true
        (Option.is_none
           (Patchbay_passage.waiting_at waitings ~patch_id:"p"
              ~cable_id:"cable-1" ~ends:new_ends));
      (match
         Patchbay_passage.waiting_at waitings ~patch_id:"p" ~cable_id:"cable-1"
           ~ends:old_ends
       with
      | Some (held : Patchbay_passage.waiting) ->
          Alcotest.(check int) "old ends still count their waiting row" 1
            held.rows
      | None -> Alcotest.fail "expected waiting row under old ends")

(* The half hours a cable delivered in are those of the last day. A line that
   came before them, one that delivered nothing, and one an earlier wiring
   wrote under the same id are in none of them. *)
let test_a_cables_half_hours_are_those_of_the_last_day () =
  with_workspace @@ fun ~base_path:_ ~config_root:_ ~config ->
  let masc_root = Workspace.masc_dir config in
  let now = Unix.gettimeofday () in
  let ago slots = now -. float_of_int (slots * Half_hour_slots.seconds) in
  let cable port : Patchbay_signal.cable =
    {
      id = "c";
      from_jack = { FC.owner = FC.Mod_tasks; port };
      to_jack =
        { FC.target = FC.Mod_keeper "watcher"; port = FC.In_keeper_inbox };
      to_members = Patchbay_signal.Every_member;
      wake = FC.Wake_carry;
      filter = Patchbay_signal.Filter_any;
      exclude_actor = false;
      gate = None;
    }
  in
  let submitted = cable FC.Out_task_submitted in
  let created = cable FC.Out_task_created in
  let delivered = Patchbay_passage.Delivered { row_id = None } in
  let line ~at ~cable ~n outcome : Patchbay_passage.t =
    {
      at;
      patch_id = "p";
      cable_id = "c";
      ends = Patchbay_signal.ends_of_cable cable;
      envelope =
        task_submitted
          ~event_id:(Printf.sprintf "ev-%d" n)
          ~task_id:(Printf.sprintf "task-%d" n);
      receiver = Patchbay_passage.Keeper { name = "watcher"; wake = FC.Wake_carry };
      outcome;
      patch_revision = None;
      origin_turn_ref = None;
    }
  in
  List.iter
    (fun line ->
      match Masc.Patchbay_passage_store.append ~masc_root line with
      | Ok () -> ()
      | Error detail -> Alcotest.failf "append: %s" detail)
    [ line ~at:(ago 48) ~cable:submitted ~n:1 delivered
    ; line ~at:(ago 47) ~cable:submitted ~n:2 delivered
    ; line ~at:(ago 1) ~cable:submitted ~n:3 delivered
    ; line ~at:(ago 1) ~cable:submitted ~n:4 delivered
    ; line ~at:(ago 1) ~cable:created ~n:5 delivered
    ; line ~at:now ~cable:submitted ~n:6 delivered
    ; line ~at:now ~cable:submitted ~n:7
        (Patchbay_passage.Already_held { row_id = "row" })
    ; line ~at:now ~cable:submitted ~n:8
        (Patchbay_passage.Not_delivered Patchbay_passage.Keeper_absent)
    ];
  let next_half_hour =
    Patchbay_passage.count_slot Patchbay_passage.no_slot_counts
      (line ~at:(ago (-1)) ~cable:submitted ~n:9 delivered)
  in
  Alcotest.(check int) "a half hour after this one is not of the last day" 0
    (List.length
       (Patchbay_passage.delivery_slots
          (Patchbay_passage.slots_of_day next_half_hour ~now)
          ~patch_id:"p" submitted));
  match Masc.Patchbay_passage_store.read ~masc_root ~now with
  | Error detail -> Alcotest.failf "read: %s" detail
  | Ok reading ->
      Alcotest.(check (list (pair int int)))
        "each half hour with a delivery, oldest first"
        [ (Half_hour_slots.start_of (ago 47), 1)
        ; (Half_hour_slots.start_of (ago 1), 2)
        ; (Half_hour_slots.start_of now, 1)
        ]
        (List.map
           (fun (slot : Patchbay_passage.delivery_slot) ->
             (slot.slot_starts_at, slot.slot_delivered))
           (Patchbay_passage.delivery_slots reading.slots ~patch_id:"p"
              submitted))

(* Two Keepers whose turn ends wake each other. The file is written into the
   patches folder, so no save looked at it. Query.patchbay names the round on
   the patch: each cable with the Keeper whose turn its delivery opens. *)
let test_a_stored_loop_is_named_on_its_patch () =
  with_workspace @@ fun ~base_path:_ ~config_root ~config ->
  let now_cable ~id ~from ~to_ =
    Printf.sprintf
      "[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
       when = \"any\"\nexclude_actor = false\n"
      id from to_
  in
  write_raw
    (Filename.concat (Filename.concat config_root "patches") "round.toml")
    ("[patch]\nname = \"round\"\ndescription = \"\"\nenabled = true\n\
      operator_authority = false\n\n"
    ^ String.concat "\n"
        [ now_cable ~id:"c-ab" ~from:"keeper:alpha.out.turn_closed"
            ~to_:"keeper:beta.in.inbox"
        ; now_cable ~id:"c-ba" ~from:"keeper:beta.out.turn_closed"
            ~to_:"keeper:alpha.in.inbox"
        ]);
  let response =
    Masc_test_graphql.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false
      ~query:
        {|{ patchbay { patches {
              id selfRunningLoop { patchId cableId keeperName } } } }|}
      ()
  in
  (match response.status with
  | `OK -> ()
  | `Bad_request -> Alcotest.failf "Query.patchbay was refused: %s" response.body);
  let open Yojson.Safe.Util in
  let patches =
    match Yojson.Safe.from_string response.body |> member "data" with
    | `Assoc _ as data -> to_list (member "patches" (member "patchbay" data))
    | _ -> Alcotest.failf "Query.patchbay answered no data: %s" response.body
  in
  match patches with
  | [ patch ] ->
      Alcotest.(check string) "the patch" "round" (to_string (member "id" patch));
      Alcotest.(check (list (triple string string string)))
        "both cables of the round, each with the Keeper it wakes"
        [ ("round", "c-ab", "beta"); ("round", "c-ba", "alpha") ]
        (List.sort compare
           (List.map
              (fun step ->
                ( to_string (member "patchId" step)
                , to_string (member "cableId" step)
                , to_string (member "keeperName" step) ))
              (to_list (member "selfRunningLoop" patch))))
  | patches -> Alcotest.failf "expected one patch, got %d" (List.length patches)

let suites =
  [ ( "observers"
    , [ Alcotest.test_case "a pass that fires announces the patchbay" `Quick
            test_a_pass_that_fires_announces_the_patchbay
      ] )
  ; ( "passage record"
    , [ Alcotest.test_case "a delivery is a line of the passage record"
            `Quick test_a_delivery_is_a_line_of_the_passage_record
      ; Alcotest.test_case "a coalesced wake keeps each revision read before a concurrent edit"
            `Quick test_coalesced_wake_keeps_each_planned_revision
      ; Alcotest.test_case "a cable's newest lines come first" `Quick
            test_a_cables_newest_lines_come_first
      ; Alcotest.test_case
            "a reused cable id keeps passage lines and waiting apart by ends"
            `Quick test_reused_cable_id_keeps_passage_lines_apart_by_ends
      ; Alcotest.test_case
            "a cable's half hours are those of the last day" `Quick
            test_a_cables_half_hours_are_those_of_the_last_day
      ; Alcotest.test_case "a cable names the running turn that took its row"
            `Quick test_a_cable_names_the_running_turn_that_took_its_row
      ; Alcotest.test_case "an unread declaration is not an empty group"
            `Quick test_an_unread_declaration_is_not_an_empty_group
      ] )
  ; ( "self-running loops"
    , [ Alcotest.test_case "a stored loop is named on its patch" `Quick
            test_a_stored_loop_is_named_on_its_patch
      ] )
  ]
