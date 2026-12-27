(** A delegated turn's answer reaches the Keeper that asked for it.

    [masc_keeper_delegate] hands back an operation id and returns. Over
    2026-08-17..24 the live workspace recorded 4 delegations started, 0 reads
    of [masc_keeper_delegate_status], and 10 cancels: every answer was written
    somewhere the asker never looked.

    These tests drive [deliver] against a real workspace and read the asker's
    durable queue, so an answer that stops at the enqueue boundary is a
    failure. They also project the queued answer the way a turn does, because
    an answer the Keeper is woken for but cannot read is the same loss with an
    extra wake. *)

open Alcotest
module Workspace = Masc.Workspace
module Keeper_meta_store = Masc.Keeper_meta_store
module Wake = Masc.Keeper_delegate_completion_wake
module Ops = Masc.Keeper_tool_surface_ops
module Keeper_registry = Masc.Keeper_registry
module Queue_registry = Masc.Keeper_registry_event_queue
module Event_queue = Keeper_event_queue
module WO = Masc.Keeper_world_observation

(* The production peek, read back as the exact pending selection. *)
let select_ready ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~ready)
;;

let asker = "alpha"
let delegate = "beta"
let operation_id = "kmsg-0001"

let with_workspace f =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_delegate_wake_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir dir 0o755;
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "operator"));
  Fun.protect
    ~finally:(fun () -> ignore (Workspace.reset config))
    (fun () -> f config)
;;

let keeper_meta ~keeper_name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
          [ "name", `String keeper_name
          ; "activation_mode", `String "manual"
          ])
  with
  | Ok meta -> meta
  | Error err -> fail ("keeper meta fixture failed: " ^ err)
;;

(* What the in-process tool runtime submits when [keeper_name]'s own turn
   calls masc_keeper_delegate or masc_keeper_msg. *)
let own_turn ~keeper_name =
  Ops.Own_turn
    (Masc.Keeper_dispatch_ref.Turn_caller.of_running_turn (keeper_meta ~keeper_name))
;;

let ensure_keeper config ~keeper_name =
  let meta = keeper_meta ~keeper_name in
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok _ -> ()
   | Error err -> fail ("write keeper meta failed: " ^ err));
  (* Registry membership, not the meta file, is what [delegate_continuation_channel]
     reads: the question it asks is whether this caller owns a queue somebody
     drains, and a Keeper calling the tool from its own turn is up. *)
  ignore
    (Keeper_registry.register_offline
       ~base_path:config.Workspace.base_path
       keeper_name
       meta
     : Keeper_registry.registry_entry)
;;

let queued_answers ~base_path ~keeper_name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
  | Error detail -> fail ("event queue load failed: " ^ detail)
  | Ok queue ->
    Event_queue.to_list queue
    |> List.filter_map (fun (stimulus : Event_queue.stimulus) ->
      match stimulus.payload with
      | Event_queue.Delegate_completed completion -> Some (stimulus, completion)
      | Event_queue.Board_signal _
      | Event_queue.Board_routing_pending _ | Event_queue.Board_attention _
      | Event_queue.Bootstrap
      | Event_queue.Schedule_due _
      | Event_queue.Connector_attention _
      | Event_queue.Hitl_resolved _
      | Event_queue.Ask_answered _
      | Event_queue.Completion_authority_rejected _
      | Event_queue.Task_outcome _
      | Event_queue.Task_cancelled _
      | Event_queue.Workspace_message _
      | Event_queue.Tool_result_ready _ | Event_queue.Check_run_finished _ | Event_queue.Fork_completed _
      | Event_queue.Patchbay_event _ -> None)
;;

let deliver_or_fail config ~terminal =
  match
    Wake.deliver
      ~base_path:config.Workspace.base_path
      ~asked_by:asker
      ~operation_id
      ~delegate
      ~terminal
      ()
  with
  | Ok () -> ()
  | Error detail -> fail ("deliver failed: " ^ detail)
;;

(* The whole point of the change: the reply lands on the asker's queue, not
   the delegate's, and it carries the text rather than a pointer the asker
   would have to go read. *)
