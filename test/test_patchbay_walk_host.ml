(** The walk a patch cable starts ([Masc.Patchbay_walk_host]), with stand-ins
    for the model runs. The run that decides a walk's end from them is the
    server's ([Masc.Keeper_patch_walk_run]). *)

module Host = Masc.Patchbay_walk_host
module Memory = Masc.Keeper_patch_walk_memory
module Memory_types = Masc.Keeper_memory_os_types
module Run = Masc.Keeper_patch_walk_run
module Verdict = Masc.Keeper_patch_walk_verdict
module Tools = Masc.Keeper_patch_walk_tools
module Workspace = Masc.Workspace
module FC = Patchbay_first_class
module K = Patch_walk_key
module Laws = Patch_walk_laws
module R = Patch_walk_receipt_record
module Rc = Patch_walk_receipt
module S = Patchbay_signal

let with_workspace f =
  let base_path = Filename.temp_dir "test_patchbay_walk_host_" "" in
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  Fun.protect
    ~finally:(fun () ->
      Time_compat.clear_clock ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      List.iter
        (Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None)
        [ "lead"; "watcher"; "planner"; "alpha" ];
      f ~base_path ~config)

let create_task config title =
  match Workspace.add_task_with_result config ~title ~priority:2 ~description:"" with
  | Ok created -> created.Workspace.task_id
  | Error error -> Alcotest.fail (Workspace.add_task_error_to_string error)

(* Two walks of one host, a Gate that is always open, and [cables]. The
   second walk reads its host's memory when [second_memory] says so. With
   [checker], the first walk names a third as its reviewer: that one is
   hosted by another Keeper, reads its host's memory, and is told [checker]. *)
let patch_text ?(second = "Read the answer.") ?(second_memory = "none") ?checker
    cables =
  let cable (id, from, to_, wake) =
    Printf.sprintf
      "[[cables]]\nid = %S\nfrom = %S\nto = %S\nwake = %S\nwhen = \"any\"\n\
       exclude_actor = false\n\n"
      id from to_ wake
  in
  "[patch]\nname = \"Walks\"\ndescription = \"\"\nenabled = true\n\
   operator_authority = true\n\n\
   [[utilities]]\nid = \"door\"\nkind = \"gate\"\ngate = \"true\"\n\n\
   [[walks]]\nid = \"lookup\"\nkeeper = \"lead\"\ntools = [\"masc_web_search\"]\n"
  ^ (match checker with
     | None -> ""
     | Some (_ : string) -> "review = \"checker\"\n")
  ^ "instructions = \"Answer.\"\n\n\
     [[walks]]\nid = \"second\"\nkeeper = \"lead\"\ntools = []\n"
  ^ Printf.sprintf "memory = %S\ninstructions = %S\n\n" second_memory second
  ^ (match checker with
     | None -> ""
     | Some instructions ->
         Printf.sprintf
           "[[walks]]\nid = \"checker\"\nkeeper = \"watcher\"\ntools = []\n\
            memory = \"digest\"\ninstructions = %S\n\n"
           instructions)
  ^ String.concat "" (List.map cable cables)

let patch_id = "walks"

let read_patch text =
  match Patchbay_toml.parse_toml ~id:patch_id text with
  | Ok patch -> patch
  | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)

let save_patch ~base_path text =
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
  let dir = Patchbay_toml.patches_dir ~config_root in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_bin
    (Filename.concat dir (patch_id ^ ".toml"))
    (fun out -> output_string out text)

let walk_named (patch : Patchbay_toml.patch_doc) name =
  match
    List.find_opt
      (fun (walk : Patchbay_walks.walk) ->
        String.equal (FC.slug_to_string walk.id) name)
      patch.walks
  with
  | Some walk -> walk
  | None -> Alcotest.failf "the patch declares no walk %s" name

let task_event ~event_id ~task_id : S.trigger_envelope =
  { event_id
  ; source = FC.Mod_tasks
  ; subject_key = task_id
  ; fact = S.Task_submitted
  ; refs = [ { FC.kind = FC.Task_ref; id = task_id; revision_digest = "rev-1" } ]
  ; actor = None
  }

(* No walk here reads its host's memory unless its test gives one. *)
let no_memory ~keeper:(_ : string) =
  Alcotest.fail "a walk that keeps no memory reads none"

(* How the model runs of one walk go: the walk's own, and its reviewer's
   when the walk names one and answered. *)
type model_runs =
  | Answers of string  (** No reviewer is asked. *)
  | No_answer
  | Passed of string  (** The walk answers, and its reviewer passes that. *)
  | Blocked of string
      (** The walk answers, and its reviewer blocks that for this reason. *)

let answers text ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
  Ok (Masc.Keeper_patch_walk_ending.Walk_text text)
let no_answer ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
  Ok Masc.Keeper_patch_walk_ending.(Walk_cut Unfinished)

(* A reviewer's model run that sends [input] to the verdict tool it was
   given, once. *)
let judges input ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
  match
    List.find_opt
      (fun (tool : Agent_core.Tool.t) ->
        String.equal tool.Agent_core.Tool.schema.name Verdict.name)
      tools
  with
  | None -> Alcotest.fail "the reviewer was not given the verdict tool"
  | Some tool ->
      ignore (Agent_core.Tool.execute tool input : Agent_core.Types.tool_result);
      Ok Masc.Keeper_patch_walk_ending.Turn_ended

let no_review ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ =
  Alcotest.fail "no reviewer is asked"

(* The server's run with [runs] for its model runs. It keeps the texts it
   was given, the memory it was given with each in [recalled], and the
   reviewer in [reviewers]. *)
let ground ?(calls = []) ?(memory = no_memory) ?(recalled = ref [])
    ?(reviewers = ref []) ~base_path ~given runs () =
  let pool = Run.For_testing.pool ~max_concurrent:1 in
  let host () =
    Run.For_testing.host ~name:"lead" ~runtime_id:"fixture.runtime" ~persona:""
      ~keeper_always_allow:false
  in
  let drive, review_drive =
    match runs with
    | Answers text -> (answers text, no_review)
    | No_answer -> (no_answer, no_review)
    | Passed text -> (answers text, judges (`Assoc [ ("verdict", `String "pass") ]))
    | Blocked reason ->
        ( answers "a draft"
        , judges
            (`Assoc [ ("verdict", `String "block"); ("reason", `String reason) ]) )
  in
  Ok
    { Host.fork = (fun work -> work ())
    ; memory
    ; run =
        (fun ~patch_id ~run_id:_ walk ~memory ~reviewer ~event ~record_tool_call ->
          given := event :: !given;
          recalled := memory :: !recalled;
          reviewers := reviewer :: !reviewers;
          List.iter record_tool_call calls;
          Run.For_testing.run ~drive ~review_drive ?memory ?reviewer ~pool
            ~base_path ~config_dir:None ~patch_id ~host walk ~event
            ~record_tool_call)
    ; review_connector_answer =
        (fun ~patch_id ~reviewer ~event ~draft ~record_tool_call ->
          given := event :: !given;
          reviewers := Some reviewer :: !reviewers;
          List.iter record_tool_call calls;
          Run.For_testing.review_connector_answer ~review_drive ~reviewer
            ~reviewer_host:host ~pool ~base_path ~config_dir:None ~patch_id
            ~event ~draft ~record_tool_call)
    }

(* The server's run when a walk or a review raises, with [first] done just
   before. *)
let raising ?memory ~base_path first () =
  let raise_gone () =
    first ();
    failwith "the lane is gone"
  in
  Result.map
    (fun (ground : Host.ground) ->
      { ground with
        Host.run =
          (fun ~patch_id:_ ~run_id:_ _ ~memory:_ ~reviewer:_ ~event:_ ~record_tool_call:_ ->
            raise_gone ())
      ; review_connector_answer =
          (fun ~patch_id:_ ~reviewer:_ ~event:_ ~draft:_ ~record_tool_call:_ ->
            raise_gone ())
      })
    (ground ?memory ~base_path ~given:(ref []) No_answer ())

(* [f] with the server's run when the server stops during a walk and the
   walk raises an exception of its own. *)
let while_stopping ~base_path f =
  match
    Eio.Cancel.sub (fun cancel ->
        f (raising ~base_path (fun () -> Eio.Cancel.cancel cancel Exit)))
  with
  | () -> ()
  | exception Eio.Cancel.Cancelled _ -> ()

let dispatch ?(reviewer = Patchbay_walks.Not_reviewed) ~ground ~config ~exits
    ~walk envelope =
  Host.dispatch_run ~ground ~config ~exits ~headline:"The Task was submitted."
    ~patch_id ~walk ~reviewer envelope

let receipt ~config ~(walk : Patchbay_walks.walk) ~event_id =
  let key =
    match
      K.of_strings ~patch_id ~walk_id:(FC.slug_to_string walk.id) ~event_id
    with
    | Ok key -> key
    | Error detail -> Alcotest.fail detail
  in
  match Rc.read ~masc_dir:(Workspace.masc_dir config) key with
  | Ok (Some receipt) -> receipt
  | Ok None -> Alcotest.failf "no receipt for %s" event_id
  | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error)

let statuses (receipt : R.t) =
  let named recipients =
    List.map
      (fun { R.recipient; status } ->
        (recipient, Patch_walk_names.recipient_status_name status))
      recipients
  in
  match receipt.stage with
  | R.Claimed _ -> ("claimed", [])
  | R.Settled { recipients; settlement = _ } -> ("settled", named recipients)
  | R.Emitted { recipients; settlement = _; emitted_at = _ } ->
      ("emitted", named recipients)

let check_statuses label expected receipt =
  Alcotest.(check (pair string (list (pair string string))))
    label expected (statuses receipt)

let contains ~part text =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.equal (String.sub text i n) part || at (i + 1)) in
  at 0

let delivered_row = function
  | Patchbay_passage.Delivered { row_id = Some row_id } -> row_id
  | Patchbay_passage.Delivered { row_id = None }
  | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the event did not start the walk"

(* One row as its Keeper gets it: when it wakes, and the text told with it. *)
let rows ~base_path keeper_name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
  | Error detail -> Alcotest.fail detail
  | Ok queue ->
      List.filter_map
        (fun (stimulus : Keeper_event_queue.stimulus) ->
          Option.map
            (fun (event : Keeper_event_queue.patchbay_event) ->
              ( Keeper_event_queue.urgency_to_string stimulus.urgency
              , Option.bind event.pe_outcome Keeper_event_queue.work_outcome_text ))
            (Keeper_event_queue.patchbay_event stimulus))
        (Keeper_event_queue.to_list queue)

let told outcome = Option.bind outcome Keeper_event_queue.work_outcome_text

let check_rows ~base_path label expected keeper_name =
  Alcotest.(check (list (pair string (option string))))
    label expected (rows ~base_path keeper_name)

let a_search : Tools.call =
  { tool = Laws.Web_search
  ; input = `Assoc [ ("query", `String "importer") ]
  ; decision = Tools.Run (Tools.Gate_allowed Masc.Keeper_gate.Keeper_always_allow)
  ; result =
      Tool_result.make_ok ~tool_name:"web_search"
        ~start_time:(Tool_timing.start ()) ~data:(`String "found") ()
  ; sources = [ "search.example.com"; "docs.example.com" ]
  }

let test_a_walk_keeps_only_the_verdict_reason () =
  with_workspace @@ fun ~base_path ~config ->
  let module Input = Patchbay_task_input in
  let text =
    patch_text
      [ "ask", "domain:verifier.out.verdict_rejected", "walk:lookup.in.run", "now" ]
  in
  save_patch ~base_path text;
  let walk = walk_named (read_patch text) "lookup" in
  let task_id = create_task config "Check the report" in
  let event_id = "vrf-original" and producer = "planner" and judge = "judge-9" in
  let reason = "The last page has no date." in
  let private_read = "private evidence path" in
  let details =
    `Assoc
      [ "task_id", `String task_id; "verification_id", `String event_id
      ; "producer", `String producer; "authority_kind", `String "system_llm_agent"
      ; "authority_actor", `String judge; "verdict", `String "rejected"
      ; "reason", `String reason; "evidence_reads", `Assoc [ "path", `String private_read ] ]
  in
  let input : Input.intent =
    { event_id; observed_at = 1.; task_id; work = Rejected producer
    ; actor = Some judge; owner = Some producer; goal_ids = Known []
    ; revision_digest = event_id; submission_verification_id = None
    ; verification_history = None
    ; canonical_details = Some (Yojson.Safe.to_string details)
    ; causes = []; turn_ref = None }
  in
  let _, row = Input.record ~sequence:1 input Input.empty in
  let rejection = Input.rejection row |> Result.get_ok in
  let event =
    Patchbay_producer.of_task_work ~event_id ~task_id ~work:input.work
      ~submission_verification_id:input.submission_verification_id
      ~goals:(Patchbay_producer.Goals_linked []) ~revision_digest:event_id ~actor:input.actor
    |> Patchbay_producer.envelope
  in
  let given = ref [] in
  let ground = ground ~base_path ~given (Answers "date missing") in
  let exits = Masc.Patchbay_routing.walk_exits ~config in
  ignore (delivered_row (Host.dispatch_run ~ground ~config ~exits ~headline:"Review"
            ?rejection ~patch_id ~walk ~reviewer:Patchbay_walks.Not_reviewed event));
  let stored = (receipt ~config ~walk ~event_id).claim.input.text in
  Alcotest.(check (list string)) "the walk used its recorded input once" [ stored ] !given;
  Alcotest.(check bool) "the decision explains why" true (contains ~part:reason stored);
  Alcotest.(check bool) "the evaluator's reads stay out" false (contains ~part:private_read stored)

