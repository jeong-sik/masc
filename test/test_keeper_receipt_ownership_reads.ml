(** Which run may read a retained receipt.

    A receipt a waiting chat execution owns is read by that execution alone.
    A run that completes acknowledges exactly the receipts it read, so another
    run's read would delete the receipt the owner waits for. These tests pin
    the filter through the outbox the runs read, with the owner record in the
    Keeper's chat operation journal. A real checkpoint transaction records
    the owner before a separate reader opens the journal. *)

open Alcotest
open Masc

module Background = Keeper_execute_background.For_testing
module Outbox = Keeper_client_tool_outbox
module Execution = Keeper_semantic_execution
module Scope = Keeper_execution_scope_id
module Chat = Keeper_chat_operation

let get = function Ok value -> value | Error detail -> fail detail
let store_ok = function Ok value -> value | Error error -> fail (Keeper_chat_operation_store.error_to_string error)
let keeper_name = "receipt-owner-reader"
let owned_request = "request-owned"
let free_request = "request-free"

let arguments =
  `Assoc [ "command", `String "sleep 30; echo done"; "run_in_background", `Bool true ]
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let base_path = Filename.temp_dir "receipt-ownership-" "" in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base_path);
  f base_path
;;

let retain base_path request_id =
  get
    (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
       ~base_path
       ~keeper_name
       (Background.receipt
          ~request_id
          ~arguments
          (Keeper_msg_async.Cut_off { reason = "The server stopped." })))
;;

let store_path base_path =
  Keeper_chat_operation_store.path_for_keeper
    ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
    ~keeper_name
;;

let task_scope name =
  Scope.direct_operation (get (Chat.Operation_id.of_string name))
;;

let waiting_task_owning ?(before_admission = Fun.id) base_path requests =
  let path = store_path base_path in
  let store = Keeper_chat_operation_store.open_or_create ~path |> store_ok in
  Fun.protect ~finally:(fun () -> Keeper_chat_operation_store.close store |> store_ok) (fun () ->
    let operation_id = get (Chat.Operation_id.of_string "waiting-task") in
    ignore
      (Keeper_chat_operation_queue.submit
         store
         ~now:1.
         ~operation_id
         ~source:(`Assoc [ "kind", `String "direct" ])
         ~input:(`Assoc [ "message", `String "wait for a background request" ])
       |> store_ok);
    let claimed =
      match Keeper_chat_operation_queue.claim_next store ~now:2. |> store_ok with
      | Some operation -> operation
      | None -> fail "the submitted task was not claimable"
    in
    let checkpoint =
      let trace_id = get (Keeper_id.Trace_id.of_string "receipt-ownership-trace") in
      match
        Keeper_checkpoint_ref.of_persisted
          ~trace_id
          ~turn_count:3
          ~sha256:(Agent_core_sha256.digest_string "checkpoint bytes")
      with
      | Ok reference -> reference
      | Error _ -> fail "checkpoint fixture rejected"
    in
    before_admission ();
    ignore
      (Keeper_chat_checkpoint_wait.defer_direct_checkpoint
         ~receipt_waits:(List.map (fun request_id ->
           get (Execution.receipt_obligation ~request_id ~state:Execution.Pending)) requests)
         store
         ~now:3.
         ~operation_id
         ~execution_digest:claimed.execution_digest
         ~checkpoint:(Execution.Agent_core checkpoint)
       |> store_ok);
    Scope.direct_operation operation_id)
;;

let holds viewer base_path request_id =
  Outbox.contains_call (get (Outbox.load ~base_path ~keeper_name ~viewer)) ~call_id:request_id
;;

let test_an_owned_receipt_is_invisible_to_other_runs () =
  with_workspace (fun base_path ->
    retain base_path owned_request;
    retain base_path free_request;
    let owner = waiting_task_owning base_path [ owned_request ] in
    let other = task_scope "another-task" in
    let reads label viewer ~owned ~free =
      check bool (label ^ ": the owned receipt") owned (holds viewer base_path owned_request);
      check bool (label ^ ": the unowned receipt") free (holds viewer base_path free_request)
    in
    reads "a run that serves no task" Outbox.Unowned_only ~owned:false ~free:true;
    reads "a run that serves another task" (Outbox.Owner_and_unowned other) ~owned:false ~free:true;
    reads "a run that serves the owner" (Outbox.Owner_and_unowned owner) ~owned:true ~free:true;
    reads "a read that carries nothing" Outbox.Every_receipt ~owned:true ~free:true;
    (* A run that completes acknowledges what it read. The patrol run takes the
       unowned receipt and leaves the owned one on disk. *)
    let patrol = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    get (Outbox.acknowledge patrol);
    reads "after the other run completed" Outbox.Every_receipt ~owned:true ~free:false;
    let resumed =
      get (Outbox.load ~base_path ~keeper_name ~viewer:(Outbox.Owner_and_unowned owner))
    in
    check int "the owner's run reads its receipt" 1 (List.length (Outbox.receipt_ids resumed));
    get (Outbox.acknowledge resumed);
    reads "after the owner completed" Outbox.Every_receipt ~owned:false ~free:false)
;;

let test_without_an_owner_every_run_reads_every_receipt () =
  with_workspace (fun base_path ->
    retain base_path owned_request;
    retain base_path free_request;
    List.iter
      (fun (label, viewer) ->
         check bool (label ^ ": first") true (holds viewer base_path owned_request);
         check bool (label ^ ": second") true (holds viewer base_path free_request))
      [ "no task", Outbox.Unowned_only
      ; "a task", Outbox.Owner_and_unowned (task_scope "any-task")
      ])
;;

let test_an_unreadable_journal_is_not_an_empty_owner_set () =
  with_workspace (fun base_path ->
    retain base_path owned_request;
    Out_channel.with_open_bin (store_path base_path) (fun channel ->
      Out_channel.output_string channel "not a database");
    (match Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only with
     | Error _ -> ()
     | Ok _ -> fail "an unreadable owner journal let a run read a receipt");
    check
      bool
      "a read that carries nothing needs no owners"
      true
      (holds Outbox.Every_receipt base_path owned_request))
;;

(* Observe the same structured fields the operator receives. Never parse
   the console line to decide which receipts were acknowledged. *)
let observed_acks f =
  let since_seq =
    match Log.Ring.recent ~limit:1 () with
    | newest :: _ -> newest.Log.Ring.seq
    | [] -> -1
  in
  f ();
  Log.Ring.recent ~module_filter:"Keeper" ~since_seq ~order:`Oldest_first ()
  |> List.filter_map (fun (row : Log.Ring.entry) ->
    match row.details with
    | `Assoc fields when List.assoc_opt "event_kind" fields
                         = Some (`String "retained_tool_receipts_acknowledged") ->
      let ids = Yojson.Safe.Util.(row.details |> member "receipt_ids" |> to_list |> List.map to_string) in
      let complete = Yojson.Safe.Util.(row.details |> member "batch_complete" |> to_bool) in
      Some (row.keeper_name, row.turn_id, (complete, ids))
    | _ -> None)
;;

let check_acks = check (list (triple (option string) (option int) (pair bool (list string))))

let test_new_owner_protected_after_load viewer () =
  with_workspace (fun base_path ->
    retain base_path free_request;
    let free = get (Outbox.load ~base_path ~keeper_name ~viewer) in
    retain base_path owned_request;
    let loaded = get (Outbox.load ~base_path ~keeper_name ~viewer) in
    let owner = waiting_task_owning base_path [owned_request] in
    let acks = observed_acks (fun () ->
      get (Outbox.settle_after_turn ~turn_id:37 loaded
             ~stop_reason:(Completed {provider_turn_ordinal=1}))) in
    check_acks "only the still unowned input was acknowledged"
      [Some keeper_name, Some 37, (true, Outbox.receipt_ids free)] acks;
    check bool "newly owned receipt stays pending" true
      (holds (Outbox.Owner_and_unowned owner) base_path owned_request);
    check bool "unchanged free receipt is acknowledged" false
      (holds Outbox.Every_receipt base_path free_request);
    let resumed = get (Outbox.load ~base_path ~keeper_name ~viewer:(Outbox.Owner_and_unowned owner)) in
    get (Outbox.acknowledge resumed);
    check bool "owner can retire its snapshot" false
      (holds Outbox.Every_receipt base_path owned_request))
;;

let test_inspection_is_not_a_delivery () =
  with_workspace (fun base_path ->
    retain base_path free_request;
    let read = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt) in
    check bool "inspection has no ACK rights" true (Result.is_error (Outbox.acknowledge read));
    check bool "original still pending" true (holds Outbox.Unowned_only base_path free_request))