let reply_reaches_the_asker () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    ensure_keeper config ~keeper_name:delegate;
    deliver_or_fail config ~terminal:(Event_queue.Delegate_replied "the answer");
    let base_path = config.Workspace.base_path in
    (match queued_answers ~base_path ~keeper_name:asker with
     | [ (stimulus, completion) ] ->
       check
         string
         "the answer is keyed on the operation the asker holds"
         ("keeper-delegate:" ^ operation_id)
         stimulus.post_id;
       check string "the answer names who ran the turn" delegate completion.dc_keeper;
       check
         string
         "the answer correlates to the asker's own operation id"
         operation_id
         completion.dc_operation_id;
       (match completion.dc_terminal with
        | Event_queue.Delegate_replied reply ->
          check string "the reply text travels with the wake" "the answer" reply
        | Event_queue.Delegate_no_reply | Event_queue.Delegate_failed _ ->
          fail "a reply must arrive as Delegate_replied")
     | [] -> fail "the asker's queue holds no answer"
     | _ :: _ :: _ -> fail "one delegation produced more than one answer");
    check
      int
      "the Keeper that ran the turn is not told about its own answer"
      0
      (List.length (queued_answers ~base_path ~keeper_name:delegate)))
;;

(* A failure is as much an answer as a reply: the asker stops waiting either
   way, so the detail has to survive the trip. *)
let failure_reaches_the_asker () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    deliver_or_fail config ~terminal:(Event_queue.Delegate_failed "provider timed out");
    match queued_answers ~base_path:config.Workspace.base_path ~keeper_name:asker with
    | [ (_, { dc_terminal = Event_queue.Delegate_failed detail; _ }) ] ->
      check string "the failure detail travels with the wake" "provider timed out" detail
    | _ -> fail "a failed delegation must arrive as Delegate_failed")
;;

(* Redelivery of the same answer collapses onto the entry already queued: the
   operation id is the whole key, so a replay does not wake the asker twice
   about one request. *)
let the_same_answer_arrives_once () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    let terminal = Event_queue.Delegate_replied "the answer" in
    deliver_or_fail config ~terminal;
    deliver_or_fail config ~terminal;
    check
      int
      "a replayed answer does not queue a second time"
      1
      (List.length
         (queued_answers ~base_path:config.Workspace.base_path ~keeper_name:asker)))
;;

(* A reply can repeat what others wrote in the session it came from, so it
   names them. A turn that ended without one repeats nothing and names nobody.
   The answer delivered again, after that session read more, is still the one
   the asker has. *)
let the_answer_names_whose_words_it_can_repeat () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    let base_path = config.Workspace.base_path in
    let ok = function
      | Ok () -> ()
      | Error detail -> fail detail
    in
    let deliver ?(terminal = Event_queue.Delegate_replied "the answer") operation_id =
      ok (Wake.deliver ~base_path ~asked_by:asker ~operation_id ~delegate ~terminal ())
    in
    let names what operation_id expected =
      match
        List.filter
          (fun (_, (completion : Event_queue.delegate_completion)) ->
             String.equal completion.dc_operation_id operation_id)
          (queued_answers ~base_path ~keeper_name:asker)
      with
      | [ (_, completion) ] -> check bool what true (completion.dc_writers = Some expected)
      | rows -> failf "%s: the asker has %d answers" what (List.length rows)
    in
    deliver "before";
    let session = Masc.Keeper_session_record.place ~base_path ~keeper_name:delegate in
    let stranger = Outside_text_laws.Discord_account "user-1" in
    Masc_test_deps.start_session_record session;
    ok (Masc.Keeper_session_record.enter session [ stranger ]);
    deliver "after";
    deliver "before";
    deliver ~terminal:Event_queue.Delegate_no_reply "silent";
    deliver ~terminal:(Event_queue.Delegate_failed "provider timed out") "failed";
    names "the session's record" "after" [ stranger ];
    names "a turn without a reply" "silent" [];
    names "a turn that failed" "failed" [];
    names "a session without a record" "before" [ Outside_text_laws.Unknown_writer ])
;;

(* The wake is only worth anything if the turn can read what arrived. This is
   the arm that decides it: the answer has no Board post behind its id, and
   the block that renders a row's title and preview is the Board Activity one.
   Routed anywhere else the Keeper wakes with nothing to read. *)