(* The whole way of one event: the Task's text goes in, the answer is stored
   and told to each Keeper its cables reach. Two cables into one Keeper leave
   one row, at the more urgent time. A cable through a Gate counts for the
   Keeper behind the Gate. The same event again starts nothing. *)
let test_one_event_runs_one_walk () =
  with_workspace @@ fun ~base_path ~config ->
  let text =
    patch_text
      [ ("ask", "domain:tasks.out.task_submitted", "walk:lookup.in.run", "now")
      ; ("later", "walk:lookup.out.answered", "keeper:watcher.in.inbox", "carry")
      ; ("tell", "walk:lookup.out.answered", "keeper:watcher.in.inbox", "now")
      ; ("enter", "walk:lookup.out.answered", "utility:door.in.trigger", "now")
      ; ("leave", "utility:door.out.fire", "keeper:planner.in.inbox", "now")
      ; ("sorry", "walk:lookup.out.failed", "keeper:alpha.in.inbox", "now")
      ]
  in
  save_patch ~base_path text;
  let patch = read_patch text in
  let walk = walk_named patch "lookup" in
  let exits = Masc.Patchbay_routing.walk_exits ~config in
  let task_id = create_task config "Ship the importer" in
  let envelope = task_event ~event_id:"ev-1" ~task_id in
  let given = ref [] in
  let read = ref [] in
  let ground_second = ground ~base_path ~given:read No_answer in
  let ground = ground ~calls:[ a_search ] ~base_path ~given (Answers "ship it") in
  let row_id = delivered_row (dispatch ~ground ~config ~exits ~walk envelope) in
  (match !given with
  | [ event ] ->
      Alcotest.(check bool)
        "the walk reads the Task" true
        (contains ~part:"Ship the importer" event)
  | [] | _ :: _ :: _ -> Alcotest.fail "one walk ran");
  let ended = receipt ~config ~walk ~event_id:"ev-1" in
  Alcotest.(check string) "the line names the receipt" row_id
    (K.receipt_id ended.key);
  check_statuses "every cable took the answer"
    ("emitted", [ ("later", "accepted"); ("tell", "accepted"); ("enter", "accepted") ])
    ended;
  check_rows ~base_path "two cables leave one row" [ ("immediate", Some "ship it") ]
    "watcher";
  check_rows ~base_path "the Gate let it through" [ ("immediate", Some "ship it") ]
    "planner";
  check_rows ~base_path "no failure rang" [] "alpha";
  (match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:"watcher" with
  | Error detail -> Alcotest.fail detail
  | Ok queue ->
      List.iter
        (fun (stimulus : Keeper_event_queue.stimulus) ->
          match Keeper_event_queue.patchbay_event stimulus with
          | Some { pe_outcome = Some (Keeper_event_queue.Walk_answer { writers; text = _ }); _ } ->
              Alcotest.(check bool)
                "the answer says whose text it was written from" true
                (writers
                = Outside_text_laws.
                    [ Unknown_writer
                    ; Web_domain "docs.example.com"
                    ; Web_domain "search.example.com"
                    ])
          | Some _ | None -> Alcotest.fail "the row carries the walk's answer")
        (Keeper_event_queue.to_list queue));
  (match
     Fs_compat.load_file
       (List.fold_left Filename.concat
          (Workspace.masc_dir config)
          [ "patchbay"; "walk-answers"; K.hex ended.key; "calls.jsonl" ])
     |> String.split_on_char '\n'
     |> List.filter (fun line -> not (String.equal line ""))
     |> List.map Yojson.Safe.from_string
   with
  | [ `Assoc fields ] ->
      Alcotest.(check (option string))
        "the search is on the walk's own record" (Some {|{"query":"importer"}|})
        (Option.map Yojson.Safe.to_string (List.assoc_opt "input" fields))
  | _ -> Alcotest.fail "one call was recorded");
  (match dispatch ~ground ~config ~exits ~walk envelope with
  | Patchbay_passage.Already_held { row_id = held } ->
      Alcotest.(check string) "the same receipt" row_id held
  | Patchbay_passage.Delivered _ | Patchbay_passage.Refused _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "the same event started something");
  Alcotest.(check int) "no second walk" 1 (List.length !given);
  Alcotest.(check int) "no second row" 1 (List.length (rows ~base_path "watcher"));
  (* The end points at the stored answer, and the next walk is given it. *)
  let answer_ref =
    match ended.stage with
    | R.Emitted { settlement = { result = R.Answered answer_ref; _ }; _ } ->
        answer_ref
    | R.Claimed _ | R.Settled _ | R.Emitted _ -> Alcotest.fail "not answered"
  in
  let second = walk_named patch "second" in
  let (_ : string) =
    delivered_row
      (dispatch ~ground:ground_second ~config ~exits ~walk:second
         { envelope with
           event_id = K.output_event_id ended.key
         ; source = FC.Mod_walk walk.id
         ; fact = S.Walk_ended S.Walk_answered
         ; refs =
             [ { FC.kind = FC.Walk_result_ref
               ; id = K.receipt_id ended.key
               ; revision_digest = answer_ref.digest
               }
             ]
         })
  in
  Alcotest.(check (list bool))
    "the second walk reads the first one's answer" [ true ]
    (List.map (contains ~part:"ship it") !read);
  check_statuses "a failure with no cable closes"
    ("emitted", [])
    (receipt ~config ~walk:second ~event_id:(K.output_event_id ended.key));
  match
    dispatch
      ~ground:(fun () -> Alcotest.fail "an event with no pointer asks for no walk")
      ~config ~exits ~walk
      { envelope with event_id = "ev-2"; refs = [] }
  with
  | Patchbay_passage.Not_delivered Patchbay_passage.No_pointer -> ()
  | Patchbay_passage.Not_delivered _ | Patchbay_passage.Delivered _
  | Patchbay_passage.Already_held _ | Patchbay_passage.Refused _ ->
      Alcotest.fail "an event that points at nothing is not delivered"

(* No receipt is left by a stopped server here: nothing asks for a run. *)
let nothing_left () = Alcotest.fail "no receipt waits to be taken up"

(* A walk that ends while the patches cannot be read keeps its result for the
   next tick. A cable that could not deliver waits and is sent again alone,
   with the same event. Once the patch is edited a waiting cable gets
   nothing. *)
let test_only_waiting_cables_are_sent_again () =
  with_workspace @@ fun ~base_path ~config ->
  let cable id to_ = (id, "walk:lookup.out.answered", to_, "now") in
  let first =
    read_patch
      (patch_text
         [ cable "a" "keeper:watcher.in.inbox"
         ; cable "b" "keeper:planner.in.inbox"
         ; cable "c" "keeper:alpha.in.inbox"
         ])
  in
  let without_c =
    read_patch
      (patch_text
         [ cable "a" "keeper:watcher.in.inbox"
         ; cable "b" "keeper:planner.in.inbox"
         ])
  in
  let wired = ref (Error "a patch file is not read") in
  let sent = ref [] in
  let answer = ref (fun (_ : string) -> Laws.Send_retry_later) in
  let send ~cable_ids ~happened_at:_ ~outcome (envelope : S.trigger_envelope) =
    sent := (cable_ids, told outcome, envelope.event_id) :: !sent;
    Ok (List.map (fun cable_id -> (cable_id, !answer cable_id)) cable_ids)
  in
  let exits ~patch_id:_ =
    Result.map (fun patch -> { Host.patch = Some patch; send; settled = ignore }) !wired
  in
  let walk = walk_named first "lookup" in
  let task_id = create_task config "Ship the importer" in
  let given = ref [] in
  let ground = ground ~base_path ~given (Answers "ship it") in
  (answer :=
     function
     | "a" -> Laws.Send_accepted
     | _ -> Laws.Send_retry_later);
  let (_ : string) =
    delivered_row
      (dispatch ~ground ~config ~exits ~walk
         (task_event ~event_id:"ev-1" ~task_id))
  in
  check_statuses "the cables are not known yet" ("claimed", [])
    (receipt ~config ~walk ~event_id:"ev-1");
  wired := Ok first;
  Host.publish_owed ~ground:nothing_left ~config ~exits;
  Alcotest.(check int) "the walk ran once" 1 (List.length !given);
  check_statuses "two cables wait"
    ("settled", [ ("a", "accepted"); ("b", "pending"); ("c", "pending") ])
    (receipt ~config ~walk ~event_id:"ev-1");
  (answer :=
     function
     | "b" -> Laws.Send_accepted
     | _ -> Laws.Send_retry_later);
  Host.publish_owed ~ground:nothing_left ~config ~exits;
  check_statuses "one more cable got it"
    ("settled", [ ("a", "accepted"); ("b", "accepted"); ("c", "pending") ])
    (receipt ~config ~walk ~event_id:"ev-1");
  wired := Ok without_c;
  answer := Fun.const Laws.Send_accepted;
  Host.publish_owed ~ground:nothing_left ~config ~exits;
  let ended = receipt ~config ~walk ~event_id:"ev-1" in
  check_statuses "an edited patch ends the waiting cable"
    ( "emitted"
    , [ ("a", "accepted"); ("b", "accepted"); ("c", "undeliverable") ] )
    ended;
  let event_id = K.output_event_id ended.key in
  Alcotest.(check (list (triple (list string) (option string) string)))
    "only waiting cables are sent again, with the same event"
    [ ([ "a"; "b"; "c" ], Some "ship it", event_id)
    ; ([ "b"; "c" ], Some "ship it", event_id)
    ]
    (List.rev !sent);
  Host.publish_owed ~ground:nothing_left ~config ~exits;
  Alcotest.(check int) "a closed receipt sends nothing" 2 (List.length !sent)

(* A patch is saved after the host reads it and before the waiting result
   goes out, and it leads the same cable to another Keeper. The result goes
   where the patch the host read leads it. The saved text has another length,
   so the patch cache takes the file for a new one even when its times have
   not moved. *)
let test_a_patch_saved_while_a_result_goes_out () =
  with_workspace @@ fun ~base_path ~config ->
  let told keeper =
    patch_text
      [ ( "tell"
        , "walk:lookup.out.answered"
        , Printf.sprintf "keeper:%s.in.inbox" keeper
        , "now" )
      ]
  in
  save_patch ~base_path (told "watcher");
  let walk = walk_named (read_patch (told "watcher")) "lookup" in
  let exits = Masc.Patchbay_routing.walk_exits ~config in
  let not_sent ~patch_id =
    Result.map
      (fun reading ->
        { reading with
          Host.send =
            (fun ~cable_ids:_ ~happened_at:_ ~outcome:_ _ ->
              Error "nothing is sent yet")
        })
      (exits ~patch_id)
  in
  let saved_after_the_reading ~patch_id =
    let reading = exits ~patch_id in
    save_patch ~base_path (told "alpha");
    reading
  in
  let task_id = create_task config "Ship the importer" in
  let (_ : string) =
    delivered_row
      (dispatch
         ~ground:(ground ~base_path ~given:(ref []) (Answers "ship it"))
         ~config ~exits:not_sent ~walk
         (task_event ~event_id:"ev-1" ~task_id))
  in
  check_statuses "the cable waits" ("settled", [ ("tell", "pending") ])
    (receipt ~config ~walk ~event_id:"ev-1");
  Host.publish_owed ~ground:nothing_left ~config ~exits:saved_after_the_reading;
  check_rows ~base_path "the Keeper wired since gets no past answer" []
    "alpha";
  check_rows ~base_path "the Keeper the result was for gets it"
    [ ("immediate", Some "ship it") ] "watcher";
  check_statuses "the cable took the answer"
    ("emitted", [ ("tell", "accepted") ])
    (receipt ~config ~walk ~event_id:"ev-1")

(* What a stopped server leaves: its claim names a process that is gone. *)
let left_by_a_stopped_server ~config (r : R.t) =
  let module I = Patch_walk_incarnation in
  let path =
    R.path_of_hex ~masc_dir:(Workspace.masc_dir config) (K.hex r.key)
  in
  let gone =
    let zeros = String.make 32 '0' in
    if String.equal zeros (I.to_string (I.this_process ())) then
      String.make 32 '1'
    else zeros
  in
  let stage =
    `Assoc [ ("state", `String "claimed"); ("incarnation", `String gone) ]
  in
  match Yojson.Safe.from_string (Fs_compat.load_file path) with
  | `Assoc fields ->
      let fields =
        List.map
          (fun (name, value) ->
            if String.equal name "stage" then (name, stage) else (name, value))
          fields
      in
      Out_channel.with_open_bin path (fun out ->
          output_string out (Yojson.Safe.to_string (`Assoc fields)))
  | _ -> Alcotest.fail "a receipt is an object"