;;

let test_admission_waits_for_retirement () =
  with_workspace (fun base_path ->
    retain base_path owned_request;
    let loaded = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    let started, start = Eio.Promise.create () in
    let committed, commit = Eio.Promise.create () in
    Eio.Switch.run (fun sw ->
      Keeper_receipt_admission.with_lock ~path:(store_path base_path) (fun () ->
        Eio.Fiber.fork ~sw (fun () ->
          let owner = waiting_task_owning ~before_admission:(fun () -> Eio.Promise.resolve start ())
              base_path [owned_request] in
          Eio.Promise.resolve commit owner);
        Eio.Promise.await started;
        check bool "new ownership cannot publish inside retirement" false
          (Eio.Promise.is_resolved committed)));
    let owner = Eio.Promise.await committed in
    get (Outbox.acknowledge loaded);
    check bool "reader admitted after release keeps its receipt" true
      (holds (Outbox.Owner_and_unowned owner) base_path owned_request))
;;

let test_journal_damaged_after_load () =
  with_workspace (fun base_path ->
    retain base_path free_request;
    let read = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    Out_channel.with_open_bin (store_path base_path) (fun channel ->
      Out_channel.output_string channel "not a database");
    let acks = observed_acks (fun () ->
      let result = Outbox.settle_after_turn ~turn_id:38 read
          ~stop_reason:(Completed {provider_turn_ordinal=1}) in
      check bool "uncertain authority refuses ACK" true (Result.is_error result)) in
    check_acks "no receipt attributed to a failed settlement" [] acks;
    check bool "original still pending" true (holds Outbox.Every_receipt base_path free_request))