let the_turn_can_read_the_answer () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    deliver_or_fail config ~terminal:(Event_queue.Delegate_replied "the answer");
    match queued_answers ~base_path:config.Workspace.base_path ~keeper_name:asker with
    | [ (stimulus, _) ] ->
      let meta =
        match Keeper_meta_store.read_meta config asker with
        | Ok (Some meta) -> meta
        | Ok None -> fail "the asker has no meta"
        | Error err -> fail ("meta load failed: " ^ err)
      in
      (match WO.pending_board_event_of_stimulus ~base_path:config.Workspace.base_path ~meta stimulus with
       | Error _ -> fail "the answer must project without a Board read"
       | Ok None -> fail "the answer projects to nothing the turn can read"
       | Ok (Some event) ->
         check
           bool
           "the answer reaches the block that renders its title and preview"
           true
           (WO.is_board_activity_event event);
         check string "the row is attributed to the Keeper that answered" delegate
           event.WO.author;
         check string "the row states who answered and how" (delegate ^ " replied")
           (Option.get event.WO.title);
         check
           bool
           "the reply text is what the turn reads"
           true
           (String.equal (Option.get event.WO.preview) "the answer"))
    | _ -> fail "the asker's queue holds no answer")
;;

(* The asker's turn consumes this row once, so every ending stands in it as it
   was written, and in one field. *)
let the_row_holds_the_whole_answer_once () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    let tail = "끝\"}],\"isError\":false}" in
    let long_reply =
      "{\"content\":[{\"type\":\"text\",\"text\":\""
      ^ String.make 610 'x'
      ^ tail
    in
    let deliver ?(op = operation_id) terminal =
      match
        Wake.deliver
          ~base_path:config.Workspace.base_path
          ~asked_by:asker
          ~operation_id:op
          ~delegate
          ~terminal
          ()
      with
      | Ok () -> ()
      | Error detail -> fail ("deliver failed: " ^ detail)
    in
    deliver ~op:(operation_id ^ "-long") (Event_queue.Delegate_replied long_reply);
    deliver ~op:(operation_id ^ "-short") (Event_queue.Delegate_replied "the answer");
    deliver ~op:(operation_id ^ "-silent") Event_queue.Delegate_no_reply;
    deliver ~op:(operation_id ^ "-failed") (Event_queue.Delegate_failed "provider timed out");
    let meta =
      match Keeper_meta_store.read_meta config asker with
      | Ok (Some meta) -> meta
      | Ok None -> fail "the asker has no meta"
      | Error err -> fail ("meta load failed: " ^ err)
    in
    let fields_of op =
      let hit =
        List.find_opt
          (fun ((_, completion) : _ * Event_queue.delegate_completion) ->
            String.equal completion.dc_operation_id op)
          (queued_answers ~base_path:config.Workspace.base_path ~keeper_name:asker)
      in
      match hit with
      | None -> fail ("no queued answer for " ^ op)
      | Some (stimulus, _) ->
        (match WO.pending_board_event_of_stimulus ~base_path:config.Workspace.base_path ~meta stimulus with
         | Ok (Some event) ->
           Masc.Keeper_unified_prompt.For_testing.board_event_fields event
         | _ -> fail ("the answer for " ^ op ^ " must project to a row"))
    in
    let content op = List.assoc_opt "content" (fields_of (operation_id ^ op)) in
    check (option string) "a long answer, byte for byte" (Some long_reply) (content "-long");
    check int "and only once" 1
      (List.length
         (List.filter (fun (_, value) -> String.equal value long_reply)
            (fields_of (operation_id ^ "-long"))));
    check (option string) "a short answer" (Some "the answer") (content "-short");
    check (option string) "a turn that said nothing" None (content "-silent");
    check (option string) "a failure's detail" (Some "provider timed out") (content "-failed"))
;;

(* The queue is durable, so an answer that cannot be read back is lost on the
   next restart — silently, because the reader has no other copy. *)
let the_answer_survives_a_round_trip () =
  List.iter
    (fun terminal ->
       let completion =
         { Event_queue.dc_operation_id = operation_id
         ; dc_keeper = delegate
         ; dc_terminal = terminal
         ; dc_writers = None
         }
       in
       let stimulus : Event_queue.stimulus =
         { Event_queue.post_id = Event_queue.delegate_completion_post_id completion
         ; urgency = Event_queue.Normal
         ; arrived_at = 1.0
         ; payload = Event_queue.Delegate_completed completion
         }
       in
       match Event_queue.stimulus_of_yojson (Event_queue.stimulus_to_yojson stimulus) with
       | Error detail -> fail ("the answer cannot be read back: " ^ detail)
       | Ok decoded ->
         check
           bool
           "the answer is the same after a round trip"
           true
           (Event_queue.stimulus_identity_equal decoded stimulus))
    [ Event_queue.Delegate_replied "the answer"
    ; Event_queue.Delegate_no_reply
    ; Event_queue.Delegate_failed "provider timed out"
    ]
