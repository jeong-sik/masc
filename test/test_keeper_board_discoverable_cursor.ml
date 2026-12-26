open Alcotest
open Masc

module KKS = Keeper_keepalive_signal
module KBAC = Keeper_board_attention_candidate

(* These tests pin how a comment or an edit reaches the cursor, not who is
   declared: every name with the shape of a Board identity stands for itself.
   Which names are declared is pinned in test_board_recipient_resolution. *)
let get_created = function
  | Ok value -> value
  | Error failure ->
    Alcotest.fail (Masc.Board.Post_publication_failure.to_string failure)

let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
;;

let with_temp_workspace ?(recipient_lookup = every_name_declared) f =
  let base_path = Filename.temp_dir "keeper-board-cursor" "" in
  let config = Workspace.default_config base_path in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       ignore (Workspace.init config ~agent_name:None : string);
       Board_dispatch.reset_for_test ();
       Board.reset_global_for_test ();
       Result.get_ok (Board_dispatch.init_jsonl
         ~base_path
         ~recipient_lookup ());
       f config)
;;

let keeper_meta ?(board_interests = []) ?(mention_targets = []) config name =
  let meta =
    match Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String name; "trace_id", `String ("trace-" ^ name) ])
    with
    | Ok meta -> meta
    | Error detail -> fail detail
  in
  let keepers_dir =
    Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path
  in
  Fs_compat.mkdir_p keepers_dir;
  Out_channel.with_open_text (Filename.concat keepers_dir (name ^ ".toml"))
    (fun oc -> Printf.fprintf oc
      "[keeper]\ninstructions = \"Review Board evidence.\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nboard_interests = [%s]\nmention_targets = [%s]\n"
      (String.concat ", " (List.map (Printf.sprintf "%S") board_interests))
      (String.concat ", " (List.map (Printf.sprintf "%S") mention_targets)));
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> fail detail);
  match Keeper_meta_store.read_effective_meta config name with
  | Ok (Some resolved) ->
    check (list string) "declared interests survive configuration read" board_interests
      resolved.Keeper_meta_contract.board_interests;
    resolved
  | Ok None -> fail "configured Keeper metadata missing"
  | Error detail -> fail detail
;;

let register config meta =
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> fail detail);
  ignore
    (Keeper_registry.For_testing.register
       ~base_path:config.Workspace.base_path
       meta.Keeper_meta_contract.name
       meta)
;;

let attention_count config keeper_name =
  match KBAC.load_candidates ~base_path:config.Workspace.base_path ~keeper_name with
  | Ok candidates -> List.length candidates
  | Error detail -> fail detail
;;

let queue_length config keeper_name =
  match
    Keeper_registry_event_queue.snapshot_result
      ~base_path:config.Workspace.base_path
      keeper_name
  with
  | Ok queue -> Keeper_event_queue.length queue
  | Error detail -> fail detail
;;

let persist_discoverable signal =
  match
    Board_dispatch.create_post
      ~author:signal.Board_dispatch.author
      ~content:signal.content
      ~title:signal.title
      ~post_kind:Board.Human_post
      ~visibility:Board.Internal
      ()
  with
  | Error error -> fail (Board.Post_publication_failure.to_string error)
  | Ok post ->
    { Board_dispatch.signal =
        { signal with post_id = Board.Post_id.to_string post.id }
    ; audience = Board.Discoverable
    }
;;

let signal ~post_id ~author ~title ~content : Board_dispatch.board_signal =
  { kind = Board_dispatch.Board_post_created
  ; post_id
  ; author
  ; title
  ; content
  ; hearth = None
  ; updated_at = Some 1.0
  }
;;

let test_direct_readership_precedes_delivery_and_judgment () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta ~board_interests:["research"] ~mention_targets:["reader-alias"] config "reader" in
  let outsider = keeper_meta ~board_interests:["research"] config "outsider" in
  register config reader;
  register config outsider;
  let post = get_created (Board_dispatch.create_post ~author:"writer"
    ~content:"@reader-alias research secret" ~visibility:Board.Direct ~post_kind:Board.Human_post ()) in
  let signal = signal ~post_id:(Board.Post_id.to_string post.id) ~author:"writer"
      ~title:post.title ~content:post.body in
  List.iter (fun audience ->
    check bool "a nonreader cannot receive or judge a private signal" true
      (match Keeper_board_audience.route_for_keeper ~audience ~meta:outsider ~signal with
       | Keeper_world_observation_board_signal.Available Keeper_board_audience.Ignore -> true
       | Keeper_world_observation_board_signal.Available _
       | Keeper_world_observation_board_signal.Unavailable _ -> false))
    [Keeper_board_audience.Broadcast; Discoverable; Targets [Option.get (Keeper_identity.Keeper_id.of_string "outsider")]];
  check bool "the recipient's declared alias still receives the post" true
    (match Keeper_board_audience.route_for_keeper
       ~audience:(Targets [Option.get (Keeper_identity.Keeper_id.of_string "reader-alias")]) ~meta:reader ~signal with
     | Keeper_world_observation_board_signal.Available (Keeper_board_audience.Deliver _) -> true
     | Keeper_world_observation_board_signal.Available _
     | Keeper_world_observation_board_signal.Unavailable _ -> false);
  let addressed : Board_dispatch.addressed_board_signal = {signal; audience=Board.Discoverable} in
  KKS.wakeup_relevant_keeper_for_board_signal ~config addressed;
  check int "a forced discoverable signal creates no nonreader candidate" 0 (attention_count config outsider.name);
  let retained = KBAC.of_board_signal ~meta:outsider ~author:KBAC.Human_author ~recorded_at:post.created_at addressed in
  check bool "a retained Direct candidate never invokes semantic judgment" true
    (match KBAC.candidate_parent_visibility_filter retained with
     | Ok KBAC.Skip_non_discoverable_comment -> true
     | Ok KBAC.Keep_discoverable_comment | Error _ -> false)
;;

let test_initialized_lane_uses_owner_cursor () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta ~board_interests:[ "research" ] config "discoverablelane" in
  register config meta;
  ignore
    (persist_discoverable
       (signal
          ~post_id:"cursor-baseline"
          ~author:meta.name
          ~title:"cursor baseline"
          ~content:"establish a non-empty cursor"));
  ignore
    (Keeper_world_observation.collect_board_events
       ~base_path:config.base_path
       ~meta);
  let addressed =
    persist_discoverable
      (signal
         ~post_id:"discoverable"
         ~author:"external-author"
         ~title:"unaddressed research"
         ~content:"new evidence without an explicit recipient")
  in
  KKS.wakeup_relevant_keeper_for_board_signal ~config addressed;
  check int "producer candidate count" 0 (attention_count config meta.name);
  check int "direct queue count" 0 (queue_length config meta.name);
  let scan =
    Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta
  in
  check int "judgment-only replay queues nothing" 0 (queue_length config meta.name);
  check int "owner cursor post count" 1 scan.posts_after_cursor;
  check int "owner cursor mention count" 0 scan.mentions;
  check int "owner cursor candidate count" 1 (attention_count config meta.name)
;;

let test_zero_cursor_lane_keeps_producer_fallback () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta ~board_interests:[ "research" ] config "firstcursorlane" in
  register config meta;
  let addressed =
    persist_discoverable
      (signal
         ~post_id:"before-first-cursor"
         ~author:"external-author"
         ~title:"startup evidence"
         ~content:"persist before the owner cursor initializes")
  in
  KKS.wakeup_relevant_keeper_for_board_signal ~config addressed;
  check int "fallback candidate count" 1 (attention_count config meta.name);
  let scan =
    Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta
  in
  check int "first cursor post delta" 0 scan.posts_after_cursor;
  check int "first cursor mention delta" 0 scan.mentions;
  check int "preserved fallback candidate" 1 (attention_count config meta.name)
;;

let test_no_interests_skips_producer_and_owner_judgment () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta config "uninterestedlane" in
  register config meta;
  let publish post_id =
    let addressed =
      persist_discoverable
        (signal ~post_id ~author:"external-author" ~title:"research"
           ~content:"new evidence without an explicit recipient")
    in
    KKS.wakeup_relevant_keeper_for_board_signal ~config addressed;
    check int "producer does not judge without interests" 0
      (attention_count config meta.name);
    ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
    check int "owner does not judge without interests" 0
      (attention_count config meta.name);
    check int "no direct queue delivery" 0 (queue_length config meta.name)
  in
  publish "before-first-cursor";
  publish "after-first-cursor"
;;

let test_replayed_comment_discovery_respects_parent_visibility () =
  Eio_main.run @@ fun _env ->
  List.iter
    (fun (label, visibility, expected_candidates) ->
       let alias_declared = ref false in
       let recipient_lookup =
         Recipient_lookup.make (fun candidate ->
           let name = Recipient_lookup.Candidate.to_string candidate in
           if String.equal name "latealias" && not !alias_declared
           then Ok None
           else Ok (Result.to_option (Board.Agent_id.parse name))) in
       with_temp_workspace ~recipient_lookup @@ fun config ->
       let meta = keeper_meta ~board_interests:[ "research" ] config "replaylane" in
       register config meta;
       let poster = keeper_meta config "thread-author" in
       register config poster;
       Keeper_registry.set_board_cursor ~base_path:config.base_path meta.name 1.0 None;
       Keeper_registry.set_board_cursor ~base_path:config.base_path poster.name 1.0 None;
       (* All posts have a different explicit recipient, so only the unaddressed
          comment can produce a candidate for this lane. *)
       let post =
         match Board_dispatch.create_post
                 ~author:"thread-author" ~title:"thread"
                 ~content:"@thread-owner discussion" ~visibility
                 ~post_kind:Board.Human_post () with
         | Ok post -> post
         | Error error -> fail (Board.Post_publication_failure.to_string error) in
       let post_id = Board.Post_id.to_string post.id in
       let comment =
         match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"comment-author"
                 ~content:"@latealias new research" () with
         | Ok comment -> comment
         | Error error -> fail (Board.show_board_error error) in
       check bool (label ^ ": unresolved name stored as thread audience") true
         (comment.audience = Some Board.Thread_participants);
       alias_declared := true;
       let meta = keeper_meta ~board_interests:[ "research" ]
           ~mention_targets:[ "latealias" ] config "replaylane" in
       check (list string) (label ^ ": alias registered before replay")
         [ "latealias" ] meta.mention_targets;
       let count_comment () =
         match KBAC.load_candidates ~base_path:config.base_path ~keeper_name:meta.name with
         | Error detail -> fail detail
         | Ok candidates ->
           List.filter (fun (candidate : KBAC.candidate) ->
             match candidate.signal.kind with
             | Board_dispatch.Board_comment_added identity ->
               String.equal (Board.Comment_id.to_string identity.comment_id)
                 (Board.Comment_id.to_string comment.id)
             | Board_dispatch.Board_post_created | Board_dispatch.Board_post_updated _
             | Board_dispatch.Board_reaction_changed _ | Board_dispatch.Board_vote_cast _ -> false)
             candidates
           |> List.length in
       let count_poster_reply () =
         match Keeper_registry_event_queue.snapshot_result
                 ~base_path:config.base_path poster.name with
         | Error detail -> fail detail
         | Ok queue ->
           Keeper_event_queue.to_list queue
           |> List.filter (fun (entry : Keeper_event_queue.stimulus) ->
             match entry.payload with
             | Keeper_event_queue.Board_signal
                 { kind = Keeper_event_queue.Comment_added identity; _ } ->
               String.equal identity.comment_id (Board.Comment_id.to_string comment.id)
             | Keeper_event_queue.Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
             | Schedule_due _ | Connector_attention _
             | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _
             | Task_cancelled _ | Workspace_message _ | Delegate_completed _
             | Composition_completed _ | Tool_result_ready _ | Check_run_finished _ | Fork_completed _
             | Task_outcome _ | Patchbay_event _ -> false)
           |> List.length in
       ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
       check int (label ^ ": replayed comment candidates") expected_candidates (count_comment ());
       check int (label ^ ": later alias does not directly receive replayed comment") 0
         (queue_length config meta.name);
       ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta:poster);
       check int (label ^ ": replayed comment reaches post author") 1 (count_poster_reply ());
       ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
       ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta:poster);
       check int (label ^ ": replay does not duplicate the candidate") expected_candidates (count_comment ());
       check int (label ^ ": replay does not duplicate the delivery") 1 (count_poster_reply ()))
    [ "public", Board.Public, 1
    ; "internal", Board.Internal, 1
    ; "unlisted", Board.Unlisted, 0
    ; "direct", Board.Direct, 0
    ]
;;

let test_initialized_cursor_receives_each_discoverable_edit () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta ~board_interests:["research"] config "editobserver" in
  register config meta;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"Original evidence"
    ~title:"Research" ~body:"Original evidence" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
  let _, cursor = Keeper_registry.get_board_cursor ~base_path:config.base_path meta.name in
  check (option string) "owner cursor is already initialized"
    (Some (Board.Post_id.to_string post.id)) cursor;
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let edit body = get (Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
    ~editor:"editor" ~title:"Research" ~body ~content:body ()) in
  ignore (edit "First unaddressed revision");
  check int "initialized cursor cannot suppress first edit" 1 (attention_count config meta.name);
  ignore (edit "Second unaddressed revision");
  check int "second edit has its own candidate" 2 (attention_count config meta.name);
  ignore (edit "Second unaddressed revision");
  check int "identical edit creates no duplicate candidate" 2 (attention_count config meta.name);
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
  check int "replayed edit converges to its live candidate" 2 (attention_count config meta.name);
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
  check int "next tick does not rejudge the edit" 2 (attention_count config meta.name);
  check int "discoverable edits still require judgment before direct delivery" 0
    (queue_length config meta.name)
;;

let test_live_comment_and_catchup_share_identity_after_title_edit () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta config "commentreader" in
  register config meta;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"body"
      ~title:"original title" ~body:"body" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let post_id = Board.Post_id.to_string post.id in
  let comment = get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"external"
      ~content:"@commentreader reply" ()) in
  check int "live comment is queued" 1 (queue_length config meta.name);
  ignore (get (Board_dispatch.update_post ~post_id ~editor:"editor"
      ~title:"changed title" ~body:"body" ~content:"body" ()));
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path meta.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "changed inherited title does not duplicate the same comment" 1
    (Keeper_event_queue.length queue);
  match Keeper_event_queue.to_list queue with
  | [{ payload = Keeper_event_queue.Board_signal
         {kind = Keeper_event_queue.Comment_added identity; title; _}; _ }] ->
    check string "producer comment identity remains" (Board.Comment_id.to_string comment.id)
      identity.comment_id;
    check string "first accepted payload remains unchanged" "original title" title
  | _ -> fail "expected the original queued comment"
;;

(* Inspect the admitted urgency after both producers observe an event. *)
let queued_urgencies config keeper_name =
  match
    Keeper_registry_event_queue.snapshot_result
      ~base_path:config.Workspace.base_path
      keeper_name
  with
  | Error detail -> fail detail
  | Ok queue ->
    Keeper_event_queue.to_list queue
    |> List.map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.urgency with
      | Keeper_event_queue.Immediate -> "immediate"
      | Keeper_event_queue.Normal -> "normal"
      | Keeper_event_queue.Low -> "low")
    |> List.sort String.compare
;;

let thread_with_cursor_at_head config ~author ~meta =
  let post = get_created (Board_dispatch.create_post ~author ~content:"body"
      ~title:"thread" ~body:"body" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.Workspace.base_path ~meta);
  Board.Post_id.to_string post.id
;;

let add_comment_returning_id ?parent_id ~post_id ~author content =
  match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
          ~post_id ~author ~content ?parent_id () with
  | Ok (comment : Board.comment) -> Board.Comment_id.to_string comment.id
  | Error error -> fail (Board.show_board_error error)
;;

let add_comment_by ~post_id ~author content =
  ignore (add_comment_returning_id ~post_id ~author content : string)
;;

let posts_met_by_cursor_read config meta =
  (Keeper_world_observation.collect_board_events ~base_path:config.Workspace.base_path ~meta)
    .posts_after_cursor
;;

(* Settle every pending row as one completed turn, as the heartbeat loop does
   after a successful turn. A projection that fails after the commit would
   leave the row in the transition outbox, where admission still finds it, so
   only a fully acked row counts as consumed. Returns the number of rows. *)
let complete_pending_turn config keeper_name =
  let base_path = config.Workspace.base_path in
  match Keeper_registry_event_queue.intake_selections_result ~base_path keeper_name with
  | Error detail -> fail detail
  | Ok selections ->
    List.iter
      (fun selection ->
         match
           Keeper_registry_event_queue.terminalize_pending_turn_completed_result
             ~base_path
             keeper_name
             ~applied_at:(Unix.gettimeofday ())
             ~selection
         with
         | Ok
             (Keeper_registry_event_queue.Turn_source_acked
                (Keeper_registry_event_queue.Acked _)) -> ()
         | Ok
             (Keeper_registry_event_queue.Turn_source_acked
                (Keeper_registry_event_queue.Already_acked _)) ->
           fail "the turn found its row already acked"
         | Ok
             (Keeper_registry_event_queue.Turn_source_acked
                (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ })) ->
           fail detail
         | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
           fail "the turn's row was withdrawn before it settled"
         | Error detail -> fail detail)
      selections;
    List.length selections
;;

let test_a_keeper_written_mention_is_queued_once () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta config "mentionreader" in
  register config reader;
  register config (keeper_meta config "mentionwriter");
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:reader in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  add_comment_by ~post_id ~author:"mentionwriter" "@mentionreader please look";
  check (list string) "the live hook queues a Keeper's mention for the tick" [ "normal" ]
    (queued_urgencies config reader.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config reader);
  check (list string) "the cursor read finds that row already present" [ "normal" ]
    (queued_urgencies config reader.name)
;;

let test_a_mention_stays_queued_once_after_its_writer_is_removed () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta config "mentionreader" in
  let writer = keeper_meta config "mentionwriter" in
  register config reader;
  register config writer;
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:reader in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  add_comment_by ~post_id ~author:writer.name "@mentionreader please look";
  check (list string) "live admission uses the Keeper's urgency" [ "normal" ]
    (queued_urgencies config reader.name);
  Keeper_registry.For_testing.unregister ~base_path:config.base_path writer.name;
  (match Keeper_meta_store.remove_snapshot config ~name:writer.name with
   | Ok () -> ()
   | Error detail -> fail detail);
  check int "catchup reads the same comment" 1 (posts_met_by_cursor_read config reader);
  check (list string) "catchup keeps the admitted row and its urgency" [ "normal" ]
    (queued_urgencies config reader.name)
;;

let test_a_reply_on_a_keepers_own_post_is_queued_once () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  add_comment_by ~post_id ~author:"external" "an answer without a mention";
  check (list string) "the live hook queues a person's reply to wake at once" [ "immediate" ]
    (queued_urgencies config owner.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check (list string) "the cursor read finds that row already present" [ "immediate" ]
    (queued_urgencies config owner.name)
;;

(* The live hook queues a reply and a turn consumes the row before the cursor
   read reaches that comment. The queue no longer holds the event, so the
   cursor read must not queue it a second time. *)
let test_a_live_row_consumed_before_the_cursor_read_is_not_queued_again () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  add_comment_by ~post_id ~author:"external" "an answer without a mention";
  check int "the live hook queues the reply" 1 (queue_length config owner.name);
  check int "a completed turn consumes that row" 1 (complete_pending_turn config owner.name);
  check int "the consumed row leaves the queue" 0 (queue_length config owner.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check int "the cursor read does not queue the consumed reply again" 0
    (queue_length config owner.name)
;;

(* The store reads a post id without the blanks around it, so the comment is
   written whatever they are. The live row and the cursor read have to name the
   post alike, or the cursor read queues the same reply a second time. *)
let test_a_post_id_with_a_newline_queues_its_comment_once () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  add_comment_by ~post_id:(post_id ^ "\n") ~author:"external" "an answer without a mention";
  check int "the live hook queues the reply" 1 (queue_length config owner.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check int "the cursor read finds that row already present" 1
    (queue_length config owner.name)
;;

(* A live enqueue the Keeper refuses leaves no row. The cursor read is then the
   only producer, and it must deliver the event. The refusal is a shutdown
   reservation, which the hook meets as [Stimulus_shutdown_reserved]. *)
let test_a_refused_live_enqueue_is_delivered_by_the_cursor_read () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path:config.base_path
       ~keeper_name:owner.name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "a fresh Keeper is already shutdown-fenced");
  add_comment_by ~post_id ~author:"external" "an answer without a mention";
  check int "the refused live enqueue leaves no row" 0 (queue_length config owner.name);
  (match
     Keeper_shutdown_intake_fence.rollback_shutdown
       ~base_path:config.base_path
       ~keeper_name:owner.name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Rolled_back -> ()
   | Keeper_shutdown_intake_fence.Not_reserved
   | Keeper_shutdown_intake_fence.Reserved_by_other _ ->
     fail "the shutdown reservation did not roll back");
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check int "the cursor read delivers what the live hook could not" 1
    (queue_length config owner.name)
;;

(* One cursor read delivers a reply, then fails on a later post, so the cursor
   stays before the reply. A turn consumes the row. The next read starts from
   the same cursor and meets the reply again. The failure is a directory in
   the place of the Keeper's attention ledger file, which the later post needs. *)
let test_a_read_that_fails_after_a_delivery_does_not_queue_it_again () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let base_path = config.base_path in
  let owner = keeper_meta ~board_interests:[ "research" ] config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  add_comment_by ~post_id ~author:"external" "an answer without a mention";
  ignore
    (get_created
       (Board_dispatch.create_post ~author:"external-author" ~content:"new evidence"
          ~title:"unaddressed research" ~body:"new evidence" ~visibility:Board.Internal
          ~post_kind:Board.Human_post ()));
  let cursor_before = Keeper_registry.get_board_cursor ~base_path owner.name in
  let ledger = KBAC.ledger_path ~base_path ~keeper_name:owner.name in
  Fs_compat.mkdir_p ledger;
  (match Keeper_world_observation.collect_board_events ~base_path ~meta:owner with
   | exception KBAC.Candidate_unavailable _ -> ()
   | _ -> fail "the read did not fail on the later post");
  Fs_compat.remove_tree ledger;
  check bool "the failed read left the cursor before the reply" true
    (cursor_before = Keeper_registry.get_board_cursor ~base_path owner.name);
  check int "the failed read delivered the reply" 1 (queue_length config owner.name);
  check int "a completed turn consumes that row" 1 (complete_pending_turn config owner.name);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:owner);
  check int "the next read does not queue the consumed reply again" 0
    (queue_length config owner.name)
;;

(* No live hook here: the cursor read is the only producer. The first writer
   has stored metadata and no registry row, as a Keeper that stopped after it
   wrote. *)
let test_catchup_alone_reads_who_wrote () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta config "mentionreader" in
  register config reader;
  ignore (keeper_meta config "storedwriter" : Keeper_meta_contract.keeper_meta);
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:reader in
  add_comment_by ~post_id ~author:"storedwriter" "@mentionreader from a stopped Keeper";
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta:reader);
  check (list string) "a stored Keeper's mention waits for the tick" [ "normal" ]
    (queued_urgencies config reader.name);
  add_comment_by ~post_id ~author:"external" "@mentionreader from a person";
  ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta:reader);
  check (list string) "a person's mention wakes at once" [ "immediate"; "normal" ]
    (queued_urgencies config reader.name)
;;

(* The live hook meets the event while the posts source cannot be read. It
   cannot route, so it retains the event instead of delivering it. The source
   is read again before this returns, by the read a Board operation runs when
   its posts observation is stale: the posts file is a snapshot that can
   predate the comment, and that read restores each post's activity time from
   its comments, which is what puts the post after the cursor. *)
let with_posts_source_away_during_the_live_hook config f =
  let store = Board.global () in
  let posts = Board.persist_path store in
  let held = posts ^ ".test-held" in
  (* The dispatcher logs and drops what a hook raises, so the hook records
     what it saw and the check runs after [f]. *)
  let read_while_away = ref false in
  Fun.protect
    ~finally:(fun () ->
      Board_dispatch.set_board_signal_hook (fun _ -> ());
      if Sys.file_exists held then Unix.rename held posts)
    (fun () ->
       Board_dispatch.set_board_signal_hook (fun addressed ->
         if Sys.file_exists posts then Unix.rename posts held;
         (match Masc_board_handlers.Board_votes_json.load_persisted_posts store with
          | Error _ -> ()
          | Ok _ -> read_while_away := true);
         KKS.wakeup_relevant_keeper_for_board_signal ~config addressed);
       f ();
       Board_dispatch.set_board_signal_hook (fun _ -> ());
       check bool "the posts source was unreadable while its file was away" false
         !read_while_away;
       Unix.rename held posts;
       match Board.reobserve_posts store with
       | Ok () -> ()
       | Error error -> fail (Board.show_board_error error))
;;

let queued_payload_kinds config keeper_name =
  match
    Keeper_registry_event_queue.snapshot_result
      ~base_path:config.Workspace.base_path
      keeper_name
  with
  | Error detail -> fail detail
  | Ok queue ->
    Keeper_event_queue.to_list queue
    |> List.map (fun (stimulus : Keeper_event_queue.stimulus) ->
      match stimulus.payload with
      | Keeper_event_queue.Board_routing_pending _ -> "routing pending"
      | Keeper_event_queue.Board_signal _ -> "delivered"
      | Keeper_event_queue.Board_attention _ | Bootstrap
      | Schedule_due _ | Connector_attention _ | Hitl_resolved _ | Ask_answered _
      | Tool_result_ready _ | Completion_authority_rejected _ | Task_outcome _
      | Task_cancelled _ | Workspace_message _ | Delegate_completed _
      | Composition_completed _ | Check_run_finished _ | Fork_completed _ | Patchbay_event _ -> "other")
;;

(* A retained route and the delivered row are one queue identity. The retained
   row carries the urgency the delivery will have, so the cursor read that
   later routes the same event finds it already queued. *)
let test_a_retained_keeper_mention_is_the_row_the_cursor_read_finds () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta config "mentionreader" in
  register config reader;
  register config (keeper_meta config "mentionwriter");
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:reader in
  with_posts_source_away_during_the_live_hook config (fun () ->
    add_comment_by ~post_id ~author:"mentionwriter" "@mentionreader please look");
  check (list string) "the live hook retains the route" [ "routing pending" ]
    (queued_payload_kinds config reader.name);
  check (list string) "a Keeper's mention is retained for the tick" [ "normal" ]
    (queued_urgencies config reader.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config reader);
  check (list string) "the cursor read finds the retained row already present" [ "normal" ]
    (queued_urgencies config reader.name)
;;

let test_a_retained_reply_from_a_person_is_the_row_the_cursor_read_finds () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  with_posts_source_away_during_the_live_hook config (fun () ->
    add_comment_by ~post_id ~author:"external" "an answer without a mention");
  check (list string) "the live hook retains the route" [ "routing pending" ]
    (queued_payload_kinds config owner.name);
  check (list string) "a person's reply is retained to wake at once" [ "immediate" ]
    (queued_urgencies config owner.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check (list string) "the cursor read finds the retained row already present" [ "immediate" ]
    (queued_urgencies config owner.name)
;;

(* A reply to a Keeper's own comment is delivered for another reason than a
   comment on its post. The retained row is built before the route can say
   which of the two it is, so this is the row that would split if the two
   reasons ever took different rows of the wake table. *)
let test_a_retained_reply_to_a_keepers_comment_is_the_row_the_cursor_read_finds () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let commenter = keeper_meta config "threadcommenter" in
  register config commenter;
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:commenter in
  let own_comment =
    add_comment_returning_id ~post_id ~author:"threadcommenter" "a remark of its own"
  in
  ignore (posts_met_by_cursor_read config commenter : int);
  check (list string) "its own comment queues nothing for it" []
    (queued_urgencies config commenter.name);
  with_posts_source_away_during_the_live_hook config (fun () ->
    ignore
      (add_comment_returning_id ~parent_id:own_comment ~post_id ~author:"external"
         "an answer to that remark"
       : string));
  check (list string) "the live hook retains the route" [ "routing pending" ]
    (queued_payload_kinds config commenter.name);
  check (list string) "a person's reply to its comment is retained to wake at once"
    [ "immediate" ]
    (queued_urgencies config commenter.name);
  check int "the cursor read meets the commented post" 1
    (posts_met_by_cursor_read config commenter);
  check (list string) "the cursor read finds the retained row already present"
    [ "immediate" ]
    (queued_urgencies config commenter.name)
;;

(* No live hook here either. The retained-row tests above end with one row
   whether the cursor read found the retained row or passed the comment by.
   These run the cursor read with nothing retained, so the one row is the
   read's own delivery, at the urgency the retained row carries above. *)
let test_the_cursor_read_alone_delivers_a_persons_reply_on_a_keepers_post () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let owner = keeper_meta config "postowner" in
  register config owner;
  let post_id = thread_with_cursor_at_head config ~author:"postowner" ~meta:owner in
  add_comment_by ~post_id ~author:"external" "an answer without a mention";
  check (list string) "nothing is queued before the cursor read" []
    (queued_payload_kinds config owner.name);
  check int "the cursor read meets the commented post" 1 (posts_met_by_cursor_read config owner);
  check (list string) "the cursor read delivers the reply" [ "delivered" ]
    (queued_payload_kinds config owner.name);
  check (list string) "at the urgency its retained row carries" [ "immediate" ]
    (queued_urgencies config owner.name)
;;

let test_the_cursor_read_alone_delivers_a_persons_reply_to_a_keepers_comment () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let commenter = keeper_meta config "threadcommenter" in
  register config commenter;
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:commenter in
  let own_comment =
    add_comment_returning_id ~post_id ~author:"threadcommenter" "a remark of its own"
  in
  ignore (posts_met_by_cursor_read config commenter : int);
  check (list string) "its own comment queues nothing for it" []
    (queued_payload_kinds config commenter.name);
  ignore
    (add_comment_returning_id ~parent_id:own_comment ~post_id ~author:"external"
       "an answer to that remark"
     : string);
  check (list string) "nothing is queued before the cursor read" []
    (queued_payload_kinds config commenter.name);
  check int "the cursor read meets the commented post" 1
    (posts_met_by_cursor_read config commenter);
  check (list string) "the cursor read delivers the reply" [ "delivered" ]
    (queued_payload_kinds config commenter.name);
  check (list string) "at the urgency its retained row carries" [ "immediate" ]
    (queued_urgencies config commenter.name)
;;

(* Listing a directory needs its read bit; reaching a path inside needs only
   the search bit. With the read bit off the stored Keeper names cannot be
   listed while each lane's queue still reads and writes. A superuser reads
   the directory anyway. *)
let test_an_unlistable_keeper_store_keeps_the_cursor () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let reader = keeper_meta config "mentionreader" in
  register config reader;
  let post_id = thread_with_cursor_at_head config ~author:"editor" ~meta:reader in
  add_comment_by ~post_id ~author:"external" "@mentionreader from a person";
  let keepers = Workspace.keepers_runtime_dir config in
  let listable = (Unix.stat keepers).Unix.st_perm in
  Fun.protect
    ~finally:(fun () -> Unix.chmod keepers listable)
    (fun () ->
       Unix.chmod keepers 0o300;
       check int "the cursor read meets the commented post" 1
         (posts_met_by_cursor_read config reader));
  check (list string) "who wrote it could not be read, so nothing was queued" []
    (queued_urgencies config reader.name);
  check int "the cursor stayed before that post" 1 (posts_met_by_cursor_read config reader);
  check (list string) "the mention is queued once the names read" [ "immediate" ]
    (queued_urgencies config reader.name)
;;

let test_queued_creation_keeps_content_and_audience_after_edit () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let alice = keeper_meta config "alice" in
  let bob = keeper_meta config "bob" in
  register config alice;
  register config bob;
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let original_body = "@alice original private content" in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:original_body
    ~title:"Original title" ~body:original_body ~visibility:Board.Direct
    ~post_kind:Board.Human_post ()) in
  check int "creation is queued for alice" 1 (queue_length config alice.name);
  let post_id = Board.Post_id.to_string post.id in
  let revised_body = "@alice revised private content" in
  (match Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
    ~editor:"editor" ~title:"Revised title" ~body:revised_body ~content:revised_body () with
   | Ok _ -> ()
   | Error error -> fail (Board.show_board_error error));
  check int "the existing reader receives the revision" 2 (queue_length config alice.name);
  check int "an edit does not grant readership to bob" 0 (queue_length config bob.name);
  (match Board_dispatch.update_post ~post_id ~editor:"editor"
      ~title:"Rejected title" ~body:"@bob changed readers" ~content:"@bob changed readers" () with
   | Ok _ -> fail "Direct edit changed its stored readers"
   | Error error ->
     match error with
     | Board.Validation_error _ -> ()
     | Board.Invalid_id _ | Post_not_found _ | Comment_not_found _ | Io_error _
     | Already_voted _ | Already_exists _ | Unauthorized _ | Recipient_lookup_failed _ ->
       fail (Board.show_board_error error));
  check int "refused reader change creates no extra notification" 2
    (queue_length config alice.name);
  check int "refused reader change does not notify bob" 0 (queue_length config bob.name);
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok stored -> check string "refused reader change preserves the applied revision"
       revised_body stored.body
   | Error error -> fail (Board.show_board_error error));
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path alice.name with
    | Ok queue -> queue | Error detail -> fail detail in
  let event = match Keeper_event_queue.to_list queue with
    | stimulus :: _ ->
      (match Keeper_world_observation.pending_board_event_of_stimulus
        ~base_path:config.base_path ~meta:bob stimulus with
       | Ok None -> ()
       | Ok (Some _) -> fail "an old Direct stimulus exposed content to a nonreader"
       | Error unavailable ->
         fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable));
      (match Keeper_world_observation.pending_board_event_of_stimulus
        ~base_path:config.base_path ~meta:alice stimulus with
       | Ok (Some event) -> event
       | Ok None -> fail "queued creation disappeared from projection"
       | Error unavailable ->
         fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable))
    | [] -> fail "expected the queued creation for alice" in
  check bool "projection remains a typed creation" true
    (event.Keeper_world_observation.event_kind
     = Keeper_world_observation.(Board_post_created Addressed));
  check string "creation keeps its original title" post.title (Option.get event.title);
  check string "creation keeps its original body" original_body (Option.get event.preview);
  check (float 0.) "creation keeps its original time" post.created_at event.updated_at;
  check bool "creation still explicitly mentions alice" true event.explicit_mention;
  check (list string) "creation keeps alice as the only matched target" [ "alice" ]
    event.matched_targets
;;

let test_thread_activity_does_not_project_unbound_parent_content () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let alice = keeper_meta config "alice" in
  let bob = keeper_meta config "bob" in
  let carol = keeper_meta config "carol" in
  register config alice;
  register config bob;
  register config carol;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let original_body = "@alice @peer private original" in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:original_body
    ~title:"Private parent" ~body:original_body ~visibility:Board.Direct
    ~hearth:"private-hearth" ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let own_comment = get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"alice" ~content:"Earlier comment" ()) in
  let own_comment_id = Board.Comment_id.to_string own_comment.id in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let reply = get (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"peer" ~parent_id:own_comment_id
    ~content:"@alice a reply" ()) in
  ignore (get (Board_dispatch.vote_comment ~reader:Masc_board_handlers.Board_access.Operator ~voter:"peer" ~comment_id:own_comment_id ~direction:Board.Up));
  ignore (get (Board_dispatch.toggle_reaction ~reader:(Masc_board_handlers.Board_access.named "peer")
    ~target_type:Board.Reaction_comment ~target_id:own_comment_id ~user_id:"peer" ~emoji:"👍"));
  (match Board_dispatch.update_post ~post_id ~editor:"editor"
    ~title:"Private revision" ~body:"@carol private revision" ~content:"@carol private revision" () with
   | Ok _ -> fail "a thread edit changed Direct readers"
   | Error error ->
     match error with
     | Board.Validation_error _ -> ()
     | Board.Invalid_id _ | Post_not_found _ | Comment_not_found _ | Io_error _
     | Already_voted _ | Already_exists _ | Unauthorized _ | Recipient_lookup_failed _ ->
       fail (Board.show_board_error error));
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok stored -> check string "refused reader change preserves the original thread"
       original_body stored.body
   | Error error -> fail (Board.show_board_error error));
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path alice.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "comment, vote and reaction remain queued for alice" 3 (Keeper_event_queue.length queue);
  check int "a nonreader receives no thread activity" 0 (queue_length config bob.name);
  check int "a refused new reader receives no revision" 0 (queue_length config carol.name);
  List.iter (fun stimulus ->
    match Keeper_world_observation.pending_board_event_of_stimulus
        ~base_path:config.base_path ~meta:bob stimulus with
    | Ok None -> ()
    | Ok (Some _) -> fail "a retained Direct thread signal exposed a nonreader's activity"
    | Error unavailable -> fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable))
    (Keeper_event_queue.to_list queue);
  let events = Keeper_event_queue.to_list queue |> List.map (fun stimulus ->
    match Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path ~meta:alice stimulus with
    | Ok (Some event) -> event
    | Ok None -> fail "queued thread activity disappeared from projection"
    | Error unavailable -> fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable)) in
  let rows = events |> List.map (fun event ->
    check (option string) "unbound parent title is absent" None event.Keeper_world_observation.title;
    check (option string) "unbound parent hearth is absent" None event.hearth;
    let fields = Keeper_unified_prompt.For_testing.board_event_fields event in
    check bool "the prompt omits unbound parent content" false
      (List.mem_assoc "title" fields || List.mem_assoc "hearth" fields
       || List.exists (fun (_, value) -> String.equal value original_body) fields);
    fields) in
  let row key = match List.find_opt (List.mem_assoc key) rows with
    | Some fields -> fields | None -> fail ("missing event field " ^ key) in
  let comment = row "comment_id" in
  check string "the reply identity remains available" (Board.Comment_id.to_string reply.id)
    (List.assoc "comment_id" comment);
  check string "the parent comment identity remains available" own_comment_id
    (List.assoc "parent_comment_id" comment);
  check (option string) "the comment's row holds the comment's own words" (Some "@alice a reply")
    (List.assoc_opt "content" comment);
  let vote = row "vote" in
  check string "the vote keeps its target" ("comment:" ^ own_comment_id) (List.assoc "target" vote);
  check (option string) "a vote has no words" None (List.assoc_opt "content" vote);
  let reaction = row "reaction" in
  check string "the reaction keeps its target" ("comment:" ^ own_comment_id) (List.assoc "target" reaction);
  check (option string) "a reaction has no words" None (List.assoc_opt "content" reaction)
;;

let test_queued_edits_keep_their_captured_content () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta config "editreader" in
  register config meta;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"Original evidence"
    ~title:"Original title" ~body:"Original evidence" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let edit title body = get (Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
    ~editor:"editor" ~title ~body ~content:body ()) in
  let first = edit "First title" "@editreader first captured body" in
  let second = edit "Second title" "@editreader second captured body" in
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path meta.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "both explicitly addressed edits are durable before consumption" 2
    (Keeper_event_queue.length queue);
  let events = Keeper_event_queue.to_list queue |> List.map (fun stimulus ->
    match Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path ~meta stimulus with
    | Ok (Some event) -> event
    | Ok None -> fail "queued edit disappeared from projection"
    | Error _ -> fail "queued edit could not read its Board source") in
  check (list string) "queued titles keep A then B rather than rereading latest B"
    [first.title; second.title] (List.map (fun event -> (Option.get event.Keeper_world_observation.title)) events);
  check (list string) "queued bodies keep A then B rather than rereading latest B"
    [first.body; second.body] (List.map (fun event -> (Option.get event.Keeper_world_observation.preview)) events);
  check (list (float 0.)) "each projection carries its own persisted content time"
    [first.content_updated_at; second.content_updated_at]
    (List.map (fun event -> event.Keeper_world_observation.updated_at) events);
  List.iter (fun event -> check bool "projection remains a typed edit" true
    (event.Keeper_world_observation.event_kind
       = Keeper_world_observation.(Board_post_updated Addressed))) events
;;

let test_queued_edits_keep_their_recorded_audience () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta =
    keeper_meta ~mention_targets:[ "alice-alias"; "bob-alias" ] config "multireader"
  in
  register config meta;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"Original evidence"
    ~title:"Original title" ~body:"Original evidence" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let edit title body = get (Board_dispatch.update_post ~post_id:(Board.Post_id.to_string post.id)
    ~editor:"editor" ~title ~body ~content:body ()) in
  let _first = edit "First title" "@alice-alias first addressed body" in
  let _second = edit "Second title" "@bob-alias second addressed body" in
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path meta.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "both addressed edits are durable before consumption" 2
    (Keeper_event_queue.length queue);
  let events = Keeper_event_queue.to_list queue |> List.map (fun stimulus ->
    match Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path ~meta stimulus with
    | Ok (Some event) -> event
    | Ok None -> fail "queued edit disappeared from projection"
    | Error unavailable ->
      fail ("queued edit could not read its Board source: "
        ^ Keeper_world_observation_board_signal.unavailable_to_string unavailable)) in
  (match events with
   | [ first_event; second_event ] ->
     check bool "first edit still explicitly mentions its own target" true
       first_event.Keeper_world_observation.explicit_mention;
     check (list string) "first edit matches alice alias only" [ "alice-alias" ]
       first_event.Keeper_world_observation.matched_targets;
     check bool "second edit still explicitly mentions its own target" true
       second_event.Keeper_world_observation.explicit_mention;
     check (list string) "second edit matches bob alias only" [ "bob-alias" ]
       second_event.Keeper_world_observation.matched_targets
   | _ -> fail "expected two queued edit projections in order")
;;

let test_queued_edit_keeps_audience_across_late_alias () =
  Eio_main.run @@ fun _env ->
  let alias_declared = ref false in
  let recipient_lookup =
    Recipient_lookup.make (fun candidate ->
      let name = Recipient_lookup.Candidate.to_string candidate in
      if String.equal name "latealias" && not !alias_declared
      then Ok None
      else Ok (Result.to_option (Board.Agent_id.parse name))) in
  with_temp_workspace ~recipient_lookup @@ fun config ->
  let meta = keeper_meta config "alice" in
  register config meta;
  let late_meta = keeper_meta config "latealias" in
  register config late_meta;
  let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
  let post = get_created (Board_dispatch.create_post ~author:"editor" ~content:"Original evidence"
    ~title:"Original title" ~body:"Original evidence" ~visibility:Board.Internal ~post_kind:Board.Human_post ()) in
  Board_dispatch.set_board_signal_hook (KKS.wakeup_relevant_keeper_for_board_signal ~config);
  let post_id = Board.Post_id.to_string post.id in
  let _first = get (Board_dispatch.update_post ~post_id ~editor:"editor"
    ~title:"First title" ~body:"@alice first addressed body" ~content:"@alice first addressed body" ()) in
  check int "first edit reaches alice before the late alias exists" 1
    (queue_length config meta.name);
  alias_declared := true;
  let _second = get (Board_dispatch.update_post ~post_id ~editor:"editor"
    ~title:"Second title" ~body:"@latealias second addressed body" ~content:"@latealias second addressed body" ()) in
  check int "second edit reaches the late alias lane" 1
    (queue_length config late_meta.name);
  let queue = match Keeper_registry_event_queue.snapshot_result ~base_path:config.base_path meta.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "alice still holds only her own edit" 1 (Keeper_event_queue.length queue);
  let event = match Keeper_event_queue.to_list queue with
    | [ stimulus ] ->
      (match Keeper_world_observation.pending_board_event_of_stimulus ~base_path:config.base_path ~meta stimulus with
       | Ok (Some event) -> event
       | Ok None -> fail "queued edit disappeared from projection"
       | Error unavailable ->
         fail ("queued edit could not read its Board source: "
           ^ Keeper_world_observation_board_signal.unavailable_to_string unavailable))
    | _ -> fail "expected one queued edit for alice" in
  check bool "first edit still explicitly mentions alice after the later edit" true
    event.Keeper_world_observation.explicit_mention;
  check (list string) "first edit still matches alice only" [ "alice" ]
    event.Keeper_world_observation.matched_targets
;;

let test_existing_durable_comment_candidates_respect_parent_visibility () =
  Eio_main.run @@ fun _env ->
  List.iter
    (fun (label, visibility, expected_delivery) ->
       with_temp_workspace @@ fun config ->
       let meta = keeper_meta ~board_interests:[ "research" ] config "durablelane" in
       register config meta;
       let get = function Ok value -> value | Error error -> fail (Board.show_board_error error) in
       let post =
         get_created
           (Board_dispatch.create_post
              ~author:"thread-author"
              ~title:"thread"
              ~content:"@thread-owner discussion"
              ~visibility
              ~post_kind:Board.Human_post
              ())
       in
       let post_id = Board.Post_id.to_string post.id in
       let comment =
         get
           (Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator
              ~post_id
              ~author:"comment-author"
              ~content:"unaddressed research comment"
              ())
       in
       let comment_signal : Board_dispatch.board_signal =
         { kind =
             Board_dispatch.Board_comment_added
               { comment_id = comment.id; parent_id = comment.parent_id }
         ; post_id
         ; author = "comment-author"
         ; title = post.title
         ; content = comment.content
         ; hearth = post.hearth
         ; updated_at = Some comment.created_at
         }
       in
       let addressed_comment : Board_dispatch.addressed_board_signal =
         { signal = comment_signal; audience = Board.Thread_participants }
       in
       let candidate = KBAC.of_board_signal ~meta ~author:KBAC.Human_author ~recorded_at:comment.created_at addressed_comment in
       let persisted =
         match KBAC.record ~base_path:config.base_path candidate with
         | KBAC.Recorded persisted | KBAC.Duplicate persisted -> persisted
         | KBAC.Record_error detail -> fail detail
       in
       let minted_roots =
         match
           Keeper_board_attention_partition.ensure_roots
             ~base_path:config.base_path
             ~keeper_name:meta.name
             [ persisted ]
         with
         | Ok count -> count
         | Error detail -> fail detail
       in
       check int (label ^ ": pending partition root gate") expected_delivery minted_roots;
       let relevant_judgment : KBAC.judgment =
         { verdict =
             { decision = Keeper_board_attention_judgment.Relevant
             ; rationale = "matches research interest"
             }
         ; slot_id = "slot-1"
         ; source = KBAC.Cli_lane_slot
         ; judged_at = comment.created_at +. 1.0
         }
       in
       let delivered =
         match
           KBAC.apply_judgment_and_deliver
             ~base_path:config.base_path
             ~keeper_name:meta.name
             ~candidate_id:persisted.candidate_id
             ~judgment:relevant_judgment
         with
         | Ok (KBAC.Delivered delivered) -> delivered
         | Ok KBAC.Candidate_absent -> fail "expected persisted candidate to remain present"
         | Ok (KBAC.Delivery_held failure) -> fail failure.detail
         | Ok (KBAC.Candidate_unreadable _) -> fail "expected persisted candidate to remain readable"
         | Ok (KBAC.Judgment_conflict _) -> fail "the fixture candidate already records another judgment"
         | Error detail -> fail detail
       in
       (match delivered.status, expected_delivery with
        | KBAC.Consumed { resolution = KBAC.Judged_and_delivered { delivery = KBAC.Enqueued_to_keeper_lane; _ }; _ }, 1 -> ()
        | KBAC.Consumed { resolution = KBAC.Judged_and_delivered { delivery = KBAC.Not_relevant; _ }; _ }, 0 -> ()
        | _ -> fail (label ^ ": unexpected durable candidate consumption outcome"));
       check int (label ^ ": durable candidate queue delivery") expected_delivery
         (queue_length config meta.name);
       let attention_stimulus : Keeper_event_queue.stimulus =
         { post_id
         ; urgency = Keeper_event_queue.Normal
         ; arrived_at = comment.created_at +. 2.0
         ; payload =
             Keeper_event_queue.Board_attention
               { candidate_id = persisted.candidate_id
               ; signal =
                   Keeper_world_observation_board_signal.board_stimulus_of_board_signal
                     addressed_comment
               ; admission = Keeper_event_queue.Judged_relevant
               }
         }
       in
       (* RFC board-attention-failure-reaches-the-keeper D2: a judged event
          becomes a Board row marked Judged_relevant, and a failure fact one
          marked Unjudged. Both keep the parent's visibility rule. *)
       List.iter
         (fun (admission, expected_mark) ->
            let stimulus =
              { attention_stimulus with
                payload =
                  Keeper_event_queue.Board_attention
                    { candidate_id = persisted.candidate_id
                    ; signal =
                        Keeper_world_observation_board_signal.board_stimulus_of_board_signal
                          addressed_comment
                    ; admission
                    }
              }
            in
            match
              Keeper_world_observation.pending_board_event_of_stimulus
                ~base_path:config.base_path
                ~meta
                stimulus
            with
            | Ok
                (Some
                   { Keeper_world_observation.event_kind =
                       Keeper_world_observation.Board_comment_added (mark, _)
                   ; _
                   })
              when expected_delivery = 1 && mark = expected_mark -> ()
            | Ok None when expected_delivery = 0 -> ()
            | Ok _ -> fail (label ^ ": unexpected stimulus intake visibility or mark")
            | Error unavailable ->
              fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable))
         [ Keeper_event_queue.Judged_relevant, Keeper_world_observation.Judged_relevant
         ; Keeper_event_queue.Judgment_failed, Keeper_world_observation.Unjudged
         ])
    [ "public", Board.Public, 1
    ; "internal", Board.Internal, 1
    ; "unlisted", Board.Unlisted, 0
    ; "direct", Board.Direct, 0
    ]
;;

let test_unavailable_posts_retain_a_judged_comment () =
  Eio_main.run @@ fun _env ->
  with_temp_workspace @@ fun config ->
  let meta = keeper_meta ~board_interests:[ "research" ] config "durablelane" in
  register config meta;
  let post = get_created (Board_dispatch.create_post ~author:"thread-author"
    ~title:"thread" ~content:"research" ~visibility:Board.Public
    ~post_kind:Board.Human_post ()) in
  let post_id = Board.Post_id.to_string post.id in
  let comment = match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"comment-author"
      ~content:"research comment" () with
    | Ok comment -> comment | Error error -> fail (Board.show_board_error error) in
  let signal : Board_dispatch.board_signal =
    { kind = Board_comment_added { comment_id = comment.id; parent_id = comment.parent_id }
    ; post_id; author = "comment-author"; title = post.title; content = comment.content
    ; hearth = post.hearth; updated_at = Some comment.created_at } in
  let candidate = KBAC.of_board_signal ~meta ~author:KBAC.Human_author ~recorded_at:comment.created_at
      { signal; audience = Board.Thread_participants } in
  let candidate = match KBAC.record ~base_path:config.base_path candidate with
    | KBAC.Recorded candidate | KBAC.Duplicate candidate -> candidate
    | KBAC.Record_error detail -> fail detail in
  let post_signal : Board_dispatch.board_signal =
    { signal with kind = Board_post_created; author = "thread-author"; content = post.body } in
  let post_candidate = KBAC.of_board_signal ~meta ~author:KBAC.Human_author ~recorded_at:post.created_at
      { signal = post_signal; audience = Board.Discoverable } in
  let post_candidate = match KBAC.record ~base_path:config.base_path post_candidate with
    | KBAC.Recorded candidate | KBAC.Duplicate candidate -> candidate
    | KBAC.Record_error detail -> fail detail in
  let judgment : KBAC.judgment =
    { verdict = { decision = Keeper_board_attention_judgment.Relevant; rationale = "research" }
    ; slot_id = "slot-1"; source = KBAC.Cli_lane_slot; judged_at = comment.created_at +. 1.0 } in
  let posts = Board.persist_path (Board.global ()) in
  let held = posts ^ ".test-held" in
  let restart () =
    Board_dispatch.reset_for_test ();
    Board.reset_global_for_test ();
    Result.get_ok (Board_dispatch.init_jsonl ~base_path:config.base_path
      ~recipient_lookup:every_name_declared ()) in
  Unix.rename posts held;
  Fun.protect ~finally:(fun () -> if Sys.file_exists held then Unix.rename held posts)
  @@ fun () ->
  (* The running store has observed this posts file, so reading it again
     refuses the source once the file is gone. A restarted store would start
     an empty Board instead, which is not an unavailable source. *)
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts (Board.global ()) with
   | Error _ -> ()
   | Ok count -> failf "a vanished posts file was admitted with %d rows" count);
  (match Board_dispatch.read_post_for_evidence ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Error (Board.Read_source_unavailable _) -> ()
   | Error error -> fail (Board.show_board_read_error error)
   | Ok _ -> fail "unavailable source authorized a parent post");
  (match Keeper_board_attention_partition.ensure_roots
      ~base_path:config.base_path ~keeper_name:meta.name [candidate; post_candidate] with
   | Ok 0 -> () | Ok _ -> fail "unavailable parents cannot acquire a judgment root"
   | Error detail -> fail detail);
  (match KBAC.apply_judgment_and_deliver ~base_path:config.base_path
      ~keeper_name:meta.name ~candidate_id:post_candidate.candidate_id ~judgment with
   | Error _ -> () | Ok _ -> fail "unavailable source consumed a post candidate");
  (match KBAC.apply_judgment_and_deliver ~base_path:config.base_path
      ~keeper_name:meta.name ~candidate_id:candidate.candidate_id ~judgment with
   | Error _ -> () | Ok _ -> fail "unavailable source consumed a judged candidate");
  (match KBAC.load_candidates ~base_path:config.base_path ~keeper_name:meta.name with
   | Ok candidates ->
     (match List.find_opt (fun (held : KBAC.candidate) -> held.candidate_id = candidate.candidate_id) candidates with
      | Some { status = KBAC.Judged _; _ } -> ()
      | Some _ | None -> fail "the original judgment was not retained")
   | Error detail -> fail detail);
  check int "neither unavailable parent authorizes a stimulus" 0
    (queue_length config meta.name);
  Unix.rename held posts;
  restart ();
  List.iter (fun candidate ->
    match KBAC.apply_judgment_and_deliver ~base_path:config.base_path
      ~keeper_name:meta.name ~candidate_id:candidate.KBAC.candidate_id ~judgment with
    | Ok (KBAC.Delivered { status = KBAC.Consumed { resolution = KBAC.Judged_and_delivered { delivery = KBAC.Enqueued_to_keeper_lane; _ }; _ }; _ }) -> ()
    | Ok _ -> fail "recovered source did not deliver the retained judgment"
    | Error detail -> fail detail) [candidate; post_candidate];
  check int "recovery delivers both retained judgments" 2 (queue_length config meta.name)
;;

let () =
  run
    "keeper Board discoverable cursor"
    [ ( "producer and owner boundary"
      , [ test_case "Direct readership precedes delivery and judgment" `Quick
            test_direct_readership_precedes_delivery_and_judgment
        ; test_case "live comment and catchup share identity after title edit" `Quick
            test_live_comment_and_catchup_share_identity_after_title_edit
        ; test_case "a Keeper-written mention is queued once by live and catchup" `Quick
            test_a_keeper_written_mention_is_queued_once
        ; test_case "a mention stays queued once after its writer is removed" `Quick
            test_a_mention_stays_queued_once_after_its_writer_is_removed
        ; test_case "a reply on a Keeper's own post is queued once by live and catchup" `Quick
            test_a_reply_on_a_keepers_own_post_is_queued_once
        ; test_case "a live row consumed before the cursor read is not queued again" `Quick
            test_a_live_row_consumed_before_the_cursor_read_is_not_queued_again
        ; test_case "a post id with a newline queues its comment once" `Quick
            test_a_post_id_with_a_newline_queues_its_comment_once
        ; test_case "a refused live enqueue is delivered by the cursor read" `Quick
            test_a_refused_live_enqueue_is_delivered_by_the_cursor_read
        ; test_case "a read that fails after a delivery does not queue it again" `Quick
            test_a_read_that_fails_after_a_delivery_does_not_queue_it_again
        ; test_case "catchup alone reads who wrote" `Quick
            test_catchup_alone_reads_who_wrote
        ; test_case "a retained Keeper mention is the row catchup finds" `Quick
            test_a_retained_keeper_mention_is_the_row_the_cursor_read_finds
        ; test_case "a retained reply from a person is the row catchup finds" `Quick
            test_a_retained_reply_from_a_person_is_the_row_the_cursor_read_finds
        ; test_case "a retained reply to a Keeper's comment is the row catchup finds" `Quick
            test_a_retained_reply_to_a_keepers_comment_is_the_row_the_cursor_read_finds
        ; test_case "catchup alone delivers a person's reply on a Keeper's post" `Quick
            test_the_cursor_read_alone_delivers_a_persons_reply_on_a_keepers_post
        ; test_case "catchup alone delivers a person's reply to a Keeper's comment" `Quick
            test_the_cursor_read_alone_delivers_a_persons_reply_to_a_keepers_comment
        ; test_case "an unlistable Keeper store keeps the cursor" `Quick
            test_an_unlistable_keeper_store_keeps_the_cursor
        ; test_case "initialized cursor receives each discoverable edit" `Quick
            test_initialized_cursor_receives_each_discoverable_edit
        ; test_case "replayed comment discovery follows parent visibility" `Quick
            test_replayed_comment_discovery_respects_parent_visibility
        ; test_case "existing durable comment candidates respect parent visibility" `Quick
            test_existing_durable_comment_candidates_respect_parent_visibility
        ; test_case "unavailable posts retain a judged comment until recovery" `Quick
            test_unavailable_posts_retain_a_judged_comment
        ; test_case "queued creation keeps content and audience after an edit" `Quick
            test_queued_creation_keeps_content_and_audience_after_edit
        ; test_case "thread activity excludes unbound parent content" `Quick
            test_thread_activity_does_not_project_unbound_parent_content
        ; test_case "queued edits preserve captured content before consumption" `Quick
            test_queued_edits_keep_their_captured_content
        ; test_case "queued edits keep their recorded audience" `Quick
            test_queued_edits_keep_their_recorded_audience
        ; test_case "queued edit keeps audience across late alias" `Quick
            test_queued_edit_keeps_audience_across_late_alias
        ; test_case
            "initialized lane defers to owner cursor"
            `Quick
            test_initialized_lane_uses_owner_cursor
        ; test_case
            "zero cursor lane keeps durable producer fallback"
            `Quick
            test_zero_cursor_lane_keeps_producer_fallback
        ; test_case
            "no interests skips producer and owner judgment"
            `Quick
            test_no_interests_skips_producer_and_owner_judgment
        ] )
    ]
;;
