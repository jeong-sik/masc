module Event_queue_persistence_source = Keeper_event_queue_persistence
module Keeper_event_queue_persistence = struct
  include Event_queue_persistence_source

  let load ~base_path ~keeper_name =
    match load_result ~base_path ~keeper_name with
    | Ok queue -> queue
    | Error detail -> Alcotest.fail detail
  ;;
end

let registry_snapshot ~base_path keeper_name =
  match Masc.Keeper_registry_event_queue.snapshot_result ~base_path keeper_name with
  | Ok queue -> queue
  | Error detail -> Alcotest.fail detail

let temp_dir prefix =
  Filename.temp_dir prefix ""

let snapshot_path ~base_path ~keeper_name =
  Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
    "event-queue-v19.json"

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None

let int_field name json =
  match json_field name json with
  | Some (`Int value) -> value
  | _ -> Alcotest.failf "expected int field %S" name

let bool_field name json =
  match json_field name json with
  | Some (`Bool value) -> value
  | _ -> Alcotest.failf "expected bool field %S" name

let float_field name json =
  match json_field name json with
  | Some (`Float value) -> value
  | Some (`Int value) -> float_of_int value
  | _ -> Alcotest.failf "expected float field %S" name

let list_field name json =
  match json_field name json with
  | Some (`List values) -> values
  | _ -> Alcotest.failf "expected list field %S" name

let string_field name json =
  match json_field name json with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "expected string field %S" name

let keeper_summary name json =
  match
    list_field "keepers" json
    |> List.find_opt (fun item -> String.equal (string_field "keeper_name" item) name)
  with
  | Some item -> item
  | None -> Alcotest.failf "expected keeper summary for %S" name

let write_file path contents =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc contents)

let read_file path =
  let input = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr input)
    (fun () -> really_input_string input (in_channel_length input))

let rewrite_payload_fields ~kind ~label rewrite_fields json =
  let rewritten = ref 0 in
  let rec rewrite = function
    | `Assoc fields ->
      let fields =
        match List.assoc_opt "kind" fields with
        | Some (`String observed_kind) when String.equal observed_kind kind ->
          let next = rewrite_fields fields in
          if next <> fields then incr rewritten;
          next
        | _ -> fields
      in
      `Assoc (List.map (fun (name, value) -> name, rewrite value) fields)
    | `List values -> `List (List.map rewrite values)
    | other -> other
  in
  let rewritten_json = rewrite json in
  Alcotest.(check int)
    (Printf.sprintf "rewrote exactly one %s payload for %s" kind label)
    1
    !rewritten;
  rewritten_json

let remove_payload_field ~kind ~field =
  rewrite_payload_fields
    ~kind
    ~label:("missing " ^ field)
    (fun fields ->
       if List.mem_assoc field fields then List.remove_assoc field fields else fields)

let event_queue_test_meta keeper_name trace_id =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String trace_id
        ])
  with
  | Ok meta -> meta
  | Error detail -> Alcotest.fail detail

let persist_event_queue_test_meta ~base_path keeper_name =
  let meta = event_queue_test_meta keeper_name ("trace-" ^ keeper_name) in
  (match
     Masc.Keeper_meta_store.replace_snapshot (Masc.Workspace.default_config base_path) meta
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  meta

let with_strict_executor ?(domain_count=1) f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let pool =
    Domain_pool.create
      ~sw
      ~domain_count
      (Eio.Stdenv.domain_mgr env)
  in
  Executor_pool_ref.For_testing.with_pool
    (Domain_pool.executor_pool pool)
    f

let project_transition_canonically ~base_path ~keeper_name ~transition_id:_ =
  with_strict_executor
  @@ fun () ->
  match
    Masc.Keeper_event_queue_recovery.project_owner_result
      ~base_path
      ~keeper_name
  with
  | Ok Masc.Keeper_event_queue_recovery.Transition_converged -> Ok ()
  | Ok _ -> Error "canonical transition projection did not converge"
  | Error _ -> Error "canonical transition projection failed"

let load_queue_state ~base_path ~keeper_name =
  match
    Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  with
  | Ok state -> state
  | Error detail -> Alcotest.fail detail

(* The production peek, read back as the exact pending selection. *)
let select_ready ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

let stage_transfer ~base_path ~from_keeper ~to_keeper ~source ~operation_id =
  let target_meta = persist_event_queue_test_meta ~base_path to_keeper in
  (match
     Masc.Keeper_registry_event_queue.enqueue_stimulus_durable_result
       ~base_path
       from_keeper
       source
   with
   | Masc.Keeper_registry_event_queue.Stimulus_enqueued -> ()
   | _ -> Alcotest.fail "failed to seed transfer recovery source");
  let selection =
    load_queue_state ~base_path ~keeper_name:from_keeper
    |> select_ready
         ~ready:(Keeper_event_queue.stimulus_identity_equal source)
    |> function
    | Some selection -> selection
    | None -> Alcotest.fail "transfer recovery source was not selectable"
  in
  let transfer : Keeper_event_queue_persistence.accepted_transfer =
    { source = selection.source
    ; source_incarnation = selection.admitted_revision
    ; operator_operation_id = operation_id
    ; from_keeper
    ; to_keeper
    ; target_trace_id = target_meta.runtime.trace_id
    }
  in
  (match
     Masc.Keeper_registry_event_queue.transfer_pending_accepted_result
       ~base_path
       from_keeper
       ~applied_at:101.0
       ~transfer
   with
   | Ok (Masc.Keeper_registry_event_queue.Transition_applied _) -> ()
   | Ok (Masc.Keeper_registry_event_queue.Transition_already_applied _) ->
     Alcotest.fail "first transfer recovery transition was already applied"
   | Ok
       (Masc.Keeper_registry_event_queue.Transition_committed_followup_failed
          { detail; _ }) ->
     Alcotest.fail detail
   | Error detail ->
     Alcotest.fail
       (Masc.Keeper_registry_event_queue.transfer_pending_error_to_string detail))

let test_transition_outbox_resume ~(source : Keeper_event_queue.stimulus) =
  let module Recovery = Masc.Keeper_event_queue_recovery in
  let module Fence = Masc.Keeper_shutdown_intake_fence in
  let base_path = temp_dir "transition-outbox-resume" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let from_keeper = "resume-source" in
    let blocked_target = "resume-blocked" in
    let healthy_target = "resume-healthy" in
    let stage index to_keeper =
      let source = { source with post_id = Printf.sprintf "resume-post-%d" index } in
      stage_transfer ~base_path ~from_keeper ~to_keeper ~source
        ~operation_id:(Printf.sprintf "resume-operation-%d" index);
      source
    in
    let blocked_count = 64 in
    for index = 1 to blocked_count do
      ignore (stage index blocked_target : Keeper_event_queue.stimulus)
    done;
    let healthy = stage (blocked_count + 1) healthy_target in
    let pending_ids () =
      load_queue_state ~base_path ~keeper_name:from_keeper
      |> Keeper_event_queue_state.transition_outbox
      |> List.map (fun (entry : Keeper_event_queue_state.outbox_entry) ->
        entry.receipt.transition_id)
    in
    let blocked_ids = List.take blocked_count (pending_ids ()) in
    let healthy_received () =
      registry_snapshot ~base_path healthy_target
      |> Keeper_event_queue.to_list
      |> List.exists (Keeper_event_queue.stimulus_identity_equal healthy)
    in
    let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
    (match Fence.begin_shutdown ~base_path ~keeper_name:blocked_target ~operation_id with
     | Fence.Reserved _ -> ()
     | Fence.Already_reserved _ -> Alcotest.fail "fresh target is already shutdown-fenced");
    Fun.protect
      ~finally:(fun () ->
        ignore
          (Fence.rollback_shutdown ~base_path ~keeper_name:blocked_target ~operation_id
           : Fence.rollback_result))
      (fun () ->
         with_strict_executor (fun () ->
           let budget =
             match Recovery.owner_budget ~max_owners:3 with
             | Ok budget -> budget
             | Error error -> Alcotest.fail (Recovery.owner_budget_error_to_string error)
           in
           let sweep cursor = Recovery.project_discovered_bounded ~base_path ~budget ~cursor in
           let first = sweep Recovery.initial_sweep_cursor in
           Alcotest.(check int)
             "first sweep reports target shutdown" 1 first.report.shutdown_reserved;
           Alcotest.(check int)
             "first sweep retains all transitions at the entry limit"
             (blocked_count + 1) (List.length (pending_ids ()));
           Alcotest.(check bool)
             "healthy transfer has not reached its target" false (healthy_received ());
           let second = sweep first.next_cursor in
           Alcotest.(check int)
             "second sweep converges the unvisited transfer" 1 second.report.converged;
           Alcotest.(check (list string))
             "blocked transitions retain their exact ids and order"
             blocked_ids (pending_ids ());
           Alcotest.(check bool)
             "healthy target received the exact stimulus" true (healthy_received ())));
    with_strict_executor (fun () ->
      match Recovery.project_owner_result ~base_path ~keeper_name:from_keeper with
      | Ok Recovery.Transition_converged ->
        Alcotest.(check (list string)) "blocked transfers converge after rollback" [] (pending_ids ())
      | Ok _ -> Alcotest.fail "expected the blocked transfers to converge"
      | Error error -> Alcotest.fail (Recovery.projection_error_to_string error)))
;;

(* The holder of a Keeper's intake may need a pool worker to go on. A
   projection that waits for that intake leaves the only worker free. *)