;;

(* Who reads the reply decides where it goes. A Keeper reads its own queue; an
   operator driving the tool over HTTP is watching the dashboard, and sending
   its answer to a queue no Keeper owns would leave it undrained. *)
let only_a_keeper_is_answered_on_its_queue () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    (match Ops.delegate_continuation_channel ~config ~submitted_by:asker with
     | Some (Keeper_continuation_channel.Keeper { keeper_name }) ->
       check string "a Keeper is answered on its own queue" asker keeper_name
     | Some other ->
       fail
         ("a Keeper must be answered on its own queue, got "
          ^ Keeper_continuation_channel.kind_label other)
     | None -> fail "a Keeper must be answered on its own queue");
    check
      bool
      "a caller that owns no queue keeps the channel it is watching"
      true
      (Option.is_none
         (Ops.delegate_continuation_channel ~config ~submitted_by:"operator")))
;;

(* The recipient records a Keeper's masc_keeper_msg /
   delegate as that Keeper only when that Keeper's own turn sent it. A caller
   over MCP or HTTP names itself with a string, and a registered Keeper's
   name does not make it that Keeper. The typed sender then survives the
   durable operation source. *)
let only_a_keepers_own_turn_is_the_sender () =
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    (match Ops.sender_keeper_of_submitter (own_turn ~keeper_name:asker) with
     | Some keeper_id ->
       check string "a Keeper's own turn is the sender" asker
         (Masc.Keeper_identity.Keeper_id.to_string keeper_id)
     | None -> fail "a Keeper's own turn must be recorded as the sender");
    check bool "a caller giving a registered Keeper's name is not a sender Keeper" true
      (Option.is_none (Ops.sender_keeper_of_submitter (Ops.Named_caller asker)));
    check bool "an operator is not a sender Keeper" true
      (Option.is_none (Ops.sender_keeper_of_submitter (Ops.Named_caller "operator")));
    let thread_id = "keeper:" ^ delegate in
    let continuation_channel =
      match Keeper_continuation_channel.keeper ~keeper_name:asker with
      | Ok channel -> channel
      | Error detail -> fail detail
    in
    let sender_keeper = Ops.sender_keeper_of_submitter (own_turn ~keeper_name:asker) in
    let encoded =
      match
        Masc.Keeper_chat_operation_payload.source_to_json
          ~submitted_by:asker ~thread_id ~continuation_channel
          ~surface:Masc.Surface_ref.Agent ~channel:"agent" ~channel_user_id:""
          ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None
          ~external_message_id:None ~workspace_id:None ~extra_mentions:[]
          ~sender_keeper ~user_row_origin:Masc.Keeper_chat_store.Needs_append
      with
      | Ok encoded -> encoded
      | Error detail -> fail detail
    in
    match Masc.Keeper_chat_operation_payload.source_of_json encoded with
    | Error detail -> fail detail
    | Ok decoded ->
      check (option string) "the sender Keeper survives the source" (Some asker)
        (Option.map Masc.Keeper_identity.Keeper_id.to_string decoded.sender_keeper))
;;

(* Three calls tell the asker about a failure: the turn that failed, a start
   that finds a failure whose journal has no end, and the pass after ready,
   which asks again for every failure that the asker's ledger reaches back to.
   Each of the three failures here is told by a different one. *)