;;

let test_partial_retirement () =
  with_workspace (fun base_path ->
    List.iter (retain base_path) [free_request; owned_request; "third-request"];
    let load () = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    let loaded = load () in
    let first, middle, last =
      match Outbox.receipt_ids loaded with
      | [a; b; c] -> a, b, c
      | _ -> fail "expected three distinct pending results"
    in
    let session = get (Keeper_official_client_session_store.path ~base_path ~keeper_name) in
    let pending = Filename.concat (Filename.dirname session) "undelivered-tools" in
    let path id = Filename.concat pending (id ^ ".json") in
    let settle turn_id snapshot =
      Outbox.settle_after_turn ~turn_id snapshot ~stop_reason:(Completed {provider_turn_ordinal=1})
    in
    let original = Fs_compat.load_file (path middle) in
    Fs_compat.save_file (path middle) "{broken";
    let acks = observed_acks (fun () ->
      let result = settle 39 loaded in
      check bool "a later unreadable receipt still fails settlement" true (Result.is_error result)) in
    check_acks "only the durably settled prefix is reported"
      [Some keeper_name, Some 39, (false, [first])] acks;
    check bool "the first result was retired" false (Sys.file_exists (path first));
    check string "the failed entry was left alone" "{broken" (Fs_compat.load_file (path middle));
    check bool "the last result is still pending" true (Sys.file_exists (path last));
    Fs_compat.save_file (path middle) original;
    let remaining = load () in
    check (list string) "the next turn reads only the remainder" [middle; last]
      (Outbox.receipt_ids remaining);
    let next = observed_acks (fun () -> get (settle 40 remaining)) in
    check_acks "the new turn accounts only for its own results"
      [Some keeper_name, Some 40, (true, [middle; last])] next;
    check bool "both turns together settled all three results" true
      (get (Outbox.holds_nothing ~base_path ~keeper_name)))
;;

let test_official_client_retained_inputs () =
  with_workspace (fun base_path ->
    retain base_path free_request;
    retain base_path owned_request;
    let inputs = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    let producer =
      get (Outbox.host_producer ~base_path ~keeper_name ~runtime_label:"fixture" ~turn_count:8
             ~origin:(Keeper_continuation_channel.unrouted "fixture"))
    in
    let sent =
      get (Outbox.retain_host_result_with_delivery producer ~invocation_index:1
             ~call_id:"new-call" ~tool_name:"Read" ~arguments:(Outbox.Known (`Assoc []))
             ~response:(`String "current result"))
    in
    Outbox.mark_response_sent sent;
    let frontier = Outbox.close_delivery_frontier producer in
    let pending = Outbox.pending_consumption [inputs; frontier] in
    let settle turn_id stop_reason =
      observed_acks (fun () -> get (Outbox.settle_consumption ~turn_id pending ~stop_reason))
    in
    check_acks "a handoff acknowledges neither snapshot" []
      (settle 41 (Yielded_to_durable_stimulus {turns_used=1; provider_turn_ordinal=0}));
    let remaining () =
      get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Every_receipt)
      |> Outbox.receipt_ids
    in
    check (list string) "handoff keeps earlier inputs and the newly returned result"
      (List.sort String.compare (Outbox.receipt_ids inputs @ Outbox.receipt_ids frontier))
      (remaining ());
    check_acks "official completion distinguishes retained inputs from its own tool responses"
      [Some keeper_name, Some 42, (true, Outbox.receipt_ids inputs)]
      (settle 42 (Completed {provider_turn_ordinal=2}));
    check (list string) "both snapshots were settled" [] (remaining ()))