let test_projection_waits_for_intake_off_the_pool ~source =
  let module Recovery = Masc.Keeper_event_queue_recovery in
  let module Fence = Masc.Keeper_shutdown_intake_fence in
  let base_path = temp_dir "transition-wait-off-pool" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let from_keeper = "waiting-source" in
    stage_transfer ~base_path ~from_keeper ~to_keeper:"waiting-target" ~source
      ~operation_id:"waiting-transfer";
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
    Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) (fun () ->
      let use_the_worker () =
        match
          Eio.Time.with_timeout clock 20.0 (fun () ->
            Ok (Executor_pool_ref.submit_strict ~name:"intake-holder" (fun () -> ())))
        with
        | Ok (Ok ()) -> ()
        | Ok (Error error) ->
          Alcotest.fail (Executor_pool_ref.strict_submit_error_to_string error)
        | Error `Timeout ->
          Alcotest.fail "a projection that waits for the intake keeps the only worker"
      in
      let projection =
        match
          Fence.run_durable_intake_if_open ~base_path ~keeper_name:from_keeper (fun _ ->
            let projection =
              Eio.Fiber.fork_promise ~sw (fun () ->
                Recovery.project_owner_result ~base_path ~keeper_name:from_keeper)
            in
            (* The holder and the projection take the worker in turns until
               the projection reaches the intake. *)
            for _ = 1 to 8 do
              use_the_worker ()
            done;
            Alcotest.(check bool) "the projection waits for the held intake" true
              (Option.is_none (Eio.Promise.peek projection));
            projection)
        with
        | Fence.Intake_committed projection -> projection
        | Fence.Intake_shutdown_reserved _ -> Alcotest.fail "fresh source was shutdown-fenced"
      in
      match Eio.Promise.await_exn projection with
      | Ok Recovery.Transition_converged -> ()
      | Ok (Recovery.No_pending_transition | Recovery.Claim_busy) ->
        Alcotest.fail "the released intake did not let the projection converge"
      | Error error -> Alcotest.fail (Recovery.projection_error_to_string error)))
;;

let test_async_transition_page ~source =
  let module Supervisor = Server_transition_outbox_recovery in
  let module Recovery = Masc.Keeper_event_queue_recovery in
  let module Fence = Masc.Keeper_shutdown_intake_fence in
  let exception Observer_failed_after_page in
  let base_path = temp_dir "transition-page-async" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let sources = ["a-source";"b-source";"c-source"] in
    let original keeper = {source with Keeper_event_queue.post_id=keeper ^ "-original"} in
    List.iter (fun from_keeper ->
      stage_transfer ~base_path ~from_keeper ~to_keeper:"z-target"
        ~source:(original from_keeper) ~operation_id:(from_keeper ^ "-transfer")) sources;
    let pending_transitions keeper =
      load_queue_state ~base_path ~keeper_name:keeper
      |> Keeper_event_queue_state.transition_outbox in
    with_strict_executor (fun () ->
      let budget = match Recovery.owner_budget ~max_owners:1 with
        | Ok budget -> budget
        | Error error -> Alcotest.fail (Recovery.owner_budget_error_to_string error) in
      let pages = Eio.Stream.create 0 in
      let recovery = Supervisor.create ~base_path ~budget
        ~on_page:(fun ~source ~base_path page ->
          Eio.Stream.add pages (source,base_path,page);
          match source with
          | Supervisor.Startup -> raise Observer_failed_after_page
          | Supervisor.Maintenance -> ()) () in
      let check_page keeper (actual_source,actual_base,(page : Recovery.sweep_page)) =
        Alcotest.(check string) "page retains original workspace" base_path actual_base;
        Alcotest.(check (list string)) "actual deterministic owner page" [keeper]
          (List.map (fun (entry : Recovery.owner_projection) -> entry.keeper_name) page.report.projections);
        actual_source,page.report in
      let first = Eio.Switch.run (fun sw ->
        (match Fence.run_durable_intake_if_open ~base_path ~keeper_name:"a-source" (fun _ ->
          Supervisor.pulse ~sw recovery Supervisor.Startup;
          let independent = {source with Keeper_event_queue.post_id="independent-original"} in
          (match Masc.Keeper_registry_event_queue.enqueue_durable_result
              ~base_path "y-independent" independent with
           | Ok () -> () | Error detail -> Alcotest.fail detail);
          Alcotest.(check bool) "independent canonical queue progresses while page cannot finish" true
            (registry_snapshot ~base_path "y-independent"
             |> Keeper_event_queue.to_list
             |> List.exists (Keeper_event_queue.stimulus_identity_equal independent));
          Alcotest.(check int) "locked original transition remains durable" 1
            (List.length (pending_transitions "a-source"));
          Supervisor.pulse ~sw recovery Supervisor.Maintenance) with
         | Fence.Intake_committed () -> ()
         | Fence.Intake_shutdown_reserved _ -> Alcotest.fail "fresh source was shutdown-fenced");
        Eio.Stream.take pages) in
      let actual_source,first_report = check_page "a-source" first in
      (match actual_source with
       | Supervisor.Startup -> ()
       | Supervisor.Maintenance -> Alcotest.fail "active pulse replaced original source");
      Alcotest.(check int) "first original transfer converged" 1 first_report.converged;
      Alcotest.(check int) "first source retired only after target projection" 0
        (List.length (pending_transitions "a-source"));
      let next keeper =
        Eio.Switch.run (fun sw ->
          Supervisor.pulse ~sw recovery Supervisor.Maintenance;
          Eio.Stream.take pages)
        |> check_page keeper |> snd in
      let shutdown_operation = Masc.Keeper_shutdown_types.Operation_id.generate () in
      (match Fence.begin_shutdown ~base_path ~keeper_name:"b-source" ~operation_id:shutdown_operation with
       | Fence.Reserved _ -> ()
       | Fence.Already_reserved _ -> Alcotest.fail "fresh second source was reserved");
      Fun.protect ~finally:(fun () ->
        ignore (Fence.rollback_shutdown ~base_path ~keeper_name:"b-source"
          ~operation_id:shutdown_operation : Fence.rollback_result)) (fun () ->
        (* The failing first observer cannot roll the committed cursor back. *)
        let blocked = next "b-source" in
        (match blocked.projections with
         | [{outcome=Error (Recovery.Owner_shutdown_reserved actual);_}] ->
           Alcotest.(check bool) "page retains exact shutdown operation" true
             (Masc.Keeper_shutdown_types.Operation_id.equal shutdown_operation actual)
         | [] | _ :: _ -> Alcotest.fail "second page lost typed shutdown refusal");
        Alcotest.(check int) "fenced original transition retained" 1
          (List.length (pending_transitions "b-source"));
        let third = next "c-source" in
        Alcotest.(check int) "cursor continues beyond fenced owner" 1 third.converged);
      (* Complete the real lexical sweep and wrap to the original refused owner. *)
      List.iter (fun keeper -> ignore (next keeper : Recovery.sweep_report))
        ["y-independent";"z-target";"a-source"];
      let retried = next "b-source" in
      Alcotest.(check int) "fresh original owner converges after rollback" 1 retried.converged;
      List.iter (fun keeper -> Alcotest.(check int) "original source outbox retired" 0
        (List.length (pending_transitions keeper))) sources;
      let target () = registry_snapshot ~base_path "z-target" |> Keeper_event_queue.to_list in
      List.iter (fun keeper ->
        let stimulus = original keeper in
        Alcotest.(check int) "each original source appears once in target queue" 1
          (List.filter (Keeper_event_queue.stimulus_identity_equal stimulus) (target ()) |> List.length)) sources;
      let fresh = next "c-source" in
      Alcotest.(check int) "settled original owner has no pending transition" 1 fresh.no_pending;
      Alcotest.(check int) "fresh sweep does not duplicate transferred stimuli" 3
        (List.length (target ()))))
;;

(* Keeper world event rows render their title and preview from prompt templates
   under the keeper.world.event_rows key space, which now live in config/prompts
   rather than in code. A test that projects such a row -- the completion-
   authority rejection case below -- must load those templates, or the preview
   renders empty and the assertion on it fails. Other prompt-rendering tests do
   the same load; without it this test passed only while the prompts were still
   inline, and the release-evidence bundle is where the gap surfaced. *)
let () =
  let prompt_dir =
    Filename.concat
      (match Sys.getenv_opt "DUNE_SOURCEROOT" with
       | Some root -> root
       | None -> Sys.getcwd ())
      "config/prompts"
  in
  Prompt_registry.set_markdown_dir prompt_dir;
  Prompt_registry.load_prompts_from_directory prompt_dir

let test_board_routing_pending_wire_and_identity () =
  let open Keeper_event_queue in
  List.iter (fun kind ->
    let board : board_stimulus =
      { kind; author = "writer"; title = "captured title"; content = "captured body"
      ; hearth = Some "captured hearth"; updated_at = Some 42.
      ; audience = Audience_targets ["reader"] }
    in
    let pending =
      { post_id = "parent"; urgency = Normal; arrived_at = 1.
      ; payload = Board_routing_pending board }
    in
    let delivered = { pending with payload = Board_signal board; arrived_at = 2. } in
    let replayed = { pending with arrived_at = 3. } in
    Alcotest.(check bool) "pending and admitted forms name one immutable event" true
      (stimulus_identity_equal pending delivered && stimulus_identity_equal pending replayed);
    let unique = uniq_stimuli [pending; delivered; replayed] in
    Alcotest.(check bool) "the first pending capture owns duplicate replay" true
      (unique = [pending]);
    Alcotest.(check bool) "an admitted capture is not replaced by a delayed retry" true
      (uniq_stimuli [delivered; pending] = [delivered]);
    let encoded = stimulus_to_yojson pending in
    let payload = match json_field "payload" encoded with
      | Some payload -> payload | None -> Alcotest.fail "pending wire has no payload" in
    Alcotest.(check string) "pending has its own stable wire kind" "board_routing_pending"
      (string_field "kind" payload);
    (match queue_of_yojson (queue_to_yojson (enqueue empty pending)) with
     | Ok restored -> Alcotest.(check bool) "restart preserves the complete original and audience" true
         (to_list restored = [pending])
     | Error detail -> Alcotest.fail detail);
    List.iter (fun (label, change) ->
      let malformed = rewrite_payload_fields ~kind:"board_routing_pending" ~label change encoded in
      match stimulus_of_yojson malformed with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("routing-pending accepted " ^ label))
      [ "missing audience", List.remove_assoc "audience"
      ; "missing content", List.remove_assoc "content"
      ; "missing nullable hearth", List.remove_assoc "hearth"
      ; "missing nullable timestamp", List.remove_assoc "updated_at_unix"
      ; "an invented routing reason", (fun fields -> ("reason", `String "guessed") :: fields)
      ; "duplicate content", (fun fields -> ("content", `String "replacement") :: fields)
      ; "nonfinite timestamp", (fun fields ->
          ("updated_at_unix", `Float Float.nan) :: List.remove_assoc "updated_at_unix" fields)
      ])
    [ Post_created
    ; Post_updated { content_updated_at = 42. }
    ; Comment_added { comment_id = "comment"; parent_id = Some "parent-comment" }
    ; Reaction_changed
        { target_type = Reaction_comment; target_id = "comment"; user_id = "reactor"
        ; emoji = "👍"; reacted = true }
    ; Vote_cast
        { target = Vote_on_comment "comment"; target_author = "writer"
        ; voter = "voter"; direction = Vote_up }
    ]
;;

(* A patchbay event row: the wire keeps the event id, the sentence, a
   deliberation's outcome, whether an operator patch delivered it and the
   add-on output a steer cable carried. One event is one row whatever wake or
   wording a second delivery brings. *)