let cancelled_or_restarted_delegation_wakes_the_asker () =
  let module Projection = Masc.Keeper_chat_failure_projection in
  let module Fence = Masc.Keeper_shutdown_intake_fence in
  with_workspace (fun config ->
    ensure_keeper config ~keeper_name:asker;
    ensure_keeper config ~keeper_name:delegate;
    let base_path = config.Workspace.base_path in
    (* The turn that delegated. It is the first day of the asker's ledger. *)
    Masc.Keeper_reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name:asker
      { Event_queue.post_id = "asker-turn"
      ; urgency = Event_queue.Normal
      ; arrived_at = Unix.gettimeofday ()
      ; payload = Event_queue.Bootstrap
      };
    let store =
      match Keeper_chat_operation_store.open_or_create
              ~path:(Filename.concat base_path "delegate-cancel.sqlite3")
      with
      | Ok s -> s
      | Error e -> fail (Keeper_chat_operation_store.error_to_string e)
    in
    Fun.protect ~finally:(fun () -> ignore (Keeper_chat_operation_store.close store)) @@ fun () ->
    let continuation_channel =
      Keeper_continuation_channel.keeper ~keeper_name:asker |> Result.get_ok
    in
    let source =
      Masc.Keeper_chat_operation_payload.source_to_json
        ~submitted_by:asker
        ~thread_id:("keeper:" ^ delegate)
        ~continuation_channel
        ~surface:Masc.Surface_ref.Agent
        ~channel:"agent"
        ~channel_user_id:""
        ~channel_user_name:""
        ~channel_workspace_id:""
        ~conversation_id:None
        ~external_message_id:None
        ~workspace_id:None
        ~extra_mentions:[]
        ~sender_keeper:(Ops.sender_keeper_of_submitter (own_turn ~keeper_name:asker))
        ~user_row_origin:Masc.Keeper_chat_store.Needs_append
      |> Result.get_ok
    in
    let failed_delegation ?(days_ago = 0.) operation_id =
      let operation_id =
        Keeper_chat_operation.Operation_id.of_string operation_id |> Result.get_ok
      in
      (* Not a fixed time: a failure from before the retention window that has
         no journal counts as finished. *)
      let now = Unix.gettimeofday () -. (days_ago *. 86_400.) in
      ignore
        (Keeper_chat_operation_queue.submit store ~now ~operation_id
           ~source ~input:(`Assoc [ "message", `String "delegated task" ])
         |> Result.get_ok);
      ignore (Keeper_chat_operation_queue.claim_next store ~now |> Result.get_ok);
      Keeper_chat_operation_settlement.fail_running store ~now ~operation_id
        ~kind:Keeper_chat_operation.Turn_cancelled
        ~detail:"operator interrupt"
        ~outcome_ref:None
      |> Result.get_ok
    in
    let persist failed_op =
      ignore (Projection.persist ~base_path ~keeper_name:delegate failed_op |> Result.get_ok)
    in
    let check_told label operation_ids =
      queued_answers ~base_path ~keeper_name:asker
      |> List.map (fun (_, (completion : Event_queue.delegate_completion)) ->
        match completion.dc_terminal with
        | Event_queue.Delegate_failed _ -> completion.dc_operation_id
        | Event_queue.Delegate_replied _ | Event_queue.Delegate_no_reply ->
          fail "expected Delegate_failed on a failed delegation")
      |> List.sort String.compare
      |> check (list string) label operation_ids
    in
    let cancelled = failed_delegation operation_id in
    persist cancelled;
    persist cancelled;
    check_told "the turn tells the asker once" [ operation_id ];
    (* The asker was being stopped, so its queue took no row. The journal took
       the end all the same. *)
    let refused_id = "kmsg-0002" in
    let refused = failed_delegation refused_id in
    let stop = Masc.Keeper_shutdown_types.Operation_id.generate () in
    (match Fence.begin_shutdown ~base_path ~keeper_name:asker ~operation_id:stop with
     | Fence.Reserved _ -> ()
     | Fence.Already_reserved _ -> fail "the asker was already being stopped");
    persist refused;
    (match Fence.rollback_shutdown ~base_path ~keeper_name:asker ~operation_id:stop with
     | Fence.Rolled_back -> ()
     | Fence.Not_reserved | Fence.Reserved_by_other _ -> fail "the stop was not taken back");
    (* The process stopped before this one was told or had its end. *)
    let cut_short_id = "kmsg-0003" in
    let failures = [ cancelled; refused; failed_delegation cut_short_id ] in
    ignore (Projection.persist_all ~base_path ~keeper_name:delegate failures);
    check_told "a start tells the asker about the failure without an end"
      [ operation_id; cut_short_id ];
    (* The asker's ledger has no day this old any more, so nothing says whether
       it was told. *)
    let from_before_the_ledger = failed_delegation ~days_ago:40. "kmsg-0004" in
    (match
       Projection.retry_all ~base_path ~keeper_name:delegate ~still_installed:(fun () -> true)
         (from_before_the_ledger :: failures)
     with
     | Projection.Retried [] -> ()
     | Projection.Retried (_ :: _) | Projection.Keeper_gone | Projection.Shutdown_reserved _ ->
       fail "the pass after ready left something out");
    check_told "the pass after ready tells the asker only about the one its queue refused"
      [ operation_id; refused_id; cut_short_id ])