(* A server that takes a walk and stops before it runs. *)
let stopped ~memory () =
  Ok
    { Host.fork = (fun (_ : unit -> unit) -> ())
    ; memory
    ; run =
        (fun ~patch_id:_ ~run_id:_ _ ~memory:_ ~reviewer:_ ~event:_ ~record_tool_call:_ ->
          Alcotest.fail "a stopped server runs nothing")
    ; review_connector_answer =
        (fun ~patch_id:_ ~reviewer:_ ~event:_ ~draft:_ ~record_tool_call:_ ->
          Alcotest.fail "a stopped server reviews nothing")
    }

(* A start takes up the three walks a stopped server left: one whose answer
   was stored settles with it, one with no answer runs again with the text
   its receipt keeps, and one whose walk the patch now declares otherwise
   ends failed without a run. While the patches do not read, nothing is
   taken. Whoever waits for a walk is told of its end once its receipt says it,
   before a cable has the result. *)
let test_a_start_takes_up_left_walks () =
  with_workspace @@ fun ~base_path ~config ->
  let cables =
    [ ("tell", "walk:lookup.out.answered", "keeper:watcher.in.inbox", "now")
    ; ("second-sorry", "walk:second.out.failed", "keeper:alpha.in.inbox", "now")
    ]
  in
  let taken = read_patch (patch_text cables) in
  let now = read_patch (patch_text ~second:"Read it twice." cables) in
  let wired = ref (Ok taken) in
  let sent = ref [] in
  let send ~cable_ids ~happened_at:_ ~outcome _ =
    sent := (cable_ids, told outcome) :: !sent;
    Ok (List.map (fun cable_id -> (cable_id, Laws.Send_accepted)) cable_ids)
  in
  let ended = ref [] in
  let settled (key : K.t) =
    match Rc.read ~masc_dir:(Workspace.masc_dir config) key with
    | Ok (Some receipt) -> ended := (key.event_id, statuses receipt) :: !ended
    | Ok None -> Alcotest.failf "no receipt for %s" key.event_id
    | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error)
  in
  let exits ~patch_id:_ =
    Result.map (fun patch -> { Host.patch = Some patch; send; settled }) !wired
  in
  let lookup = walk_named taken "lookup" and second = walk_named taken "second" in
  let task_id = create_task config "Ship the importer" in
  let stopped = stopped ~memory:no_memory in
  let left =
    List.map
      (fun (walk, event_id) ->
        let (_ : string) =
          delivered_row
            (dispatch ~ground:stopped ~config ~exits ~walk
               (task_event ~event_id ~task_id))
        in
        let r = receipt ~config ~walk ~event_id in
        left_by_a_stopped_server ~config r;
        (walk, event_id))
      [ (lookup, "ev-stored"); (lookup, "ev-left"); (second, "ev-changed") ]
  in
  let stored = receipt ~config ~walk:lookup ~event_id:"ev-stored" in
  (match
     Patch_walk_answer_store.write
       ~masc_dir:(Workspace.masc_dir config)
       ~key:stored.key
       ~input_rev:(R.input_rev stored.claim.input)
       ~policy:stored.claim.policy ~body:"kept from before" ~sources:[]
       ~review:Patch_walk_answer_store.Unreviewed
   with
  | Ok (_ : Patch_walk_answer_store.answer_ref) -> ()
  | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error));
  let given = ref [] in
  let ground = ground ~base_path ~given (Answers "ship it") in
  wired := Error "a patch file is not read";
  Host.recover ~ground ~config ~exits;
  List.iter
    (fun (walk, event_id) ->
      check_statuses ("not taken while the patches do not read: " ^ event_id)
        ("claimed", []) (receipt ~config ~walk ~event_id))
    left;
  wired := Ok now;
  Host.publish_owed ~ground ~config ~exits;
  (match !given with
  | [ event ] ->
      Alcotest.(check bool)
        "the walk runs again with its text" true
        (contains ~part:"Ship the importer" event)
  | [] | _ :: _ :: _ -> Alcotest.fail "one walk ran again");
  check_statuses "the stored answer settles" ("emitted", [ ("tell", "accepted") ])
    (receipt ~config ~walk:lookup ~event_id:"ev-stored");
  check_statuses "the run answers" ("emitted", [ ("tell", "accepted") ])
    (receipt ~config ~walk:lookup ~event_id:"ev-left");
  check_statuses "a walk declared otherwise fails"
    ("emitted", [ ("second-sorry", "accepted") ])
    (receipt ~config ~walk:second ~event_id:"ev-changed");
  Alcotest.(check (list (pair (list string) (option string))))
    "each result went out once"
    [ ([ "second-sorry" ], None)
    ; ([ "tell" ], Some "kept from before")
    ; ([ "tell" ], Some "ship it")
    ]
    (List.sort compare !sent);
  let told_of_each_end label =
    Alcotest.(check (list (pair string (pair string (list (pair string string))))))
      label
      [ ("ev-changed", ("settled", [ ("second-sorry", "pending") ]))
      ; ("ev-left", ("settled", [ ("tell", "pending") ]))
      ; ("ev-stored", ("settled", [ ("tell", "pending") ]))
      ]
      (List.sort compare !ended)
  in
  told_of_each_end "each end is told once, before its cable has it";
  Host.recover ~ground ~config ~exits;
  Host.publish_owed ~ground ~config ~exits;
  Alcotest.(check int) "a second start runs nothing" 1 (List.length !given);
  Alcotest.(check int) "a second start sends nothing" 3 (List.length !sent);
  told_of_each_end "a second start tells nobody again"