let test_patchbay_event_wire_and_identity () =
  let open Keeper_event_queue in
  let event =
    { pe_event_id = "event-1"
    ; pe_sentence = "Task task-1 was approved by owner."
    ; pe_operator_summary = Some "작업 task-1 검증 승인됨 (owner)."
    ; pe_outcome = Some (Keeper_event_queue.Outcome_text "ship it")
    ; pe_receiver_admitted = true
    ; pe_cue = Some { cue_installation_id = "live"; cue_output_id = "return" }
    }
  in
  let row urgency =
    { post_id = patchbay_event_post_id event; urgency; arrived_at = 1.
    ; payload = Patchbay_event event }
  in
  Alcotest.(check string) "the row is named by its event" "patchbay-event:event-1"
    (row Normal).post_id;
  Alcotest.(check string) "the kind has its own stable label" "patchbay_event"
    (payload_kind_label (row Normal).payload);
  List.iter (fun urgency ->
    let source = row urgency in
    let encoded = stimulus_to_yojson source in
    let payload = match json_field "payload" encoded with
      | Some payload -> payload
      | None -> Alcotest.fail "patchbay event wire has no payload" in
    Alcotest.(check string) "wire kind" "patchbay_event" (string_field "kind" payload);
    Alcotest.(check string) "wire event id" event.pe_event_id
      (string_field "event_id" payload);
    Alcotest.(check string) "wire sentence" event.pe_sentence
      (string_field "sentence" payload);
    Alcotest.(check (option string)) "wire operator summary" event.pe_operator_summary
      (match json_field "operator_summary" payload with
       | Some (`String value) -> Some value
       | _ -> None);
    Alcotest.(check bool) "wire operator authority" true
      (json_field "operator_authority" payload = Some (`Bool true));
    (match stimulus_of_yojson encoded with
     | Ok decoded ->
       Alcotest.(check bool) "the row reads back whole" true (decoded = source)
     | Error detail -> Alcotest.fail detail);
    (match queue_of_yojson (queue_to_yojson (enqueue empty source)) with
     | Ok restored ->
       Alcotest.(check bool) "restart keeps the row and its urgency" true
         (to_list restored = [ source ])
     | Error detail -> Alcotest.fail detail);
    let without_summary_source =
      { source with payload = Patchbay_event { event with pe_operator_summary = None } }
    in
    let without_summary_encoded = stimulus_to_yojson without_summary_source in
    let without_summary_payload = match json_field "payload" without_summary_encoded with
      | Some payload -> payload
      | None -> Alcotest.fail "patchbay event without summary has no payload" in
    Alcotest.(check bool) "None omits operator_summary on wire" true
      (json_field "operator_summary" without_summary_payload = None);
    (match stimulus_of_yojson without_summary_encoded with
     | Ok decoded ->
       Alcotest.(check bool) "omitted operator_summary decodes as None" true
         (decoded = without_summary_source)
     | Error detail -> Alcotest.fail detail);
    let with_null_summary =
      rewrite_payload_fields ~kind:"patchbay_event" ~label:"null operator_summary"
        (fun fields -> ("operator_summary", `Null) :: List.remove_assoc "operator_summary" fields)
        encoded
    in
    (match stimulus_of_yojson with_null_summary with
     | Ok decoded ->
       Alcotest.(check bool) "null operator_summary decodes as None" true
         (decoded = without_summary_source)
     | Error detail -> Alcotest.fail detail);
    List.iter (fun (label, change) ->
      let malformed = rewrite_payload_fields ~kind:"patchbay_event" ~label change encoded in
      match stimulus_of_yojson malformed with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail ("patchbay event accepted " ^ label))
      [ "a missing event id", List.remove_assoc "event_id"
      ; "a deliberation with no subject",
        (fun fields ->
           ("outcome", `Assoc [ "deliberation_status", `String "settled"; "text", `Null ])
           :: List.remove_assoc "outcome" fields)
      ; "a deliberation with a fabricated status",
        (fun fields ->
           ("outcome", `Assoc [ "deliberation_status", `String "approved"
                              ; "deliberation_subject", `String "task-1"; "text", `Null ])
           :: List.remove_assoc "outcome" fields)
      ; "a missing sentence", List.remove_assoc "sentence"
      ; "a missing operator authority", List.remove_assoc "operator_authority"
      ; "a missing cue", List.remove_assoc "cue"
      ; "a cable id", (fun fields -> ("cable_id", `String "cable-1") :: fields)
      ; "a second sentence", (fun fields -> ("sentence", `String "other") :: fields)
      ; "a non-string operator summary int",
        (fun fields -> ("operator_summary", `Int 42) :: List.remove_assoc "operator_summary" fields)
      ; "a non-string operator summary bool",
        (fun fields -> ("operator_summary", `Bool true) :: List.remove_assoc "operator_summary" fields)
      ; "a non-string operator summary array",
        (fun fields -> ("operator_summary", `List []) :: List.remove_assoc "operator_summary" fields)
      ; "a non-string operator summary object",
        (fun fields -> ("operator_summary", `Assoc []) :: List.remove_assoc "operator_summary" fields)
      ; "a duplicate operator summary",
        (fun fields -> ("operator_summary", `String "duplicate") :: fields)
      ])
    [ Immediate; Normal; Low ];
  let answered =
    { (row Normal) with
      payload =
        Patchbay_event
          { event with
            pe_outcome =
              Some
                (Walk_answer
                   { text = "ship it"
                   ; writers =
                       [ Outside_text_laws.Unknown_writer
                       ; Outside_text_laws.Web_domain "docs.example.com"
                       ]
                   })
          }
    }
  in
  (match stimulus_of_yojson (stimulus_to_yojson answered) with
   | Ok decoded ->
     Alcotest.(check bool) "a walk's answer keeps whose text it had read" true (decoded = answered)
   | Error detail -> Alcotest.fail detail);
  let reworded =
    { (row Low) with
      arrived_at = 2.
    ; payload =
        Patchbay_event
          { event with
            pe_sentence = "Reworded."
          ; pe_operator_summary = Some "다른 문구."
          }
    }
  in
  Alcotest.(check bool) "another wake and another wording are the same event" true
    (admission_identity_equal (row Immediate) reworded);
  Alcotest.(check bool) "another event is another row" false
    (admission_identity_equal (row Normal)
       { (row Normal) with
         post_id = "patchbay-event:event-2"
       ; payload = Patchbay_event { event with pe_event_id = "event-2" }
       })
;;

let () =
  test_board_routing_pending_wire_and_identity ();
  test_patchbay_event_wire_and_identity ();
  let open Keeper_event_queue in
  let board_payload () =
    Board_signal
      { kind = Post_created
      ; author = "a"
      ; title = "t"
      ; content = "c"
      ; hearth = None
      ; updated_at = None
      ; audience = Keeper_event_queue.Audience_discoverable
      }
  in

  (* --- typed payload kind labels: the stimulus kind is a
         closed variant, not classified from a JSON-prefixed string --- *)
  assert (String.equal (payload_kind_label (board_payload ())) "board_signal");
  assert (String.equal (payload_kind_label Bootstrap) "bootstrap");

  let board_attention_payload ?(content = "c") ?(admission = Judged_relevant) candidate_id =
    Board_attention
      { candidate_id
      ; signal =
          { kind = Post_created
          ; author = "a"
          ; title = "t"
          ; content
          ; hearth = None
          ; updated_at = None
      ; audience = Keeper_event_queue.Audience_discoverable
          }
      ; admission
      }
  in
  assert (
    String.equal
      (payload_kind_label (board_attention_payload "candidate-1"))
      "board_attention");
  (* Both admissions round-trip, and a row without one is not read. *)
  let attention_stimulus admission : Keeper_event_queue.stimulus =
    { post_id = "post-attention"
    ; urgency = Normal
    ; arrived_at = 4.0
    ; payload = board_attention_payload ~admission "candidate-1"
    }
  in
  List.iter
    (fun admission ->
       match stimulus_of_yojson (stimulus_to_yojson (attention_stimulus admission)) with
       | Ok
           { payload =
               Board_attention
                 { candidate_id = "candidate-1"
                 ; signal = { content = "c"; _ }
                 ; admission = decoded
                 }
           ; _
           }
         when decoded = admission -> ()
       | Ok _ -> Alcotest.fail "Board_attention round-trip changed its identity or admission"
       | Error detail -> Alcotest.fail ("Board_attention round-trip failed: " ^ detail))
    [ Judged_relevant; Judgment_failed ];
  (match stimulus_to_yojson (attention_stimulus Judgment_failed) with
   | `Assoc fields ->
     let without_admission =
       `Assoc
         (List.map
            (fun (key, value) ->
               match key, value with
               | "payload", `Assoc payload ->
                 key, `Assoc (List.filter (fun (name, _) -> name <> "admission") payload)
               | _ -> key, value)
            fields)
     in
     (match stimulus_of_yojson without_admission with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "a Board_attention row without an admission was read")
   | _ -> Alcotest.fail "a stimulus does not encode as an object");

  let reaction_payload () =
    Board_signal
      { kind =
          Reaction_changed
            { target_type = Reaction_comment
            ; target_id = "c1"
            ; user_id = "reactor"
            ; emoji = "👏"
            ; reacted = true
            }
      ; author = "reactor"
      ; title = "parent"
      ; content = "body"
      ; hearth = Some "research"
      ; updated_at = Some 5.0
      ; audience = Keeper_event_queue.Audience_thread_participants
      }
  in
  (match
     stimulus_of_yojson
       (stimulus_to_yojson
          { post_id = "p-reaction"
          ; urgency = Normal
          ; arrived_at = 5.0
          ; payload = reaction_payload ()
          })
   with
   | Ok s ->
     (match s.payload with
      | Board_signal
          { kind =
              Reaction_changed
                { target_type = Reaction_comment
                ; target_id
                ; user_id
                ; emoji
                ; reacted
                }
          ; author
          ; hearth = Some hearth
          ; updated_at = Some updated_at
          ; _
          } ->
        assert (String.equal s.post_id "p-reaction");
        assert (String.equal target_id "c1");
        assert (String.equal user_id "reactor");
        assert (String.equal emoji "👏");
        assert reacted;
        assert (String.equal author "reactor");
        assert (String.equal hearth "research");
        assert (Float.equal updated_at 5.0)
      | _ -> Alcotest.fail "reaction board stimulus round-trip changed payload shape")
   | Error msg -> Alcotest.fail ("reaction board stimulus round-trip failed: " ^ msg));

  (* #29457: a vote is a board stimulus whose payload names the target, the
     voted-on author, the voter, and the direction; all four must survive the
     durable round-trip, and the post id stays the enclosing stimulus id. *)
  let vote_payload () =
    Board_signal
      { kind =
          Vote_cast
            { target = Vote_on_comment "c1"
            ; target_author = "poster"
            ; voter = "peer"
            ; direction = Vote_down
            }
      ; author = "peer"
      ; title = "parent"
      ; content = "body"
      ; hearth = None
      ; updated_at = Some 6.0
      ; audience = Keeper_event_queue.Audience_thread_participants
      }
  in
  (match
     stimulus_of_yojson
       (stimulus_to_yojson
          { post_id = "p-vote"; urgency = Normal; arrived_at = 6.0; payload = vote_payload () })
   with
   | Ok s ->
     (match s.payload with
      | Board_signal
          { kind =
              Vote_cast
                { target = Vote_on_comment target_id; target_author; voter; direction = Vote_down }
          ; author
          ; hearth = None
          ; _
          } ->
        assert (String.equal s.post_id "p-vote");
        assert (String.equal target_id "c1");
        assert (String.equal target_author "poster");
        assert (String.equal voter "peer");
        assert (String.equal author "peer")
      | _ -> Alcotest.fail "vote board stimulus round-trip changed payload shape")
   | Error msg -> Alcotest.fail ("vote board stimulus round-trip failed: " ^ msg));
  (match
     stimulus_of_yojson
       (`Assoc
          [ "post_id", `String "p-vote"
          ; "urgency", `String "normal"
          ; "arrived_at_unix", `Float 6.0
          ; ( "payload"
            , `Assoc
                [ "kind", `String "board_signal"
                ; "board_kind", `String "vote_cast"
                ; "author", `String "peer"
                ; "title", `String "parent"
                ; "content", `String "body"
                ; "hearth", `Null
                ; "updated_at_unix", `Null
                ; "audience", `Assoc [ "kind", `String "discoverable" ]
                ] )
          ])
   with
   | Ok _ -> Alcotest.fail "vote_cast without vote payload fields must not decode"
   | Error _ -> ());

  (* A durable Board stimulus carries the audience pinned when it was queued.
     A row without one does not decode, for every Board event kind and for both
     stimulus kinds that carry a Board signal. *)
  let board_stimulus kind : Keeper_event_queue.board_stimulus =
    { kind
    ; author = "a"
    ; title = "t"
    ; content = "c"
    ; hearth = None
    ; updated_at = None
    ; audience = Audience_discoverable
    }
  in
  List.iter
    (fun (label, payload_kind, payload) ->
       let encoded =
         stimulus_to_yojson
           { post_id = "p-audience"; urgency = Normal; arrived_at = 8.0; payload }
       in
       (match stimulus_of_yojson encoded with
        | Ok _ -> ()
        | Error message ->
          Alcotest.failf "%s with an audience must decode: %s" label message);
       match
         stimulus_of_yojson
           (remove_payload_field ~kind:payload_kind ~field:"audience" encoded)
       with
       | Ok _ -> Alcotest.failf "%s without an audience must not decode" label
       | Error message ->
         Alcotest.(check bool)
           (label ^ " refusal names the audience")
           true
           (String_util.string_contains_substring ~needle:"audience" message))
    [ ( "post_created"
      , "board_signal"
      , Board_signal (board_stimulus Post_created) )
    ; ( "post_updated"
      , "board_signal"
      , Board_signal (board_stimulus (Post_updated { content_updated_at = 2.0 })) )
    ; ( "comment_added"
      , "board_signal"
      , Board_signal
          (board_stimulus
             (Comment_added
                { comment_id = "c-" ^ String.make 32 'a'; parent_id = None })) )
    ; ( "reaction_changed"
      , "board_signal"
      , Board_signal
          (board_stimulus
             (Reaction_changed
                { target_type = Reaction_comment
                ; target_id = "c1"
                ; user_id = "reactor"
                ; emoji = "x"
                ; reacted = true
                })) )
    ; ( "vote_cast"
      , "board_signal"
      , Board_signal
          (board_stimulus
             (Vote_cast
                { target = Vote_on_comment "c1"
                ; target_author = "poster"
                ; voter = "peer"
                ; direction = Vote_up
                })) )
    ; ( "board attention"
      , "board_attention"
      , Board_attention
          { candidate_id = "candidate-audience"
          ; signal = board_stimulus Post_created
          ; admission = Judged_relevant
          } )
    ];

  let delegate_payload () =
    Delegate_completed
      { dc_operation_id = "operation-1"
      ; dc_keeper = "delegate"
      ; dc_terminal = Delegate_replied "ok"
      ; dc_writers = None
      }
  in
  (* Reply-route parity: every continuation-bearing wake serializes its exact
     originating channel. A missing route is malformed durable state, not an
     implicit [Unrouted] destination. *)
  (let channel =
     Keeper_continuation_channel.discord
       ~guild_id:None
       ~channel_id:"chan-42"
       ~parent_channel_id:None
       ~thread_id:(Some "th-1")
       ~user_id:"u-7"
       ()
     |> Result.get_ok
   in
   let stim : Keeper_event_queue.stimulus =
     { post_id = "hitl:approval-route"
     ; urgency = Normal
     ; arrived_at = 42.0
     ; payload =
         Hitl_resolved
           { approval_id = "approval-route"; decision = Hitl_approved; channel }
     }
   in
   (match stimulus_of_yojson (stimulus_to_yojson stim) with
    | Ok { payload = Hitl_resolved resolution; _ } ->
      assert (
        match resolution.channel with
        | Keeper_continuation_channel.Discord
            { channel_id = "chan-42"; thread_id = Some "th-1"; user_id = "u-7"; _ } ->
          true
        | _ -> false)
    | Ok _ -> assert false
    | Error e -> failwith e);
   let without_payload_channel stimulus =
     match stimulus_to_yojson stimulus with
     | `Assoc fields ->
       `Assoc
         (List.map
            (fun (k, v) ->
               if String.equal k "payload"
               then
                 ( k
                 , match v with
                   | `Assoc payload_fields ->
                     `Assoc
                       (List.filter
                          (fun (pk, _) -> not (String.equal pk "channel"))
                          payload_fields)
                   | other -> other )
               else (k, v))
            fields)
     | other -> other
   in
   List.iter
     (fun (label, stimulus) ->
        match stimulus_of_yojson (without_payload_channel stimulus) with
        | Error _ -> ()
        | Ok _ -> failwith (label ^ " without channel must fail explicitly"))
     [ "HITL resolution", stim
     ; ( "connector attention"
       , { stim with
           post_id = "connector-route"
         ; payload = Connector_attention { event_id = "connector-route"; channel }
         } )
     ]);

  (* Scheduled wake is a non-board stimulus whose enclosing occurrence id and
     payload both survive restart replay. *)
  let scheduled_wake =
    { occurrence_id = "schedule-occurrence:test"
    ; schedule_instance_id = "instance-sched-1"
    ; schedule_id = "sched-1"
    ; due_at = 200.0
    ; payload_digest = "digest-1"
    ; title = Some "Scheduled lane wake"
    ; message = "Run the scheduled maintenance lane now."
    ; result_delivery = None
    }
  in
  let schedule_payload () = Schedule_due scheduled_wake in
  assert (String.equal (payload_kind_label (schedule_payload ())) "schedule_due");
  (match
     stimulus_of_yojson
       (stimulus_to_yojson
          { post_id = "schedule-occurrence:codec"
          ; urgency = Immediate
          ; arrived_at = 5.0
          ; payload = Schedule_due scheduled_wake
          })
   with
   | Ok s ->
     assert (String.equal s.post_id "schedule-occurrence:codec");
     (match s.payload with
      | Schedule_due wake ->
        assert (String.equal wake.occurrence_id "schedule-occurrence:test");
        assert (String.equal wake.schedule_id "sched-1");
        assert (Float.equal wake.due_at 200.0);
        assert (String.equal wake.payload_digest "digest-1");
        assert (wake.title = Some "Scheduled lane wake");
        assert (String.equal wake.message "Run the scheduled maintenance lane now.");
        assert (Option.is_none wake.result_delivery)
      | _ -> Alcotest.fail "Schedule_due codec round-trip changed payload shape")
   | Error msg -> Alcotest.fail ("Schedule_due stimulus round-trip failed: " ^ msg));

  (* A pre-upgrade row has no payload occurrence_id, but its enclosing
     post_id is already the exact scheduler occurrence identity.  A replay
     after upgrade must deduplicate against that durable row instead of
     executing the same occurrence twice. *)
  let legacy_schedule =
    { post_id = "schedule-occurrence:legacy-replay"
    ; urgency = Immediate
    ; arrived_at = 5.0
    ; payload = Schedule_due { scheduled_wake with occurrence_id = "" }
    }
  in
  let upgraded_schedule =
    { legacy_schedule with
      arrived_at = 6.0
    ; payload =
        Schedule_due
          { scheduled_wake with
            occurrence_id = "schedule-occurrence:legacy-replay"
          }
    }
  in
  assert (stimulus_identity_equal legacy_schedule upgraded_schedule);
  assert
    (not
       (stimulus_identity_equal
          legacy_schedule
          { upgraded_schedule with post_id = "schedule-occurrence:next" }));

  let schedule_result_channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"schedule-result-thread" with
    | Ok channel -> channel
    | Error detail -> Alcotest.fail detail
  in
  let routed_scheduled_wake =
    { scheduled_wake with result_delivery = Some schedule_result_channel }
  in
  (match
     stimulus_of_yojson
       (stimulus_to_yojson
          { post_id = "schedule-occurrence:routed-codec"
          ; urgency = Immediate
          ; arrived_at = 6.0
          ; payload = Schedule_due routed_scheduled_wake
          })
   with
   | Ok { payload = Schedule_due wake; _ } ->
     (match wake.result_delivery with
      | Some restored ->
        assert
          (Keeper_continuation_channel.same_route
             schedule_result_channel
             restored)
      | None -> Alcotest.fail "Schedule_due codec dropped result delivery route")
   | Ok _ -> Alcotest.fail "routed Schedule_due decoded as another payload"
   | Error msg -> Alcotest.fail ("routed Schedule_due round-trip failed: " ^ msg));

  (* Hitl_resolved survives the codec round-trip: the wake is persisted for
     replay when the target keeper is not registered yet, so approval_id and
     decision must round-trip intact. *)
  (match
     stimulus_of_yojson
       (stimulus_to_yojson
          { post_id =
              hitl_resolution_post_id
                { approval_id = "appr-9"
                ; decision = Hitl_approved
                ; channel = Keeper_continuation_channel.unrouted "test"
                }
          ; urgency = Immediate
          ; arrived_at = 4.0
          ; payload =
              Hitl_resolved
                { approval_id = "appr-9"
                ; decision = Hitl_approved
                ; channel = Keeper_continuation_channel.unrouted "test"
                }
          })
   with
   | Ok s ->
     (match s.payload with
      | Hitl_resolved { approval_id; decision = Hitl_approved; _ } ->
        assert (String.equal approval_id "appr-9");
        assert (String.equal s.post_id "hitl-approval:appr-9")
      | _ -> Alcotest.fail "Hitl_resolved codec round-trip changed payload shape")
  | Error msg -> Alcotest.fail ("Hitl_resolved stimulus round-trip failed: " ^ msg));

  let hitl_stimulus decision =
    let resolution =
      { approval_id = "appr-first-commit"
      ; decision
      ; channel = Keeper_continuation_channel.unrouted "identity-test"
      }
    in
    { post_id = hitl_resolution_post_id resolution
    ; urgency = Immediate
    ; arrived_at = 4.0
    ; payload = Hitl_resolved resolution
    }
  in
  assert (
    not
      (stimulus_identity_equal
      (hitl_stimulus Hitl_approved)
      (hitl_stimulus (Hitl_rejected "operator declined"))));

  (* A completion-authority rejection is a system LLM result delivered to the
     producer Keeper. It is neither a Keeper identity nor a generic Board
     signal, so its typed task/verification/reason fields must survive the
     queue codec and prompt projection unchanged. *)
  let rejection : completion_authority_rejection =
    { car_task_id = "task-rejected"
    ; car_verification_id = "vrf-rejected"
    ; car_reason = "Evidence did not demonstrate the required invariant."
    ; car_authority = Masc_domain.System_llm_agent { agent_run_id = "judge-rejected" }
    }
  in
  let rejection_stimulus : stimulus =
    { post_id = completion_authority_rejection_post_id rejection
    ; urgency = Immediate
    ; arrived_at = 10.0
    ; payload = Completion_authority_rejected rejection
    }
  in
  assert (
    String.equal
      (payload_kind_label rejection_stimulus.payload)
      "completion_authority_rejected");
  assert (
    String.equal
      rejection_stimulus.post_id
      "completion-authority-rejected:task-rejected:vrf-rejected");
  (match stimulus_of_yojson (stimulus_to_yojson rejection_stimulus) with
   | Ok
       { payload =
           Completion_authority_rejected
             { car_task_id; car_verification_id; car_reason; car_authority }
       ; _
       } ->
     assert (String.equal car_task_id "task-rejected");
     assert (String.equal car_verification_id "vrf-rejected");
     assert (String.equal car_reason rejection.car_reason);
     assert (car_authority = rejection.car_authority)
   | Ok _ -> Alcotest.fail "completion rejection codec changed payload shape"
   | Error msg ->
     Alcotest.fail ("completion rejection codec failed: " ^ msg));
  let operator_rejection_stimulus =
    { rejection_stimulus with
      payload =
        Completion_authority_rejected
          { rejection with
            car_authority =
              Masc_domain.Human_operator { operator_id = "operator-rejected" }
          }
    }
  in
  (match stimulus_of_yojson (stimulus_to_yojson operator_rejection_stimulus) with
   | Ok
       { payload =
           Completion_authority_rejected
             { car_authority = Masc_domain.Human_operator { operator_id }; _ }
       ; _
       } ->
     assert (String.equal operator_id "operator-rejected")
   | Ok _ -> Alcotest.fail "operator rejection codec changed authority provenance"
   | Error msg ->
     Alcotest.fail ("operator rejection codec failed: " ^ msg));
  let rejection_event =
    match
      Masc.Keeper_world_observation.pending_board_event_of_stimulus ~base_path:(Filename.get_temp_dir_name ())
        ~meta:(event_queue_test_meta "producer" "trace-producer")
        rejection_stimulus
    with
    | Ok (Some event) -> event
    | Ok None -> Alcotest.fail "completion rejection produced no prompt event"
    | Error _ -> Alcotest.fail "completion rejection prompt projection failed"
  in
  assert (
    match rejection_event.event_kind with
    | Masc.Keeper_world_observation.Completion_authority_rejected decoded ->
      decoded = rejection
    | _ -> false);
  assert (String.equal rejection_event.post_id rejection_stimulus.post_id);
  assert (String_util.string_contains_substring ~needle:rejection.car_reason (Option.get rejection_event.preview));
  assert (
    not (Masc.Keeper_world_observation.is_board_activity_event rejection_event));
  assert (
    not
      (Masc.Keeper_world_observation.is_scheduled_automation_event rejection_event));
  assert (
    Masc.Keeper_world_observation.is_completion_authority_rejection_event
      rejection_event);
  assert (
    match
      Masc.Keeper_heartbeat_stimulus_intake.event_queue_trigger_of_stimulus
        rejection_stimulus
    with
    | Some
        Masc.Keeper_world_observation.Completion_authority_rejection_stimulus ->
      true
    | _ -> false);
  assert (
    stimulus_identity_equal
      rejection_stimulus
      { rejection_stimulus with arrived_at = 11.0 });
  assert (
    not
      (stimulus_identity_equal
         rejection_stimulus
         { rejection_stimulus with
           payload =
             Completion_authority_rejected
               { rejection with car_reason = "different reason" }
         }));

  (* The approval twin mirrors the rejection block above: typed fields survive
     the codec, the projection is not Board activity, the trigger is its own
     constructor (never a rejection), and identity ignores arrival time. *)
  let outcome : task_outcome =
    { to_task_id = "task-approved"
    ; to_producer = "polisher"
    ; to_verification_id = "vrf-approved"
    ; to_authority = Masc_domain.System_llm_agent { agent_run_id = "judge-approved" }
    }
  in
  let outcome_stimulus : stimulus =
    { post_id = task_outcome_post_id outcome
    ; urgency = Immediate
    ; arrived_at = 20.0
    ; payload = Task_outcome outcome
    }
  in
  assert (
    String.equal (payload_kind_label outcome_stimulus.payload) "task_outcome");
  (* task id alone: an approval is terminal, so [task_outcome_post_id] leaves
     the verification id out of the identity on purpose. Keeping it here would
     make a re-verification of the same task a separate post. *)
  assert (String.equal outcome_stimulus.post_id "task-outcome:task-approved");
  (match stimulus_of_yojson (stimulus_to_yojson outcome_stimulus) with
   | Ok
       { payload =
           Task_outcome { to_task_id; to_verification_id; to_authority }
       ; _
       } ->
     assert (String.equal to_task_id "task-approved");
     assert (String.equal to_verification_id "vrf-approved");
     assert (to_authority = outcome.to_authority)
   | Ok _ -> Alcotest.fail "task outcome codec changed payload shape"
   | Error msg -> Alcotest.fail ("task outcome codec failed: " ^ msg));
  let outcome_event =
    match
      Masc.Keeper_world_observation.pending_board_event_of_stimulus ~base_path:(Filename.get_temp_dir_name ())
        ~meta:(event_queue_test_meta "producer" "trace-producer")
        outcome_stimulus
    with
    | Ok (Some event) -> event
    | Ok None -> Alcotest.fail "task outcome produced no prompt event"
    | Error _ -> Alcotest.fail "task outcome prompt projection failed"
  in
  assert (
    match outcome_event.event_kind with
    | Masc.Keeper_world_observation.Task_outcome decoded -> decoded = outcome
    | _ -> false);
  assert (String.equal outcome_event.post_id outcome_stimulus.post_id);
  assert (
    String_util.string_contains_substring
      ~needle:"approved"
      (Option.get outcome_event.title));
  assert (
    not (Masc.Keeper_world_observation.is_board_activity_event outcome_event));
  assert (
    not
      (Masc.Keeper_world_observation.is_scheduled_automation_event outcome_event));
  assert (
    not
      (Masc.Keeper_world_observation.is_completion_authority_rejection_event
         outcome_event));
  assert (Option.is_none
      (Masc.Keeper_heartbeat_stimulus_intake.event_queue_trigger_of_stimulus outcome_stimulus));
  assert (
    stimulus_identity_equal
      outcome_stimulus
      { outcome_stimulus with arrived_at = 21.0 });

  (* --- queue operations preserved --- *)
  let board_stim =
    { post_id = "p1"; urgency = Normal; arrived_at = 0.0; payload = board_payload () }
  in
  test_projection_waits_for_intake_off_the_pool ~source:board_stim;
  test_async_transition_page ~source:board_stim;
  test_transition_outbox_resume ~source:board_stim;
  (* P0-6: a blocked Transfer_accepted head (target shutdown-fenced) must not
     HoL-starve independent trailing outbox transfers, while still surfacing the
     head error and converging cleanly once the target fence rolls back. *)
  (let base_path = temp_dir "transition-outbox-hol-nonblocking" in
   Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
     let stim_blocked = { board_stim with post_id = "hol-blocked-post" } in
     let stim_healthy = { board_stim with post_id = "hol-healthy-post" } in
     stage_transfer ~base_path ~from_keeper:"hol-source" ~to_keeper:"hol-blocked-target"
       ~source:stim_blocked ~operation_id:"hol-op-blocked";
     stage_transfer ~base_path ~from_keeper:"hol-source" ~to_keeper:"hol-healthy-target"
       ~source:stim_healthy ~operation_id:"hol-op-healthy";
     let pending_count () =
       load_queue_state ~base_path ~keeper_name:"hol-source"
       |> Keeper_event_queue_state.transition_outbox
       |> List.length
     in
     Alcotest.(check int) "both transfers staged in source outbox" 2 (pending_count ());
     with_strict_executor ~domain_count:1 (fun () ->
       let shutdown_op = Masc.Keeper_shutdown_types.Operation_id.generate () in
       (match
          Masc.Keeper_shutdown_intake_fence.begin_shutdown
            ~base_path
            ~keeper_name:"hol-blocked-target"
            ~operation_id:shutdown_op
        with
        | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
        | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
          Alcotest.fail "blocked target was already reserved");
       Fun.protect
         ~finally:(fun () ->
           ignore
             (Masc.Keeper_shutdown_intake_fence.rollback_shutdown
                ~base_path
                ~keeper_name:"hol-blocked-target"
                ~operation_id:shutdown_op
              : Masc.Keeper_shutdown_intake_fence.rollback_result))
         (fun () ->
            (match
               Masc.Keeper_event_queue_recovery.project_owner_result
                 ~base_path
                 ~keeper_name:"hol-source"
             with
             | Error (Masc.Keeper_event_queue_recovery.Owner_shutdown_reserved actual) ->
               Alcotest.(check bool)
                 "blocked target surfaces exact shutdown operation"
                 true
                 (Masc.Keeper_shutdown_types.Operation_id.equal shutdown_op actual)
             | Ok _ -> Alcotest.fail "expected blocked target transfer to surface error"
             | Error other ->
               Alcotest.failf
                 "expected Owner_shutdown_reserved for hol-blocked-target, got %s"
                 (Masc.Keeper_event_queue_recovery.projection_error_to_string other));
            Alcotest.(check int)
              "healthy trailing transfer retired despite blocked head"
              1
              (pending_count ());
            Alcotest.(check bool)
              "healthy target received its transfer without HoL starvation"
              true
              (registry_snapshot ~base_path "hol-healthy-target"
               |> Keeper_event_queue.to_list
               |> List.exists (Keeper_event_queue.stimulus_identity_equal stim_healthy)));
       (* Once the blocked target's fence rolls back, the head converges too. *)
       (match
          Masc.Keeper_event_queue_recovery.project_owner_result
            ~base_path
            ~keeper_name:"hol-source"
        with
        | Ok Masc.Keeper_event_queue_recovery.Transition_converged -> ()
        | Ok _ -> Alcotest.fail "expected blocked head to converge after rollback"
        | Error other ->
          Alcotest.failf
            "expected blocked head to converge after rollback, got %s"
            (Masc.Keeper_event_queue_recovery.projection_error_to_string other));
       Alcotest.(check int) "source outbox fully drained after rollback" 0 (pending_count ());
       Alcotest.(check bool)
         "unblocked target received its transfer"
         true
         (registry_snapshot ~base_path "hol-blocked-target"
          |> Keeper_event_queue.to_list
          |> List.exists (Keeper_event_queue.stimulus_identity_equal stim_blocked)))));
  let bootstrap_stim =
    { post_id = "bootstrap"; urgency = Normal; arrived_at = 0.0; payload = Bootstrap }
  in
  let duplicate_bootstrap_stim =
    { bootstrap_stim with arrived_at = 42.0 }
  in
  let ghost_stim =
    { post_id = "ghost"; urgency = Low; arrived_at = 0.0; payload = Bootstrap }
  in
  let q = empty in
  assert (is_empty q);
  let q = enqueue q board_stim in
  let q = enqueue q bootstrap_stim in
  assert (length q = 2);
  assert (stimulus_identity_equal bootstrap_stim duplicate_bootstrap_stim);
  assert (List.length (uniq_stimuli [ bootstrap_stim; duplicate_bootstrap_stim ]) = 1);
  let stim, q =
    match dequeue q with
    | Some s -> s
    | None -> Alcotest.fail "dequeue should return item"
  in
  assert (String.equal stim.post_id "p1");
  assert (length q = 1);

  (* --- durable snapshot codec: preserves FIFO order and typed payloads --- *)
  let queue_for_snapshot =
    let q = enqueue empty board_stim in
    let q = enqueue q bootstrap_stim in
    let q =
      enqueue
        q
         { post_id = "np1"
         ; urgency = Immediate
         ; arrived_at = 1.5
         ; payload = Bootstrap
         }
    in
    enqueue
      q
         { post_id = "fp1"
         ; urgency = Low
         ; arrived_at = 2.5
         ; payload =
             Delegate_completed
               { dc_operation_id = "operation-2"
               ; dc_keeper = "delegate"
               ; dc_terminal = Delegate_failed "denied"
               ; dc_writers = None
               }
         }
  in
  let queue_for_snapshot =
    enqueue
      queue_for_snapshot
      { post_id = "sp1"
      ; urgency = Normal
      ; arrived_at = 3.5
      ; payload = Schedule_due scheduled_wake
      }
  in
  let restored =
    match queue_of_yojson (queue_to_yojson queue_for_snapshot) with
    | Ok queue -> queue
    | Error msg -> Alcotest.fail ("queue snapshot round-trip failed: " ^ msg)
  in
  assert (length restored = 5);
  let first, restored =
    match dequeue restored with
    | Some item -> item
    | None -> Alcotest.fail "snapshot restore should preserve first item"
  in
  assert (String.equal first.post_id "p1");
  let second, restored =
    match dequeue restored with
    | Some item -> item
    | None -> Alcotest.fail "snapshot restore should preserve second item"
  in
  assert (String.equal second.post_id "bootstrap");
  let third, restored =
    match dequeue restored with
    | Some item -> item
    | None -> Alcotest.fail "snapshot restore should preserve third item"
  in
  assert (String.equal third.post_id "np1");
  assert (
    match third.payload with
    | Bootstrap -> true
    | _ -> false);
  let fourth, restored =
    match dequeue restored with
    | Some item -> item
    | None -> Alcotest.fail "snapshot restore should preserve fourth item"
  in
  assert (String.equal fourth.post_id "fp1");
  assert (
    match fourth.payload with
    | Delegate_completed { dc_operation_id; dc_terminal = Delegate_failed detail; _ } ->
      String.equal dc_operation_id "operation-2" && String.equal detail "denied"
    | _ -> false);
  let fifth, restored =
    match dequeue restored with
    | Some item -> item
    | None -> Alcotest.fail "snapshot restore should preserve fifth item"
  in
  assert (String.equal fifth.post_id "sp1");
  assert (
    match fifth.payload with
    | Schedule_due wake ->
      String.equal wake.schedule_id scheduled_wake.schedule_id
      && String.equal wake.message scheduled_wake.message
    | _ -> false);
  assert (is_empty restored);
  (match queue_of_yojson (`Assoc [ "schema", `String "wrong"; "items", `List [] ]) with
   | Ok _ -> Alcotest.fail "wrong queue snapshot schema should be rejected"
   | Error _ -> ());

  (* --- durable snapshot store: persist/load and empty dequeue state --- *)
  let base_path = temp_dir "keeper-event-queue-persistence" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-test" in
      let q = enqueue empty board_stim |> fun q -> enqueue q bootstrap_stim in
      Keeper_event_queue_persistence.persist ~base_path ~keeper_name q;
      assert (Sys.file_exists (snapshot_path ~base_path ~keeper_name));
      let restored = Keeper_event_queue_persistence.load ~base_path ~keeper_name in
      assert (length restored = 2);
      let first, rest =
        match dequeue restored with
        | Some item -> item
        | None -> Alcotest.fail "persisted queue should restore first stimulus"
      in
      assert (String.equal first.post_id "p1");
      Keeper_event_queue_persistence.persist ~base_path ~keeper_name rest;
      let second, rest =
        match dequeue (Keeper_event_queue_persistence.load ~base_path ~keeper_name) with
        | Some item -> item
        | None -> Alcotest.fail "persisted queue should restore second stimulus"
      in
      assert (String.equal second.post_id "bootstrap");
      Keeper_event_queue_persistence.persist ~base_path ~keeper_name rest;
      assert (is_empty (Keeper_event_queue_persistence.load ~base_path ~keeper_name)));

  (* --- transfer recovery: the source outbox is not retired until the exact
         target projection is durable, so a lost HTTP recovery operation is
         repaired by the canonical maintenance sweep. --- *)
  let base_path = temp_dir "keeper-event-queue-transfer-recovery" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-transfer-recovery-source" in
      let to_keeper = "keeper-transfer-recovery-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"recover-transfer-target";
      Alcotest.(check int)
        "source outbox awaits target projection"
        1
        (load_queue_state ~base_path ~keeper_name:from_keeper
         |> Keeper_event_queue_state.transition_outbox
         |> List.length);
      Alcotest.(check int)
        "target is empty before recovery"
        0
        (registry_snapshot ~base_path to_keeper |> Keeper_event_queue.length);
      (match
         project_transition_canonically
           ~base_path
           ~keeper_name:from_keeper
           ~transition_id:"unused"
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let recovered_target = load_queue_state ~base_path ~keeper_name:to_keeper in
      Alcotest.(check int)
        "source outbox retires after target projection"
        0
        (load_queue_state ~base_path ~keeper_name:from_keeper
         |> Keeper_event_queue_state.transition_outbox
         |> List.length);
      Alcotest.(check int)
        "target receives the exact transferred source"
        1
        (Keeper_event_queue_state.pending recovered_target |> Keeper_event_queue.length);
      Alcotest.(check int)
        "target accounts the transfer operation durably"
        1
        (Keeper_event_queue_state.accepted_transfer_projections recovered_target
         |> List.length));

  (* A target shutdown reservation owns the same durable-intake fence as every
     transfer producer, so no caller can recreate the purged target queue. *)
  let base_path = temp_dir "keeper-event-queue-transfer-shutdown-fence" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-transfer-shutdown-source" in
      let to_keeper = "keeper-transfer-shutdown-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"transfer-during-target-shutdown";
      let transfer =
        match
          load_queue_state ~base_path ~keeper_name:from_keeper
          |> Keeper_event_queue_state.transition_outbox
        with
        | [ { receipt = { transition = Transfer_accepted transfer; _ }; _ } ] ->
          transfer
        | _ -> Alcotest.fail "staged transfer authority was not recoverable"
      in
      let shutdown_operation_id =
        Masc.Keeper_shutdown_types.Operation_id.generate ()
      in
      (match
         Masc.Keeper_shutdown_intake_fence.begin_shutdown
           ~base_path
           ~keeper_name:to_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
       | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
         Alcotest.fail "fresh target shutdown was already reserved");
      Fun.protect
        ~finally:(fun () ->
          ignore
            (Masc.Keeper_shutdown_intake_fence.rollback_shutdown
               ~base_path
               ~keeper_name:to_keeper
               ~operation_id:shutdown_operation_id
              : Masc.Keeper_shutdown_intake_fence.rollback_result))
        (fun () ->
           (match
              Masc.Keeper_registry_event_queue
              .project_accepted_transfer_durable_result
                ~base_path
                to_keeper
                ~transfer
            with
            | Masc.Keeper_registry_event_queue
              .Transfer_projection_shutdown_reserved actual_operation_id ->
              Alcotest.(check bool)
                "transfer reports exact shutdown owner"
                true
                (Masc.Keeper_shutdown_types.Operation_id.equal
                   shutdown_operation_id
                   actual_operation_id)
            | _ -> Alcotest.fail "target transfer bypassed shutdown fence");
           let target_state = load_queue_state ~base_path ~keeper_name:to_keeper in
           Alcotest.(check int)
             "shutdown-fenced transfer writes no target stimulus"
             0
             (Keeper_event_queue_state.pending target_state
              |> Keeper_event_queue.length);
           Alcotest.(check int)
             "shutdown-fenced transfer writes no target receipt"
             0
             (Keeper_event_queue_state.accepted_transfer_projections target_state
              |> List.length)));

  (* A committed source outbox must not recreate a target after purge releases
     its in-memory fence. The persisted transfer authority is bound to the
     exact target generation/trace, so absent metadata fails before enqueue. *)
  let base_path = temp_dir "keeper-event-queue-post-purge-transfer-recovery" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-post-purge-transfer-source" in
      let to_keeper = "keeper-post-purge-transfer-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"post-purge-transfer-recovery";
      let config = Masc.Workspace.default_config base_path in
      let shutdown_operation_id =
        Masc.Keeper_shutdown_types.Operation_id.generate ()
      in
      (match
         Masc.Keeper_shutdown_intake_fence.begin_shutdown
           ~base_path
           ~keeper_name:to_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
       | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
         Alcotest.fail "fresh post-purge target was already reserved");
      (match
         Masc.Keeper_meta_store.remove_snapshot config ~name:to_keeper
       with
       | Ok () -> ()
       | Error error -> Alcotest.fail error);
      (match
         Masc.Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name:to_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Rolled_back -> ()
       | Masc.Keeper_shutdown_intake_fence.Not_reserved
       | Masc.Keeper_shutdown_intake_fence.Reserved_by_other _ ->
         Alcotest.fail "post-purge target fence was not released");
      (match
         with_strict_executor
         @@ fun () ->
         Masc.Keeper_event_queue_recovery.project_owner_result
           ~base_path
           ~keeper_name:from_keeper
       with
       | Error
           (Masc.Keeper_event_queue_recovery.Target_transfer_projection_failed
              { target_keeper; detail }) ->
         Alcotest.(check string) "post-purge failure target" to_keeper target_keeper;
         Alcotest.(check string)
           "post-purge failure names missing metadata"
           "target Keeper metadata is absent"
           detail
       | Error error ->
         Alcotest.fail
           (Masc.Keeper_event_queue_recovery.projection_error_to_string error)
       | Ok _ -> Alcotest.fail "post-purge recovery recreated the target queue");
      Alcotest.(check bool)
        "post-purge recovery writes no target snapshot"
        false
        (Sys.file_exists (snapshot_path ~base_path ~keeper_name:to_keeper)));

  (* Source ownership changes use the same durable-intake authority as schedule
     retry repair. A shutdown reservation is the observable proof that a source
     transfer cannot bypass that authority. *)
  let base_path = temp_dir "keeper-event-queue-source-transfer-shutdown-fence" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-source-transfer-shutdown-source" in
      let to_keeper = "keeper-source-transfer-shutdown-target" in
      let source = board_stim in
      (match
         Masc.Keeper_registry_event_queue.enqueue_durable_result
           ~base_path
           from_keeper
           source
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let selection =
        match
          load_queue_state ~base_path ~keeper_name:from_keeper
          |> Keeper_event_queue_state.pending_selections
        with
        | [ selection ] -> selection
        | _ -> Alcotest.fail "source transfer fixture did not contain one pending item"
      in
      let transfer : Masc.Keeper_registry_event_queue.accepted_transfer =
        let target_meta = event_queue_test_meta to_keeper ("trace-" ^ to_keeper) in
        { source = selection.source
        ; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "source-transfer-during-shutdown"
        ; from_keeper
        ; to_keeper
        ; target_trace_id = target_meta.runtime.trace_id
        }
      in
      let shutdown_operation_id =
        Masc.Keeper_shutdown_types.Operation_id.generate ()
      in
      (match
         Masc.Keeper_shutdown_intake_fence.begin_shutdown
           ~base_path
           ~keeper_name:from_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
       | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
         Alcotest.fail "fresh source shutdown was already reserved");
      Fun.protect
        ~finally:(fun () ->
          ignore
            (Masc.Keeper_shutdown_intake_fence.rollback_shutdown
               ~base_path
               ~keeper_name:from_keeper
               ~operation_id:shutdown_operation_id
              : Masc.Keeper_shutdown_intake_fence.rollback_result))
        (fun () ->
           (match
              Masc.Keeper_registry_event_queue.transfer_pending_accepted_result
                ~base_path
                from_keeper
                ~applied_at:31.0
                ~transfer
            with
            | Error
                (Masc.Keeper_registry_event_queue.Transfer_pending_shutdown_reserved
                   actual_operation_id) ->
              Alcotest.(check bool)
                "source transfer reports exact shutdown owner"
                true
                (Masc.Keeper_shutdown_types.Operation_id.equal
                   shutdown_operation_id
                   actual_operation_id)
            | Error
                (Masc.Keeper_registry_event_queue.Transfer_pending_storage_error detail) ->
              Alcotest.fail detail
            | Ok _ -> Alcotest.fail "source transfer bypassed shutdown fence");
           Alcotest.(check int)
             "shutdown-fenced source transfer retains pending work"
             1
             (registry_snapshot ~base_path from_keeper |> Keeper_event_queue.length)));

  (* A source shutdown reservation fences the whole recovery transaction. The
     worker cannot load an outbox and later recreate source or target artifacts
     after the shutdown join has allowed purge to continue. *)
  let base_path = temp_dir "keeper-event-queue-source-shutdown-fence" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-source-shutdown-source" in
      let to_keeper = "keeper-source-shutdown-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"recovery-during-source-shutdown";
      let target_dir =
        Filename.concat
          (Common.keepers_runtime_dir_of_base ~base_path)
          to_keeper
      in
      Alcotest.(check bool)
        "target artifacts are absent before source recovery"
        false
        (Sys.file_exists target_dir);
      let shutdown_operation_id =
        Masc.Keeper_shutdown_types.Operation_id.generate ()
      in
      (match
         Masc.Keeper_shutdown_intake_fence.begin_shutdown
           ~base_path
           ~keeper_name:from_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
       | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
         Alcotest.fail "fresh source shutdown was already reserved");
      Fun.protect
        ~finally:(fun () ->
          ignore
            (Masc.Keeper_shutdown_intake_fence.rollback_shutdown
               ~base_path
               ~keeper_name:from_keeper
               ~operation_id:shutdown_operation_id
              : Masc.Keeper_shutdown_intake_fence.rollback_result))
        (fun () ->
           (match
              with_strict_executor
              @@ fun () ->
              Masc.Keeper_event_queue_recovery.project_owner_result
                ~base_path
                ~keeper_name:from_keeper
            with
            | Error
                (Masc.Keeper_event_queue_recovery.Owner_shutdown_reserved
                   actual_operation_id) ->
              Alcotest.(check bool)
                "recovery reports exact source shutdown owner"
                true
                (Masc.Keeper_shutdown_types.Operation_id.equal
                   shutdown_operation_id
                   actual_operation_id)
            | Error error ->
              Alcotest.fail
                (Masc.Keeper_event_queue_recovery.projection_error_to_string error)
            | Ok _ -> Alcotest.fail "source recovery bypassed shutdown fence");
           let budget =
             match
               Masc.Keeper_event_queue_recovery.owner_budget ~max_owners:10
             with
             | Ok budget -> budget
             | Error error ->
               Alcotest.fail
                 (Masc.Keeper_event_queue_recovery.owner_budget_error_to_string
                    error)
           in
           let report =
             (with_strict_executor @@ fun () ->
                Masc.Keeper_event_queue_recovery.project_discovered_bounded
                  ~base_path
                  ~budget
                  ~cursor:Masc.Keeper_event_queue_recovery.initial_sweep_cursor)
               .report
           in
           Alcotest.(check int)
             "shutdown reservation is a typed deferral"
             1
             report.shutdown_reserved;
           Alcotest.(check int)
             "shutdown reservation is not a projection failure"
             0
             (List.length report.failures);
           Alcotest.(check bool)
             "shutdown-fenced recovery creates no target artifacts"
             false
             (Sys.file_exists target_dir);
           Alcotest.(check int)
             "shutdown-fenced recovery retains source outbox"
             1
             (load_queue_state ~base_path ~keeper_name:from_keeper
              |> Keeper_event_queue_state.transition_outbox
              |> List.length)));

  (* Recovery acquires the source and target intake fences as one ordered
     transaction. A target reservation therefore rejects recovery before the
     source outbox can be retired. *)
  let base_path = temp_dir "keeper-event-queue-recovery-target-shutdown-fence" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-recovery-target-shutdown-source" in
      let to_keeper = "keeper-recovery-target-shutdown-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"recovery-during-target-shutdown";
      let shutdown_operation_id =
        Masc.Keeper_shutdown_types.Operation_id.generate ()
      in
      (match
         Masc.Keeper_shutdown_intake_fence.begin_shutdown
           ~base_path
           ~keeper_name:to_keeper
           ~operation_id:shutdown_operation_id
       with
       | Masc.Keeper_shutdown_intake_fence.Reserved _ -> ()
       | Masc.Keeper_shutdown_intake_fence.Already_reserved _ ->
         Alcotest.fail "fresh recovery target shutdown was already reserved");
      Fun.protect
        ~finally:(fun () ->
          ignore
            (Masc.Keeper_shutdown_intake_fence.rollback_shutdown
               ~base_path
               ~keeper_name:to_keeper
               ~operation_id:shutdown_operation_id
              : Masc.Keeper_shutdown_intake_fence.rollback_result))
        (fun () ->
           (match
              with_strict_executor
              @@ fun () ->
              Masc.Keeper_event_queue_recovery.project_owner_result
                ~base_path
                ~keeper_name:from_keeper
            with
            | Error
                (Masc.Keeper_event_queue_recovery.Owner_shutdown_reserved
                   actual_operation_id) ->
              Alcotest.(check bool)
                "recovery reports exact target shutdown owner"
                true
                (Masc.Keeper_shutdown_types.Operation_id.equal
                   shutdown_operation_id
                   actual_operation_id)
            | Error error ->
              Alcotest.fail
                (Masc.Keeper_event_queue_recovery.projection_error_to_string error)
            | Ok _ -> Alcotest.fail "recovery bypassed the target shutdown fence");
           Alcotest.(check int)
             "target-fenced recovery retains source outbox"
             1
             (load_queue_state ~base_path ~keeper_name:from_keeper
              |> Keeper_event_queue_state.transition_outbox
              |> List.length);
           Alcotest.(check int)
             "target-fenced recovery writes no target stimulus"
             0
             (load_queue_state ~base_path ~keeper_name:to_keeper
              |> Keeper_event_queue_state.pending
              |> Keeper_event_queue.length)));

  (* --- transfer recovery failure: target storage failure is typed and keeps
         the source outbox authoritative for a later retry. --- *)
  let base_path = temp_dir "keeper-event-queue-transfer-recovery-failure" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-transfer-recovery-failure-source" in
      let to_keeper = "keeper-transfer-recovery-failure-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"recover-transfer-target-failure";
      let target_path =
        Filename.concat
          (Common.keepers_runtime_dir_of_base ~base_path)
          to_keeper
      in
      write_file target_path "directory blocker";
      (match
         with_strict_executor
         @@ fun () ->
         Masc.Keeper_event_queue_recovery.project_owner_result
           ~base_path
           ~keeper_name:from_keeper
       with
       | Error
           (Masc.Keeper_event_queue_recovery.Target_transfer_projection_failed
              { target_keeper; detail }) ->
         Alcotest.(check string)
           "typed target keeper"
           to_keeper
           target_keeper;
         Alcotest.(check bool)
           "typed storage detail"
           true
           (String.length detail > 0)
       | Error error ->
         Alcotest.fail
           (Masc.Keeper_event_queue_recovery.projection_error_to_string error)
       | Ok _ -> Alcotest.fail "target storage failure retired the source outbox");
      Alcotest.(check int)
        "failed target projection retains source outbox"
        1
        (load_queue_state ~base_path ~keeper_name:from_keeper
         |> Keeper_event_queue_state.transition_outbox
         |> List.length));

  (* --- a stale recovery worker cannot retire a newer transfer after it
         projected the target for an earlier transition. --- *)
  let base_path = temp_dir "keeper-event-queue-transfer-recovery-stale-worker" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let from_keeper = "keeper-transfer-recovery-stale-source" in
      let to_keeper = "keeper-transfer-recovery-stale-target" in
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:board_stim
        ~operation_id:"recover-transfer-first";
      let first_transition_id =
        match
          load_queue_state ~base_path ~keeper_name:from_keeper
          |> Keeper_event_queue_state.transition_outbox
        with
        | [ entry ] -> entry.receipt.transition_id
        | _ -> Alcotest.fail "first transfer did not stage one outbox entry"
      in
      (match
         Masc.Keeper_reaction_ledger.project_event_queue_transition_outbox_result
           ~base_path
           ~keeper_name:from_keeper
           ~expected_transition_id:first_transition_id
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      stage_transfer
        ~base_path
        ~from_keeper
        ~to_keeper
        ~source:bootstrap_stim
        ~operation_id:"recover-transfer-second";
      let second_transition_id =
        match
          load_queue_state ~base_path ~keeper_name:from_keeper
          |> Keeper_event_queue_state.transition_outbox
        with
        | [ entry ] -> entry.receipt.transition_id
        | _ -> Alcotest.fail "second transfer did not stage one outbox entry"
      in
      (* #54351 lifted the transition outbox to a FIFO and made projecting an
         already-retired transition_id a typed idempotent success. That contract
         is pinned in test_keeper_event_queue_state_v2.ml ("Projecting an
         already-retired transition_id while another entry (#1) remains queued
         must return Ok () idempotently without passing #1 to
         append_before_retire"). This stale worker therefore reports Ok (); what
         must not change is that it neither retired nor projected the newer
         transfer, which is asserted on the outbox itself below. *)
      (match
         Masc.Keeper_reaction_ledger.project_event_queue_transition_outbox_result
           ~base_path
           ~keeper_name:from_keeper
           ~expected_transition_id:first_transition_id
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      (* The stale id must not reach append_before_retire either: an already
         retired transition has no entry left to project, so a stale worker
         cannot consume the newer transfer's projection. *)
      let stale_appends = ref 0 in
      (match
         Keeper_event_queue_persistence.project_transition_outbox_entry_result
           ~transition_id:first_transition_id
           ~append_before_retire:(fun _ (entry : Keeper_event_queue_state.outbox_entry) ->
             incr stale_appends;
             Alcotest.failf
               "stale recovery projected the newer transfer %s"
               entry.receipt.transition_id)
           ~retain_previous:(fun _ -> true)
           ~base_path
           ~keeper_name:from_keeper
       with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int) "stale recovery appended no projection" 0 !stale_appends;
      let retained_transition_id =
        match
          load_queue_state ~base_path ~keeper_name:from_keeper
          |> Keeper_event_queue_state.transition_outbox
        with
        | [ entry ] -> entry.receipt.transition_id
        | _ -> Alcotest.fail "stale recovery did not preserve one outbox entry"
      in
      Alcotest.(check string)
        "newer transfer remains authoritative"
        second_transition_id
        retained_transition_id);

  (* --- strict persisted load rejects malformed current payloads and
         preserves the operator-reset evidence. --- *)
  (match
     stimulus_to_yojson
       { post_id = "duplicate-payload"
       ; urgency = Normal
       ; arrived_at = 9.0
       ; payload = delegate_payload ()
       }
   with
   | `Assoc fields ->
     let malformed =
       `Assoc
         (fields
          @ [ "payload", `Assoc [ "kind", `String "bootstrap" ] ])
     in
     (match stimulus_of_yojson malformed with
      | Error _ -> ()
      | Ok _ -> Alcotest.fail "stimulus with duplicate payload loaded")
   | _ -> Alcotest.fail "stimulus serializer did not emit an object");
  let duplicate_discriminator =
    stimulus_to_yojson
      { post_id = "duplicate-discriminator"
      ; urgency = Normal
      ; arrived_at = 9.5
      ; payload = delegate_payload ()
      }
    |> function
    | `Assoc stimulus_fields ->
      `Assoc
        (List.map
           (function
             | "payload", `Assoc payload_fields ->
               "payload", `Assoc (("kind", `String "bootstrap") :: payload_fields)
             | field -> field)
           stimulus_fields)
    | _ -> Alcotest.fail "stimulus serializer did not emit an object"
  in
  (match stimulus_of_yojson duplicate_discriminator with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "stimulus with duplicate payload kind loaded");
  let strict_queue =
    empty
    |> fun queue ->
    enqueue
      queue
      { post_id = "strict-persisted-delegate"
      ; urgency = Normal
      ; arrived_at = 10.0
      ; payload = delegate_payload ()
      }
  in
  let assert_strict_persisted_rejected ~label ~rewrite ~expected_detail =
    let base_path = temp_dir ("keeper-event-queue-" ^ label) in
    Fun.protect
      ~finally:(fun () -> Fs_compat.remove_tree base_path)
      (fun () ->
        let keeper_name = "strict-persisted-" ^ label in
        Keeper_event_queue_persistence.persist
          ~base_path
          ~keeper_name
          strict_queue;
        let path = snapshot_path ~base_path ~keeper_name in
        let malformed =
          read_file path
          |> Yojson.Safe.from_string
          |> rewrite
          |> Yojson.Safe.to_string
        in
        write_file path malformed;
        (* Present undecodable evidence must never be promoted to an empty
           authority, even when a later enqueue would otherwise succeed. *)
        (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
         | Error detail ->
             Option.iter (fun expected ->
               Alcotest.(check bool) (label ^ " exact rejection detail") true
                 (String_util.contains_substring detail expected)) expected_detail
         | Ok _ -> Alcotest.fail (label ^ " malformed snapshot accepted"));
        (match Keeper_event_queue_persistence.validate_existing_state_read_only_result
                 ~base_path ~keeper_name with
         | Error _ -> ()
         | Ok _ -> Alcotest.fail (label ^ " malformed read-only state accepted"));
        let transform_called = ref false in
        let published = ref false in
        (match Keeper_event_queue_persistence.update_result
                 ~base_path ~keeper_name
                 ~after_commit:(fun () -> published := true)
                 (fun _ -> transform_called := true; empty) with
         | Error _ -> ()
         | Ok () -> Alcotest.fail (label ^ " malformed snapshot overwritten"));
        Alcotest.(check bool) (label ^ " mutation did not begin") false !transform_called;
        Alcotest.(check bool) (label ^ " live state not published") false !published;
        Alcotest.(check string)
          (label ^ " evidence is not rewritten")
          malformed
          (read_file path))
  in
  assert_strict_persisted_rejected
    ~label:"unsupported-schema"
    ~rewrite:(function
      | `Assoc fields -> `Assoc (("schema", `String "unsupported-schema")
                                :: List.remove_assoc "schema" fields)
      | _ -> Alcotest.fail "snapshot was not an object")
    ~expected_detail:(Some "schema");
  assert_strict_persisted_rejected
    ~label:"missing-terminal"
    ~rewrite:(remove_payload_field ~kind:"keeper_delegate_completed" ~field:"terminal")
    ~expected_detail:(Some "terminal");
  let rewrite_delegate_payload ~label rewrite_fields =
    rewrite_payload_fields ~kind:"keeper_delegate_completed" ~label rewrite_fields
  in
  let rewrite_terminal rewrite_fields fields =
    List.map
      (function
        | "terminal", `Assoc terminal_fields ->
          "terminal", `Assoc (rewrite_fields terminal_fields)
        | field -> field)
      fields
  in
  assert_strict_persisted_rejected
    ~label:"payload-extra-fields"
    ~rewrite:
      (rewrite_delegate_payload
         ~label:"payload extra fields"
         (fun fields ->
            ("ok", `Bool true) :: ("answer", `String "conflicting answer") :: fields))
    ~expected_detail:None;
  assert_strict_persisted_rejected
    ~label:"terminal-extra-field"
    ~rewrite:
      (rewrite_delegate_payload
         ~label:"terminal extra field"
         (rewrite_terminal (fun fields -> ("unexpected", `String "value") :: fields)))
    ~expected_detail:None;
  assert_strict_persisted_rejected
    ~label:"terminal-duplicate-kind"
    ~rewrite:
      (rewrite_delegate_payload
         ~label:"terminal duplicate kind"
         (rewrite_terminal (fun fields -> ("kind", `String "failed") :: fields)))
    ~expected_detail:None;
  assert_strict_persisted_rejected
    ~label:"terminal-duplicate-message"
    ~rewrite:
      (rewrite_delegate_payload
         ~label:"terminal duplicate message"
         (rewrite_terminal (fun fields ->
            ("message", `String "conflicting message") :: fields)))
    ~expected_detail:None;
  assert_strict_persisted_rejected
    ~label:"unreadable-writers"
    ~rewrite:
      (rewrite_delegate_payload
         ~label:"unreadable writers"
         (fun fields -> ("writers", `List [ `String "user-1" ]) :: fields))
    ~expected_detail:(Some "writer identity");

  (* A row stored without writers reads as one nobody recorded, and is written
     back byte for byte: a source reference is the hash of the encoded row. *)
  let read_answer encoded =
    match stimulus_of_yojson encoded with
    | Ok ({ payload = Delegate_completed answer; _ } as row) -> row, answer
    | Ok _ -> Alcotest.fail "the answer decoded as another payload"
    | Error detail -> Alcotest.fail detail
  in
  let stored_without_writers =
    {|{"post_id":"keeper-delegate:operation-1","urgency":"normal","arrived_at_unix":11.0,"payload":{"kind":"keeper_delegate_completed","operation_id":"operation-1","keeper":"delegate","terminal":{"kind":"replied","message":"ok"}}}|}
  in
  let row, answer = read_answer (Yojson.Safe.from_string stored_without_writers) in
  Alcotest.(check bool) "nobody recorded the writers" true (Option.is_none answer.dc_writers);
  Alcotest.(check string) "the row keeps its bytes" stored_without_writers
    (Yojson.Safe.to_string (stimulus_to_yojson row));
  let writers =
    [ Outside_text_laws.Discord_account "user-1"
    ; Outside_text_laws.Slack_account (None, "U1")
    ; Outside_text_laws.Unknown_writer
    ]
  in
  let _, named =
    read_answer
      (stimulus_to_yojson
         { row with payload = Delegate_completed { answer with dc_writers = Some writers } })
  in
  Alcotest.(check bool) "the writers survive the queue" true (named.dc_writers = Some writers);

  (* --- Durable snapshot load preserves one row per exact stimulus identity. --- *)
  let base_path = temp_dir "keeper-event-queue-load-dedup" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-load-dedup-test" in
      let duplicated =
        empty
        |> fun q -> enqueue q bootstrap_stim
        |> fun q -> enqueue q duplicate_bootstrap_stim
      in
      Keeper_event_queue_persistence.persist ~base_path ~keeper_name duplicated;
      let restored = Keeper_event_queue_persistence.load ~base_path ~keeper_name in
      assert (length restored = 1);
      let only, rest = Option.get (dequeue restored) in
      assert (String.equal only.post_id "bootstrap");
      assert (is_empty rest));

  (* --- durable fleet summary: health can see pending work and oldest age. --- *)
  let base_path = temp_dir "keeper-event-queue-fleet-summary" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let pending_keeper = "keeper-event-queue-pending-summary-test" in
      let runnable_keeper = "keeper-event-queue-runnable-summary-test" in
      let old_pending = { board_stim with post_id = "old-pending"; arrived_at = 10.0 } in
      let newer_pending =
        { bootstrap_stim with post_id = "newer-pending"; arrived_at = 25.0 }
      in
      let runnable_pending =
        { ghost_stim with post_id = "runnable-pending"; arrived_at = 5.0 }
      in
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name:pending_keeper
        (empty |> fun q -> enqueue q old_pending |> fun q -> enqueue q newer_pending);
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name:runnable_keeper
        (enqueue empty runnable_pending);
      let runnable_snapshot = snapshot_path ~base_path ~keeper_name:runnable_keeper in
      let before_observation = read_file runnable_snapshot in
      let noise_keeper_dir =
        Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) "snapshotless"
      in
      Unix.mkdir noise_keeper_dir 0o755;
      let dot_noise_keeper_dir =
        Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) ".worktrees"
      in
      Unix.mkdir dot_noise_keeper_dir 0o755;
      let owner_lifecycle ~keeper_name =
        if String.equal keeper_name pending_keeper
        then Keeper_event_queue_persistence.Paused_dead
        else Keeper_event_queue_persistence.Runnable
      in
      let json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle
      in
      Alcotest.(check string) "age observation leaves durable snapshot bytes unchanged"
        before_observation (read_file runnable_snapshot);
      let residence = match json_field "queue_residence" json with
        | Some value -> value | None -> Alcotest.fail "queue residence missing" in
      Alcotest.(check string) "observation predates recorded admissions" "clock_observation_invalid"
        (string_field "reason" residence);
      Alcotest.(check bool) "residence is explicitly unknown, never source age" true
        (json_field "oldest_age_seconds" residence = Some `Null
         && string_field "status" residence = "unknown");
      Alcotest.(check int)
        "keeper_count excludes snapshotless runtime dirs"
        2
        (int_field "keeper_count" json);
      Alcotest.(check int) "pending_count" 3 (int_field "pending_count" json);
      Alcotest.(check int) "total_count" 3 (int_field "total_count" json);
      Alcotest.(check (float 0.001))
        "oldest_source_age_seconds"
        25.0
        (float_field "oldest_source_age_seconds" json);
      Alcotest.(check int)
        "runnable backlog count excludes paused owner"
        1
        (int_field "runnable_backlog_count" json);
      Alcotest.(check (float 0.001))
        "runnable oldest age excludes paused owner"
        25.0
        (float_field "runnable_oldest_source_age_seconds" json);
      Alcotest.(check int)
        "paused/dead backlog count"
        2
        (int_field "paused_dead_backlog_count" json);
      Alcotest.(check int)
        "paused/dead keeper count"
        1
        (List.length (list_field "paused_dead_by_keeper" json));
      Alcotest.(check (float 0.001))
        "paused/dead oldest age"
        20.0
        (float_field "paused_dead_oldest_source_age_seconds" json);
      (* A paused keeper is the operator's own standing decision, and this
         summary cannot tell a standing decision from a stalled owner: it only
         counts. It used to answer anyway -- as a boolean and again as a status
         string -- and the health surface read that answer back, cancelling the
         narrowing it had just applied. The counts below are the whole output;
         the verdict belongs to the surface that serves them. *)
      Alcotest.(check bool)
        "the durable summary states no verdict of its own"
        true
        (json_field "status" json = None
         && json_field "operator_action_required" json = None);
      Alcotest.(check int)
        "pending_by_keeper count"
        2
        (List.length (list_field "pending_by_keeper" json));
      let pending_summary = keeper_summary pending_keeper json in
      let runnable_summary = keeper_summary runnable_keeper json in
      Alcotest.(check int)
        "pending keeper pending"
        2
        (int_field "pending_count" pending_summary);
      Alcotest.(check string)
        "pending keeper lifecycle"
        "paused_dead"
        (string_field "owner_lifecycle" pending_summary);
      Alcotest.(check int)
        "runnable keeper reports its stimulus as pending"
        1
        (int_field "pending_count" runnable_summary);
      Alcotest.(check string)
        "runnable keeper lifecycle"
        "runnable"
        (string_field "owner_lifecycle" runnable_summary);
      Alcotest.(check (float 0.001))
        "runnable keeper oldest age"
        25.0
        (float_field "oldest_source_age_seconds" runnable_summary);
      let retained_disabled_json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Retained_disabled)
      in
      Alcotest.(check int)
        "disabled retention remains its own typed backlog"
        3
        (int_field "retained_disabled_backlog_count" retained_disabled_json);
      Alcotest.(check int)
        "disabled retention does not collapse into paused/dead"
        0
        (int_field "paused_dead_backlog_count" retained_disabled_json);
      let shutdown_fenced_json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Shutdown_fenced)
      in
      Alcotest.(check int)
        "shutdown fence remains its own typed backlog"
        3
        (int_field "shutdown_fenced_backlog_count" shutdown_fenced_json);
      Alcotest.(check int)
        "shutdown fence does not collapse into paused/dead"
        0
        (int_field "paused_dead_backlog_count" shutdown_fenced_json));

  (* --- durable fleet summary: corrupt queue snapshots must not look green. --- *)
  let base_path = temp_dir "keeper-event-queue-fleet-summary-corrupt" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-corrupt-summary-test" in
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name
        (empty |> fun q -> enqueue q board_stim);
      write_file (snapshot_path ~base_path ~keeper_name) "{not-json";
      let json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Runnable)
      in
      Alcotest.(check int)
        "corrupt summary read error count"
        1
        (int_field "read_error_count" json);
      let summary = keeper_summary keeper_name json in
      Alcotest.(check int)
        "corrupt keeper pending count fails closed"
        0
        (int_field "pending_count" summary);
      Alcotest.(check int)
        "corrupt keeper read errors"
        1
        (List.length (list_field "read_errors" summary)));

  (* --- durable fleet summary: missing lifecycle truth is not runnable. --- *)
  let base_path = temp_dir "keeper-event-queue-fleet-summary-lifecycle-missing" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-lifecycle-missing-summary-test" in
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name
        (empty |> fun q -> enqueue q board_stim);
      let json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Lifecycle_unknown
              "durable keeper metadata missing")
      in
      Alcotest.(check int)
        "unknown lifecycle is excluded from runnable backlog"
        0
        (int_field "runnable_backlog_count" json);
      Alcotest.(check int)
        "unknown lifecycle remains visible"
        1
        (int_field "unclassified_count" json);
      Alcotest.(check bool)
        "unknown lifecycle does not make readable queue counts incomplete"
        true
        (bool_field "counts_complete" json);
      Alcotest.(check int) "owner lookup failure is not a queue read error" 0
        (int_field "read_error_count" json);
      Alcotest.(check string) "raw summary carries the projection schema"
        Keeper_event_queue_schema.fleet_summary (string_field "schema" json);
      let summary = keeper_summary keeper_name json in
      Alcotest.(check string) "unknown lifecycle keeps its cause"
        "durable keeper metadata missing"
        (string_field "owner_lifecycle_detail" summary);
      (match list_field "unclassified_by_keeper" json with
       | [ backlog ] ->
         Alcotest.(check string) "backlog row also keeps the owner cause"
           "durable keeper metadata missing"
           (string_field "owner_lifecycle_detail" backlog)
       | _ -> Alcotest.fail "expected one unclassified keeper");
      (* Exercise the production producer and health consumer together; the
         hand-built health fixture had hidden this contradictory contract. *)
      let health =
        Server_routes_http_runtime_health_fleet.keeper_event_queue_health_dimensions
          ~source_unavailable:false json
      in
      let storage = Option.get (json_field "storage_integrity" health) in
      let work = Option.get (json_field "work_liveness" health) in
      Alcotest.(check string) "served health carries its projection schema"
        Keeper_event_queue_schema.fleet_health_summary (string_field "schema" health);
      Alcotest.(check string) "readable queue storage is healthy" "ok"
        (string_field "status" storage);
      Alcotest.(check string) "unclassified work remains a warning" "warning"
        (string_field "status" work);
      Alcotest.(check string) "unclassified work is blocked, not unreadable" "blocked"
        (string_field "state" work);
      Alcotest.(check bool) "unknown-owner backlog still needs an answer" true
        (bool_field "operator_action_required" health);
      Alcotest.(check bool) "only the work classification needs an answer" true
        (list_field "operator_action_reasons" health = [ `String "unclassified_backlog=1" ]));

  (* --- durable fleet summary: an empty orphan queue has no lifecycle-bound
     work to classify, so missing owner metadata is not a storage failure. --- *)
  let base_path = temp_dir "keeper-event-queue-fleet-summary-empty-orphan" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-empty-orphan-summary-test" in
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name
        empty;
      let json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Lifecycle_unknown
              "durable keeper metadata missing")
      in
      Alcotest.(check int)
        "empty orphan is discovered"
        1
        (int_field "keeper_count" json);
      let summary = keeper_summary keeper_name json in
      Alcotest.(check int)
        "empty orphan has no pending work"
        0
        (int_field "pending_count" summary);
      Alcotest.(check bool)
        "empty orphan keeper counts are complete"
        true
        (bool_field "counts_complete" summary);
      Alcotest.(check bool)
        "empty orphan counts are complete"
        true
        (bool_field "counts_complete" json);
      Alcotest.(check int)
        "empty orphan has no read error"
        0
        (int_field "read_error_count" json));

  (* --- durable fleet summary: unreadable primary evidence remains visible,
     and unavailable counts must not be presented as a known empty queue. --- *)
  let base_path = temp_dir "keeper-event-queue-fleet-summary-corrupt-orphan" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-corrupt-orphan-summary-test" in
      Keeper_event_queue_persistence.persist
        ~base_path
        ~keeper_name
        empty;
      write_file
        (snapshot_path ~base_path ~keeper_name)
        {|{"schema":"keeper.event_queue.state.v15"}|};
      let json =
        Keeper_event_queue_persistence.fleet_summary_json
          ~now:30.0
          ~base_path
          ~owner_lifecycle:(fun ~keeper_name:_ ->
            Keeper_event_queue_persistence.Lifecycle_unknown
              "durable keeper metadata missing")
      in
      Alcotest.(check bool)
        "corrupt orphan counts are incomplete"
        false
        (bool_field "counts_complete" json);
      Alcotest.(check bool)
        "corrupt orphan retains a read error"
        true
        (int_field "read_error_count" json > 0);
      let summary = keeper_summary keeper_name json in
      Alcotest.(check string) "corrupt queue also preserves the independent owner cause"
        "durable keeper metadata missing"
        (string_field "owner_lifecycle_detail" summary);
      let health =
        Server_routes_http_runtime_health_fleet.keeper_event_queue_health_dimensions
          ~source_unavailable:false json
      in
      let storage = Option.get (json_field "storage_integrity" health) in
      Alcotest.(check string) "unreadable queue storage remains degraded" "degraded"
        (string_field "status" storage);
      Alcotest.(check bool) "storage read error remains actionable" true
        (List.mem (`String "storage_read_error")
           (list_field "operator_action_reasons" health)));

  (* Build the meta through the shared fixture, not a hand-written object: it
     fills every field of the current schema from
     [Keeper_meta_json_current_schema.all_fields], so a schema change cannot
     leave this helper behind. The hand-written version drifted twice -- it
     passed the removed [last_model_used] (fixed in #26064) and supplies only
     three of the schema's required fields. *)
  let meta_for_keeper keeper_name trace_id =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_name; "trace_id", `String trace_id ])
    with
    | Ok meta -> meta
    | Error msg -> Alcotest.fail ("meta parse failed: " ^ msg)
  in

  (* One unreadable owner cannot register an empty projection or prevent a
     healthy sibling owner from registering and durably accepting work. *)
  let base_path = temp_dir "keeper-event-queue-owner-isolation" in
  Fun.protect
    ~finally:(fun () -> Masc.Keeper_registry.For_testing.clear (); Fs_compat.remove_tree base_path)
    (fun () ->
      Masc.Keeper_registry.For_testing.clear ();
      let bad = "undecodable-owner" and healthy = "healthy-owner" in
      let path = snapshot_path ~base_path ~keeper_name:bad in
      Fs_compat.mkdir_p (Filename.dirname path);
      let bytes = {|{"schema":"unsupported-schema","pending":[{"evidence":"retain"}]}|} in
      write_file path bytes;
      (match Masc.Keeper_registry.register_offline_if_admitted ~base_path bad
               (meta_for_keeper bad "trace-undecodable-owner") with
       | Error (Masc.Keeper_registry.Registration_event_queue_unavailable _) -> ()
       | Error _ -> Alcotest.fail "unexpected registration failure"
       | Ok _ -> Alcotest.fail "undecodable owner registered as empty");
      (match Masc.Keeper_registry.register_offline_if_admitted ~base_path healthy
               (meta_for_keeper healthy "trace-healthy-owner") with
       | Ok _ -> ()
       | Error _ -> Alcotest.fail "healthy sibling registration was blocked");
      (match Masc.Keeper_registry_event_queue.enqueue_durable_result
               ~base_path healthy board_stim with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int) "healthy owner durably accepts work" 1
        (length (registry_snapshot ~base_path healthy));
      Alcotest.(check string) "other owner evidence survives" bytes (read_file path));

  (* --- registry identity barrier: [base] and [base/.masc] must address one
     live atomic and the same durable owner. Two registrations followed by one
     enqueue through each alias used to leave two live entries whose snapshots
     overwrote each other on the shared canonical file. --- *)
  let base_path = temp_dir "keeper-event-queue-registry-base-alias" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-registry-base-alias-test" in
      let base_path_masc = Filename.concat base_path Common.masc_dirname in
      let meta = meta_for_keeper keeper_name "trace-event-queue-base-alias-test" in
      let queue_post_ids queue =
        Keeper_event_queue.to_list queue
        |> List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id)
      in
      Masc.Keeper_registry.For_testing.clear ();
      ignore (Masc.Keeper_registry.For_testing.register ~base_path keeper_name meta);
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:base_path_masc
           keeper_name
           meta);
      let base_entry =
        match Masc.Keeper_registry.get ~base_path keeper_name with
        | Some entry -> entry
        | None -> Alcotest.fail "base-path registry entry missing"
      in
      let masc_entry =
        match Masc.Keeper_registry.get ~base_path:base_path_masc keeper_name with
        | Some entry -> entry
        | None -> Alcotest.fail "base-path/.masc registry entry missing"
      in
      Alcotest.(check bool)
        "BasePath aliases resolve one live registry entry"
        true
        (base_entry == masc_entry);
      Alcotest.(check string)
        "registry stores canonical BasePath"
        base_path
        base_entry.base_path;
      Alcotest.(check int)
        "registry contains one canonical owner"
        1
        (List.length (Masc.Keeper_registry.all ()));
      Alcotest.(check int)
        "BasePath/.masc filter sees canonical owner"
        1
        (List.length (Masc.Keeper_registry.all ~base_path:base_path_masc ()));

      Masc.Keeper_registry_event_queue.enqueue ~base_path keeper_name board_stim;
      Masc.Keeper_registry_event_queue.enqueue
        ~base_path:base_path_masc
        keeper_name
        bootstrap_stim;
      let expected_post_ids = [ "p1"; "bootstrap" ] in
      Alcotest.(check (list string))
        "both aliases publish to one live atomic"
        expected_post_ids
        (registry_snapshot ~base_path keeper_name
         |> queue_post_ids);
      Alcotest.(check (list string))
        "both alias stimuli share one durable snapshot"
        expected_post_ids
        (Keeper_event_queue_persistence.load
           ~base_path:base_path_masc
           ~keeper_name
         |> queue_post_ids);

      Masc.Keeper_registry.For_testing.clear ();
      ignore
        (Masc.Keeper_registry.For_testing.register
           ~base_path:base_path_masc
           keeper_name
           meta);
      Alcotest.(check (list string))
        "restart through alias restores both stimuli"
        expected_post_ids
        (registry_snapshot
           ~base_path
           keeper_name
         |> queue_post_ids));

  (* --- critical delivery: one approval id cannot commit contradictory
     decisions across an acknowledgement retry. --- *)
  let base_path = temp_dir "keeper-event-queue-durable-decision-conflict" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-durable-decision-conflict-test" in
      let approved = hitl_stimulus Hitl_approved in
      let rejected = hitl_stimulus (Hitl_rejected "operator declined") in
      (match
         Masc.Keeper_registry_event_queue.enqueue_durable_result
           ~base_path
           keeper_name
           approved
       with
       | Ok () -> ()
       | Error msg -> Alcotest.fail ("initial durable decision failed: " ^ msg));
      (match
         Masc.Keeper_registry_event_queue.enqueue_durable_result
           ~base_path
           keeper_name
           rejected
       with
       | Error msg -> assert (String.length msg > 0)
       | Ok () -> Alcotest.fail "conflicting approval decision was accepted");
      match
        Keeper_event_queue_persistence.load ~base_path ~keeper_name
        |> Keeper_event_queue.to_list
      with
      | [ { payload = Hitl_resolved { decision = Hitl_approved; _ }; _ } ] -> ()
      | _ -> Alcotest.fail "first committed approval decision was not preserved");

  (* --- judged Board delivery: only the opaque candidate id participates in
     admission identity. Exact replay is idempotent; the same id carrying a
     different typed signal is an explicit conflict. --- *)
  let base_path = temp_dir "keeper-event-queue-board-attention-identity" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-board-attention-identity-test" in
      let first : Keeper_event_queue.stimulus =
        { post_id = "post-shared"
        ; urgency = Normal
        ; arrived_at = 10.0
        ; payload = board_attention_payload "candidate-exact"
        }
      in
      let replay = { first with arrived_at = 11.0 } in
      let other_admission =
        { first with
          payload = board_attention_payload ~admission:Judgment_failed "candidate-exact"
        }
      in
      let conflict =
        { first with
          payload = board_attention_payload ~content:"different" "candidate-exact"
        }
      in
      (match
         Masc.Keeper_registry_event_queue.enqueue_if_missing_durable_result
           ~base_path
           ~event_id:"candidate-exact"
           keeper_name
           first
       with
       | Masc.Keeper_registry_event_queue.Enqueued -> ()
       | _ -> Alcotest.fail "first exact Board-attention event was not enqueued");
      (match
         Masc.Keeper_registry_event_queue.enqueue_if_missing_durable_result
           ~base_path
           ~event_id:"candidate-exact"
           keeper_name
           replay
       with
       | Masc.Keeper_registry_event_queue.Already_present -> ()
       | _ -> Alcotest.fail "exact Board-attention replay was not idempotent");
      (* One candidate carries one admission: its failure fact never passes
         for the judged event already queued. *)
      (match
         Masc.Keeper_registry_event_queue.enqueue_if_missing_durable_result
           ~base_path
           ~event_id:"candidate-exact"
           keeper_name
           other_admission
       with
       | Masc.Keeper_registry_event_queue.Identity_conflict _ -> ()
       | _ -> Alcotest.fail "same candidate id with the other admission did not conflict");
      (match
         Masc.Keeper_registry_event_queue.enqueue_if_missing_durable_result
           ~base_path
           ~event_id:"candidate-exact"
           keeper_name
           conflict
       with
       | Masc.Keeper_registry_event_queue.Identity_conflict _ -> ()
       | _ -> Alcotest.fail "same candidate id with different payload did not conflict");
      (match
         Keeper_event_queue_persistence.load ~base_path ~keeper_name
         |> Keeper_event_queue.to_list
       with
       | [ { payload = Board_attention { signal = { content = "c"; _ }; _ }; _ } ] -> ()
       | _ -> Alcotest.fail "identity conflict changed the first durable payload");
      (* The consumer can ACK before the producer records consumption. *)
      let selection =
        match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
        | Ok [ selection ] -> selection
        | Ok _ -> Alcotest.fail "expected one Board selection"
        | Error detail -> Alcotest.fail detail
      in
      let module Registry = Masc.Keeper_registry_event_queue in
      (match Registry.ack_pending_result ~base_path keeper_name ~selection with
       | Ok () -> ()
       | Error detail -> Alcotest.fail detail);
      let retry = Registry.enqueue_if_missing_durable_result
          ~base_path ~event_id:"candidate-exact" keeper_name in
      (match retry replay with
       | Registry.Enqueued -> Alcotest.fail "Board producer replay recreated an ACKed event"
       | Registry.Already_present -> Alcotest.fail "ACKed Board event still appeared pending"
       | Registry.Already_retired -> ()
       | Registry.Receipt_unavailable detail
       | Registry.Identity_conflict detail | Registry.Storage_error detail -> Alcotest.fail detail);
      (match retry conflict with
       | Registry.Identity_conflict _ -> ()
       | _ -> Alcotest.fail "conflicting replay after ACK");
      match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
      | Ok [] -> ()
      | _ -> Alcotest.fail "Board replay changed the empty queue");

  (* --- critical delivery: a registered but non-running keeper still owns a
     durable lane; only the wake hint is phase-gated. --- *)
  let base_path = temp_dir "keeper-event-queue-durable-offline" in
  Fun.protect
    ~finally:(fun () ->
      Masc.Keeper_registry.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-durable-offline-test" in
      let meta = meta_for_keeper keeper_name "trace-durable-offline-test" in
      Masc.Keeper_registry.For_testing.clear ();
      ignore (Masc.Keeper_registry.register_offline ~base_path keeper_name meta);
      (match
         Masc.Keeper_registry_event_queue.enqueue_durable_result
           ~base_path
           keeper_name
           board_stim
       with
       | Ok () -> ()
       | Error msg -> Alcotest.fail ("offline durable enqueue failed: " ^ msg));
      assert (
        length (registry_snapshot ~base_path keeper_name) = 1);
      assert (Sys.file_exists (snapshot_path ~base_path ~keeper_name)));

  (* --- critical delivery: an unwritable path is an explicit error, never an
     acknowledged in-memory-only stimulus. --- *)
  let base_path = temp_dir "keeper-event-queue-durable-write-error" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      write_file (Filename.concat base_path ".masc") "directory blocker";
      match
        Masc.Keeper_registry_event_queue.enqueue_durable_result
          ~base_path
          "keeper-event-queue-durable-write-error-test"
          board_stim
      with
      | Error msg -> assert (String.length msg > 0)
      | Ok () -> Alcotest.fail "durable enqueue silently accepted an invalid path");

  (* --- critical delivery: a corrupt existing snapshot is preserved for
     operator repair instead of being silently replaced with a fresh queue. --- *)
  let base_path = temp_dir "keeper-event-queue-durable-corrupt-snapshot" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      let keeper_name = "keeper-event-queue-durable-corrupt-snapshot-test" in
      let path = snapshot_path ~base_path ~keeper_name in
      Fs_compat.mkdir_p (Filename.dirname path);
      write_file path "{not-json";
      match
        Masc.Keeper_registry_event_queue.enqueue_durable_result
          ~base_path
          keeper_name
          board_stim
      with
      | Error msg -> assert (String.length msg > 0)
      | Ok () -> Alcotest.fail "durable enqueue overwrote a corrupt snapshot");

  (* --- version contract: a snapshot written under the previous envelope is
     rejected, never decoded. Dropping a durable stimulus variant changes the
     persisted shape, so the cut rides on the schema version; a reader that
     still accepted the older string would meet payload kinds the current sum
     no longer carries. #29490 removed Goal_reconciliation_ready without
     turning this crank and four keepers could not boot. --- *)
  (match
     Keeper_event_queue_state.of_yojson
       (`Assoc
           [ "schema", `String "keeper.event_queue.state.v16"
           ; "revision", `Int 1
           ; "pending", `List []
           ; "last_transition", `Null
           ; "projected_dispositions", `List []
           ; "transition_outbox", `List []
           ; "accepted_transfer_projections", `List []
           ])
   with
   | Ok _ -> Alcotest.fail "prior-schema event queue snapshot was accepted"
   | Error message ->
     assert (
       String.equal
         message
         "unsupported keeper event queue state schema: keeper.event_queue.state.v16"))