;;

(* Exercise the actual durable producer and the queue's selection API. These
   are backlog sizes, not live Keeper/model cohorts. A pre-existing Immediate
   source must retain its place while the answer passes earlier ambient work. *)
let answer_is_selected_before_ambient_backlog () =
  List.iter (fun backlog ->
    List.iter (fun terminal ->
      with_workspace (fun config ->
        ensure_keeper config ~keeper_name:asker;
        let base_path = config.Workspace.base_path in
        let arrived_at = Unix.gettimeofday () in
        let prior : Event_queue.stimulus =
          {post_id="prior-immediate";urgency=Immediate;arrived_at;payload=Bootstrap} in
        let ambient = List.init backlog (fun index ->
          {Event_queue.post_id=Printf.sprintf "ambient-%d" index;
           urgency=Normal;arrived_at;
           payload=Board_signal
             {kind=Post_created;author="other-keeper";title="ambient";
              content="unrelated Board activity";hearth=None;updated_at=None;audience=Keeper_event_queue.Audience_discoverable}}) in
        (match Keeper_event_queue_persistence.update_result ~base_path ~keeper_name:asker
            (fun queue -> List.fold_left Event_queue.enqueue queue (prior::ambient)) with
         | Ok () -> () | Error detail -> fail detail);
        deliver_or_fail config ~terminal;
        let selections = match Queue_registry.pending_selections_result
            ~base_path asker with
          | Ok selections -> selections | Error detail -> fail detail in
        (match selections with
         | earlier :: answer :: rest ->
           check string "earlier Immediate source keeps its position" prior.post_id
             earlier.Keeper_event_queue_state.source.post_id;
           (match answer.Keeper_event_queue_state.source.payload with
            | Delegate_completed completion ->
              check string "selected original operation" operation_id completion.dc_operation_id;
              check bool "selected original terminal" true (completion.dc_terminal=terminal)
            | _ -> fail "ambient activity buried the delegation answer");
           check (list string) "ambient rows retain original arrival order"
             (List.map (fun (s : Event_queue.stimulus) -> s.post_id) ambient)
             (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id) rest)
         | _ -> fail "durable queue lost the answer or ambient work");
        let ready (source : Event_queue.stimulus) = source.post_id<>prior.post_id in
        match select_queue_entry ~base_path ~keeper_name:asker ~ready with
        | Ok (Some selection) ->
          (match selection.Keeper_event_queue_state.source.payload with
           | Delegate_completed completion ->
             check string "ready selection reaches the original answer" operation_id completion.dc_operation_id
           | _ -> fail "a ready delegation answer waited behind ambient Board rows")
        | Ok None -> fail "durable delegation answer was not selectable"
        | Error detail -> fail detail))
      [Event_queue.Delegate_replied "original result";Delegate_no_reply;Delegate_failed "original failure"])
    [10;100;300]
;;

let () =
  run
    "keeper delegate completion wake"
    [ ( "delivery"
      , [ test_case "the reply reaches the asker" `Quick reply_reaches_the_asker
        ; test_case "a failure reaches the asker" `Quick failure_reaches_the_asker
        ; test_case "the same answer arrives once" `Quick the_same_answer_arrives_once
        ; test_case
            "the answer names whose words it can repeat"
            `Quick
            the_answer_names_whose_words_it_can_repeat
        ; test_case "ready answers pass ambient backlogs without reordering earlier urgent work"
            `Quick answer_is_selected_before_ambient_backlog
        ] )
    ; ( "readability"
      , [ test_case "the turn can read the answer" `Quick the_turn_can_read_the_answer
        ; test_case
            "the row holds the whole answer once"
            `Quick
            the_row_holds_the_whole_answer_once
        ; test_case
            "the answer survives a round trip"
            `Quick
            the_answer_survives_a_round_trip
        ] )
    ; ( "routing"
      , [ test_case
            "only a Keeper is answered on its queue"
            `Quick
            only_a_keeper_is_answered_on_its_queue
        ; test_case
            "only a Keeper's own turn is the sender"
            `Quick
            only_a_keepers_own_turn_is_the_sender
        ; test_case
            "cancelled or restarted delegation wakes the asker"
            `Quick
            cancelled_or_restarted_delegation_wakes_the_asker
        ] )
    ]
;;