let memory_fact claim : Memory_types.fact =
  Memory_types.observed ~claim ~category:Memory_types.Constraint ~now:100.0
    ~origin:{ kind = Memory_types.Authored; trace_id = "trace" }

let no_receipt ~config ~(walk : Patchbay_walks.walk) ~event_id =
  match
    K.of_strings ~patch_id ~walk_id:(FC.slug_to_string walk.id) ~event_id
  with
  | Error detail -> Alcotest.fail detail
  | Ok key -> (
      match Rc.read ~masc_dir:(Workspace.masc_dir config) key with
      | Ok None -> ()
      | Ok (Some (_ : R.t)) -> Alcotest.failf "a receipt for %s" event_id
      | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error))

(* A walk that reads its host's memory is given the memory as it stood when
   the walk was taken, and its receipt keeps which. While the memory does not
   read, an event starts no walk and a start takes none up. After a stop the
   walk runs again only with the memory it was taken with: a host that has
   learnt or forgotten something since ends the walk failed without a run. *)
let test_a_walk_reads_its_host_memory () =
  with_workspace @@ fun ~base_path ~config ->
  let patch =
    read_patch
      (patch_text ~second_memory:"digest"
         [ ("tell", "walk:second.out.answered", "keeper:lead.in.inbox", "now")
         ; ("sorry", "walk:second.out.failed", "keeper:alpha.in.inbox", "now")
         ])
  in
  let walk = walk_named patch "second" in
  let sent = ref [] in
  let send ~cable_ids ~happened_at:_ ~outcome _ =
    sent := (cable_ids, told outcome) :: !sent;
    Ok (List.map (fun cable_id -> (cable_id, Laws.Send_accepted)) cable_ids)
  in
  let exits ~patch_id:_ = Ok { Host.patch = Some patch; send; settled = ignore } in
  let task_id = create_task config "Ship the importer" in
  let friday = Memory.render ~facts:[ memory_fact "the launch is on Friday" ] in
  let monday = Memory.render ~facts:[ memory_fact "the launch is on Monday" ] in
  let now = ref (Error "the memory snapshot is unreadable") in
  let memory ~keeper =
    Alcotest.(check string) "the memory asked for is the host's" "lead" keeper;
    !now
  in
  let given = ref [] and recalled = ref [] in
  let ground = ground ~memory ~recalled ~base_path ~given (Answers "on Friday") in
  let revs () =
    List.rev_map (Option.map (fun (memory : Memory.t) -> memory.rev)) !recalled
  in
  (match
     dispatch ~ground ~config ~exits ~walk (task_event ~event_id:"ev-unread" ~task_id)
   with
  | Patchbay_passage.Refused { detail } ->
      Alcotest.(check bool)
        "the refusal says the memory did not read" true
        (contains ~part:"unreadable" detail)
  | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
  | Patchbay_passage.Not_delivered _ ->
      Alcotest.fail "a walk whose memory does not read was taken");
  no_receipt ~config ~walk ~event_id:"ev-unread";
  now := Ok friday;
  let (_ : string) =
    delivered_row
      (dispatch ~ground ~config ~exits ~walk (task_event ~event_id:"ev-1" ~task_id))
  in
  Alcotest.(check (list (option string)))
    "the run is given the memory the walk was taken with"
    [ Some friday.rev ] (revs ());
  let taken = receipt ~config ~walk ~event_id:"ev-1" in
  Alcotest.(check (option string))
    "the receipt keeps which memory" (Some friday.rev)
    taken.claim.policy.memory_rev;
  check_statuses "the answer goes to the host" ("emitted", [ ("tell", "accepted") ])
    taken;
  (* A stop between the take and the run. *)
  let leave event_id =
    let (_ : string) =
      delivered_row
        (dispatch ~ground:(stopped ~memory) ~config ~exits ~walk
           (task_event ~event_id ~task_id))
    in
    left_by_a_stopped_server ~config (receipt ~config ~walk ~event_id)
  in
  leave "ev-same";
  now := Error "the memory snapshot is unreadable";
  Host.recover ~ground ~config ~exits;
  check_statuses "not taken up while the memory does not read" ("claimed", [])
    (receipt ~config ~walk ~event_id:"ev-same");
  now := Ok friday;
  Host.publish_owed ~ground ~config ~exits;
  Alcotest.(check (list (option string)))
    "the walk runs again with the same memory"
    [ Some friday.rev; Some friday.rev ] (revs ());
  check_statuses "and answers" ("emitted", [ ("tell", "accepted") ])
    (receipt ~config ~walk ~event_id:"ev-same");
  leave "ev-changed";
  now := Ok monday;
  Host.recover ~ground ~config ~exits;
  Alcotest.(check int) "a host whose memory changed runs nothing" 2
    (List.length !recalled);
  check_statuses "the walk ends failed" ("emitted", [ ("sorry", "accepted") ])
    (receipt ~config ~walk ~event_id:"ev-changed");
  Alcotest.(check (list (pair (list string) (option string))))
    "two answers and one failure went out"
    [ ([ "sorry" ], None)
    ; ([ "tell" ], Some "on Friday")
    ; ([ "tell" ], Some "on Friday")
    ]
    (List.sort compare !sent)