;;

let test_registration_stays_in_the_receipt () =
  with_workspace (fun base_path ->
    let module Route = Keeper_continuation_channel in
    let registration = String.make 64 'b' in
    let route =
      Route.slack_direct_message ~sender_team_id:(Some "T123")
        ~direct_messages_team_id:"T123" ~team_id:(Some "T123") ~channel_id:"D123"
        ~thread_ts:None ~user_id:"U123"
      |> get
    in
    let origin = get (Route.with_slack_registration route registration) in
    let response = `Assoc [ "registration", `String "enrollment" ] in
    get (Outbox.retain ~base_path ~keeper_name ~origin
      { thread_id = "thread"; turn_id = "turn"; call_id = "read"
      ; tool_name = "Read"; arguments = Outbox.Known (`Assoc []); response });
    let loaded = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    let receipt_id =
      match Outbox.receipt_ids loaded with
      | [ id ] -> id
      | [] | _ :: _ :: _ -> fail "expected one retained receipt"
    in
    let context = String.concat "" (Outbox.developer_context loaded) in
    check bool "the prompt omits the registration" false
      (String_util.contains_substring context registration);
    check bool "the tool result stays in the prompt" true
      (String_util.contains_substring context "enrollment");
    let saved = get (Outbox.receipt_origin loaded ~receipt_id) in
    check bool "resumption reads the original binding" true (Route.same_route origin saved);
    get (Outbox.settle_after_turn loaded ~stop_reason:(Completed {provider_turn_ordinal=1}));
    let after = get (Outbox.load ~base_path ~keeper_name ~viewer:Outbox.Unowned_only) in
    check (list string) "acknowledgement matches the stored receipt" [] (Outbox.receipt_ids after))
;;

let test_receipt_visible_covers_every_pair () =
  let owner = task_scope "owner" in
  let other = task_scope "other" in
  List.iter
    (fun (label, viewer, request_owner, expected) ->
       check bool label expected (Outbox.receipt_visible viewer ~owner:request_owner))
    [ "unowned only, unowned receipt", Outbox.Unowned_only, None, true
    ; "unowned only, owned receipt", Outbox.Unowned_only, Some owner, false
    ; "owner, unowned receipt", Outbox.Owner_and_unowned owner, None, true
    ; "owner, its receipt", Outbox.Owner_and_unowned owner, Some owner, true
    ; "owner, another's receipt", Outbox.Owner_and_unowned owner, Some other, false
    ; "every receipt, unowned receipt", Outbox.Every_receipt, None, true
    ; "every receipt, owned receipt", Outbox.Every_receipt, Some owner, true
    ]
;;

let () =
  run
    "keeper_receipt_ownership_reads"
    [ ( "viewer"
      , [ test_case "a Slack registration stays in the receipt" `Quick test_registration_stays_in_the_receipt
        ; test_case "an owned receipt is invisible to other runs" `Quick test_an_owned_receipt_is_invisible_to_other_runs
        ; test_case "without an owner every run reads every receipt" `Quick test_without_an_owner_every_run_reads_every_receipt
        ; test_case "an unreadable journal is not an empty owner set" `Quick test_an_unreadable_journal_is_not_an_empty_owner_set
        ; test_case "receipt_visible covers every pair" `Quick test_receipt_visible_covers_every_pair
        ; test_case "a prior patrol read cannot retire newly owned work" `Quick
            (test_new_owner_protected_after_load Outbox.Unowned_only)
        ; test_case "a different execution acquired the receipt" `Quick
            (test_new_owner_protected_after_load (Outbox.Owner_and_unowned (task_scope "another")))
        ; test_case "even the same scope needs a fresh read after acquiring ownership" `Quick
            (test_new_owner_protected_after_load (Outbox.Owner_and_unowned (task_scope "waiting-task")))
        ; test_case "inspection is not delivery" `Quick test_inspection_is_not_a_delivery
        ; test_case "admission and retirement share the journal lock" `Quick
            test_admission_waits_for_retirement
        ; test_case "journal damaged between load and ACK" `Quick test_journal_damaged_after_load
        ; test_case "a later failure reports the durable prefix before recovery" `Quick
            test_partial_retirement
        ; test_case "an official client reports only the earlier inputs it settles" `Quick
            test_official_client_retained_inputs
        ] )
    ]
;;