(* A walk that names a reviewer is taken with it: the run is given the
   reviewer with the memory of the reviewer's own host, and the receipt keeps
   both. Its answer is stored and sent as one its review passed. A block
   rings the blocked cable and stores nothing. After a stop, a passed answer
   that was stored settles as reviewed without a run, and a walk whose
   reviewer is declared otherwise since ends failed without one. *)
let test_a_reviewed_walk_sends_only_a_passed_answer () =
  with_workspace @@ fun ~base_path ~config ->
  let module A = Patch_walk_answer_store in
  let masc_dir = Workspace.masc_dir config in
  let cables =
    [ ("tell", "walk:lookup.out.answered", "keeper:planner.in.inbox", "now")
    ; ("held", "walk:lookup.out.blocked", "keeper:alpha.in.inbox", "now")
    ; ("sorry", "walk:lookup.out.failed", "keeper:alpha.in.inbox", "now")
    ]
  in
  let patch = read_patch (patch_text ~checker:"Check." cables) in
  let walk = walk_named patch "lookup" and checker = walk_named patch "checker" in
  let reviewer = Patchbay_walks.Reviewed_by checker in
  let wired = ref patch in
  let sent = ref [] in
  let send ~cable_ids ~happened_at:_ ~outcome _ =
    sent := (cable_ids, told outcome) :: !sent;
    Ok (List.map (fun cable_id -> (cable_id, Laws.Send_accepted)) cable_ids)
  in
  let exits ~patch_id:_ = Ok { Host.patch = Some !wired; send; settled = ignore } in
  let task_id = create_task config "Ship the importer" in
  let event event_id = task_event ~event_id ~task_id in
  let note = Memory.render ~facts:[ memory_fact "answers name no customer" ] in
  let asked = ref [] in
  let memory ~keeper =
    asked := keeper :: !asked;
    Ok note
  in
  let given = ref [] and reviewers = ref [] in
  let ending runs = ground ~memory ~reviewers ~base_path ~given runs in
  let ends event_id runs =
    let (_ : string) =
      delivered_row
        (dispatch ~reviewer ~ground:(ending runs) ~config ~exits ~walk
           (event event_id))
    in
    receipt ~config ~walk ~event_id
  in
  let stored_for (r : R.t) =
    match
      A.find_complete ~masc_dir ~key:r.key
        ~input_rev:(R.input_rev r.claim.input) ~policy:r.claim.policy
    with
    | Ok found -> found
    | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error)
  in
  let passed = ends "ev-pass" (Passed "ship it") in
  Alcotest.(check (list string))
    "the memory asked for is the reviewer's host's" [ "watcher" ] !asked;
  (match !reviewers with
  | [ Some { Run.walk = given_reviewer; memory = Some given_memory } ] ->
      Alcotest.(check string)
        "the run is given the reviewer" "checker"
        (FC.slug_to_string given_reviewer.id);
      Alcotest.(check string)
        "with its own host's memory" note.rev given_memory.rev
  | _ -> Alcotest.fail "the run was given no reviewer with its memory");
  (match passed.claim.policy.review with
  | Some (review : K.policy) ->
      Alcotest.(check string)
        "the receipt keeps the reviewer's declaration"
        (Patchbay_walks.declaration_hash checker)
        review.decl_hash;
      Alcotest.(check (option string))
        "and the memory the reviewer was given" (Some note.rev)
        review.memory_rev
  | None -> Alcotest.fail "the receipt keeps no reviewer");
  check_statuses "the passed answer goes out" ("emitted", [ ("tell", "accepted") ])
    passed;
  (match (passed.stage, stored_for passed) with
  | ( R.Emitted { settlement = { result = R.Answered_reviewed answer_ref; _ }; _ }
    , Some { A.review = A.Passed; body; answer_ref = stored; _ } ) ->
      Alcotest.(check string) "the answer is stored with its pass" "ship it" body;
      Alcotest.(check bool)
        "and the receipt points at it" true
        (A.equal_answer_ref answer_ref stored)
  | _ -> Alcotest.fail "the walk did not end with a stored, passed answer");
  let blocked = ends "ev-block" (Blocked "secret") in
  check_statuses "a block rings the blocked cable"
    ("emitted", [ ("held", "accepted") ])
    blocked;
  (match blocked.stage with
  | R.Emitted { settlement = { result = R.Blocked Laws.Secret; _ }; _ } -> ()
  | _ -> Alcotest.fail "the walk did not end blocked for the reviewer's reason");
  Alcotest.(check bool)
    "a blocked draft is stored nowhere" true
    (Option.is_none (stored_for blocked));
  (* A stop between the take and the run. *)
  let leave event_id =
    let (_ : string) =
      delivered_row
        (dispatch ~reviewer ~ground:(stopped ~memory) ~config ~exits ~walk
           (event event_id))
    in
    let left = receipt ~config ~walk ~event_id in
    left_by_a_stopped_server ~config left;
    left
  in
  let kept = leave "ev-kept" in
  (match
     A.write ~masc_dir ~key:kept.key ~input_rev:(R.input_rev kept.claim.input)
       ~policy:kept.claim.policy ~body:"kept from before" ~sources:[] ~review:A.Passed
   with
  | Ok (_ : A.answer_ref) -> ()
  | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error));
  let runs = List.length !given in
  let again = ending (Passed "again") in
  Host.recover ~ground:again ~config ~exits;
  (match (receipt ~config ~walk ~event_id:"ev-kept").stage with
  | R.Emitted { settlement = { result = R.Answered_reviewed (_ : A.answer_ref); _ }; _ }
    -> ()
  | _ -> Alcotest.fail "the stored answer did not settle as reviewed");
  Alcotest.(check int) "without a run" runs (List.length !given);
  let (_ : R.t) = leave "ev-changed" in
  wired := read_patch (patch_text ~checker:"Check twice." cables);
  Host.recover ~ground:again ~config ~exits;
  Alcotest.(check int)
    "a walk whose reviewer is declared otherwise runs nothing" runs
    (List.length !given);
  check_statuses "and ends failed" ("emitted", [ ("sorry", "accepted") ])
    (receipt ~config ~walk ~event_id:"ev-changed");
  Alcotest.(check (list (pair (list string) (option string))))
    "each result went out once"
    [ ([ "held" ], None)
    ; ([ "sorry" ], None)
    ; ([ "tell" ], Some "kept from before")
    ; ([ "tell" ], Some "ship it")
    ]
    (List.sort compare !sent)

(* A guest answer goes as its cable says: as the turn wrote it when the cable
   names no reviewer, and otherwise only when that reviewer passed it. A
   review that could not run or raised lets nothing go. *)
let test_a_guest_answer_goes_as_its_cable_says () =
  with_workspace @@ fun ~base_path ~config ->
  let masc_dir = Workspace.masc_dir config in
  let patch = read_patch (patch_text ~checker:"Check." []) in
  let checker = walk_named patch "checker" in
  let block = Memory.render ~facts:[] in
  let memory ~keeper:(_ : string) = Ok block in
  let given = ref [] in
  let reviewers = ref [] in
  let fate = function
    | Laws.Answered body -> "goes: " ^ body
    | Laws.Answered_reviewed body -> "goes, reviewed: " ^ body
    | Laws.Blocked reason -> "blocked: " ^ Patch_walk_names.block_reason_name reason
    | Laws.Failed failure -> "failed: " ^ Patch_walk_names.failure_name failure
  in
  let check_fate label expected ?(reviewer = Patchbay_walks.Reviewed_by checker)
      ?(operation_id = "op-guest") ground =
    Alcotest.(check string) label expected
      (fate
         (Host.connector_answer ~ground ~config ~patch_id ~reviewer ~operation_id
            ~event:"what the guest wrote" ~draft:"on Monday"))
  in
  let reviewed ?calls ?(memory = memory) runs =
    ground ?calls ~memory ~reviewers ~base_path ~given runs
  in
  check_fate "a cable that names no reviewer" "goes: on Monday"
    ~reviewer:Patchbay_walks.Not_reviewed (fun () ->
      Alcotest.fail "no review is asked for");
  check_fate "a pass" "goes, reviewed: on Monday" ~operation_id:"op-pass"
    (reviewed ~calls:[ a_search ] (Passed ""));
  Alcotest.(check (list string)) "the reviewer is told what the guest wrote"
    [ "what the guest wrote" ] !given;
  Alcotest.(check bool) "it is the walk the cable names, with its host's memory" true
    (!reviewers = [ Some { Run.walk = checker; memory = Some block } ]);
  let key =
    match K.of_strings ~patch_id ~walk_id:"checker" ~event_id:"op-pass" with
    | Ok key -> key
    | Error detail -> Alcotest.fail detail
  in
  Alcotest.(check bool) "its lookup is on record" true
    (Sys.file_exists
       (Filename.concat
          (Patch_walk_answer_store.key_dir ~masc_dir ~key_hex:(K.hex key))
          "calls.jsonl"));
  (match Rc.read ~masc_dir key with
   | Ok None -> ()
   | Ok (Some (_ : R.t)) -> Alcotest.fail "a guest answer leaves a receipt"
   | Error error -> Alcotest.fail (Patch_walk_store_error.to_string error));
  check_fate "a block" "blocked: secret" (reviewed (Blocked "secret"));
  check_fate "a memory that does not read" "failed: review_error"
    (reviewed ~memory:(fun ~keeper:(_ : string) -> Error "not today") (Passed ""));
  check_fate "no server switch" "failed: review_error" (fun () ->
      Error "no server switch");
  check_fate "a review that raised" "failed: review_error"
    (raising ~memory ~base_path ignore)

let test_a_walk_that_raises_at_a_stop_has_no_end () =
  with_workspace @@ fun ~base_path ~config ->
  let patch =
    read_patch
      (patch_text
         [ ("sorry", "walk:lookup.out.failed", "keeper:watcher.in.inbox", "now") ])
  in
  let walk = walk_named patch "lookup" in
  let sent = ref 0 in
  let send ~cable_ids ~happened_at:_ ~outcome:_ _ =
    incr sent;
    Ok (List.map (fun cable_id -> (cable_id, Laws.Send_accepted)) cable_ids)
  in
  let exits ~patch_id:_ = Ok { Host.patch = Some patch; send; settled = ignore } in
  while_stopping ~base_path (fun ground ->
      match
        Host.connector_answer ~ground ~config ~patch_id
          ~reviewer:(Patchbay_walks.Reviewed_by walk) ~operation_id:"op-guest"
          ~event:"text" ~draft:"answer"
      with
      | exception Failure raised ->
          Alcotest.(check string) "a review raises on to the caller" "the lane is gone"
            raised
      | (_ : (string, float) Laws.outcome) -> Alcotest.fail "the review was given an end");
  let task_id = create_task config "Ship the importer" in
  while_stopping ~base_path (fun ground ->
      ignore
        (dispatch ~ground ~config ~exits ~walk
           (task_event ~event_id:"ev-cable" ~task_id)
          : Patchbay_passage.outcome));
  check_statuses "the next start takes it up" ("claimed", [])
    (receipt ~config ~walk ~event_id:"ev-cable");
  Alcotest.(check int) "no cable rang" 0 !sent

let () =
  Alcotest.run "Patchbay_walk_host"
    [ ( "cable"
      , [ Alcotest.test_case "one event runs one walk" `Quick
            test_one_event_runs_one_walk
        ; Alcotest.test_case "a walk keeps the verdict reason without private reads" `Quick
            test_a_walk_keeps_only_the_verdict_reason
        ; Alcotest.test_case "only waiting cables are sent again" `Quick
            test_only_waiting_cables_are_sent_again
        ; Alcotest.test_case "a patch saved while a result goes out" `Quick
            test_a_patch_saved_while_a_result_goes_out
        ] )
    ; ( "restart"
      , [ Alcotest.test_case "a start takes up left walks" `Quick
            test_a_start_takes_up_left_walks
        ; Alcotest.test_case "a walk that raises at a stop has no end" `Quick
            test_a_walk_that_raises_at_a_stop_has_no_end
        ; Alcotest.test_case "a walk reads its host memory" `Quick
            test_a_walk_reads_its_host_memory
        ] )
    ; ( "review"
      , [ Alcotest.test_case "a reviewed walk sends only a passed answer" `Quick
            test_a_reviewed_walk_sends_only_a_passed_answer
        ; Alcotest.test_case "a guest answer goes as its cable says" `Quick
            test_a_guest_answer_goes_as_its_cable_says
        ] )
    ]
