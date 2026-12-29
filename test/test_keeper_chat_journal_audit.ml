(* dual-write consistency auditor: every verdict class of
   the pure comparison core, the IO shell over a real journal file and real
   keeper_chat_store rows, and the sweep's liveness / audited-once /
   canonical-stem gating. *)

module Audit = Masc.Keeper_chat_journal_audit
module E = Masc.Keeper_chat_events
module L = Masc.Keeper_chat_event_log
module Store = Masc.Keeper_chat_store
module Outcome = Masc.Keeper_turn_outcome
module Delivery = Keeper_chat_delivery_identity

let verdict = Alcotest.testable Audit.pp_verdict Audit.equal_verdict

let turn_ref = Ids.Turn_ref.make ~trace_id:"trace-1" ~absolute_turn:3
let execution_id = Ids.Execution_id.of_string "exec-1"

let occurrence : E.tool_stream_occurrence =
  { stream_scope = 0; provider_message_id = None; block_index = 0 }

let delivery_key_of operation_id =
  match Delivery.Request_id.of_string operation_id with
  | Ok request_id -> Delivery.Operation request_id
  | Error detail -> Alcotest.fail detail

let journaled ~seq ~ts event : L.journaled_event = { seq; ts; event }

(* The canonical successful turn: run_started -> deltas -> tool result ->
   reply_details -> text_message_end -> run_finished. *)
let successful_events ~reply =
  [ E.Run_started { run_id = "run-1"; thread_id = "thread-1" }
  ; E.Text_message_start { message_id = "msg-1"; role = E.Assistant }
  ; E.Text_delta {text="hello"; response=Server_text}
  ; E.Tool_result_ready
      { occurrence; tool_call_id = Some "tc-1"; execution_id; is_error = None }
  ; E.Reply_details
      { terminal_stream_scope = None; reply; turn_outcome = Outcome.Visible_reply; turn_ref }
  ; E.Text_message_end
  ; E.Run_finished { run_id = "run-1" }
  ]

let match_events = successful_events ~reply:"done"

let entries_from first_seq events =
  List.mapi
    (fun i event -> journaled ~seq:(first_seq + i) ~ts:(100.0 +. (Float.of_int i *. 0.1)) event)
    events

let match_entries = entries_from 0 match_events

let chat_message
    ?(id = "m-1")
    ?(role = Store.Role.Assistant)
    ?(content = "")
    ?(ts = 100.2)
    ?execution_id
    ?turn_ref
    ?stream_lifecycle
    ?delivery_provenance
    ()
  : Store.chat_message
  =
  { id
  ; role
  ; content
  ; ts
  ; attachments = None
  ; tool_call_id = None
  ; execution_id
  ; tool_call_name = None
  ; surface = None
  ; conversation_id = None
  ; external_message_id = None
  ; workspace_id = None
  ; sender_workspace_id = None
  ; slack_bot_id = None
  ; slack_secondary_content = None
  ; dashboard_sender = None
  ; speaker = None
  ; audio = None
  ; blocks = None
  ; mentions = []
  ; turn_ref
  ; reply_capture = None
  ; failure_kind = None
  ; stream_lifecycle
  ; approval_lifecycle = None
  ; delivery_provenance
  ; disposition = Store.Conversation
  ; passive_quote = None
  }

let ok_lifecycle =
  [ Store.Run_started
  ; Store.Text_message_start
  ; Store.Text_message_end
  ; Store.Run_finished
  ]

let user_row ~delivery_key =
  chat_message
    ~id:"m-user"
    ~role:Store.Role.User
    ~content:"hi"
    ~delivery_provenance:
      { Delivery.delivery_key = delivery_key
      ; transcript_slot = Delivery.Accepted_user
      }
    ()

let assistant_row ~delivery_key =
  chat_message
    ~id:"m-assistant"
    ~content:"done"
    ~turn_ref
    ~stream_lifecycle:ok_lifecycle
    ~delivery_provenance:
      { Delivery.delivery_key = delivery_key
      ; transcript_slot = Delivery.Terminal_result
      }
    ()

let tool_row ~delivery_key =
  chat_message
    ~id:"m-tool"
    ~role:Store.Role.Tool
    ~execution_id
    ~delivery_provenance:
      { Delivery.delivery_key = delivery_key
      ; transcript_slot = Delivery.Tool_call { execution_id; ordinal = 0 }
      }
    ()

let match_rows =
  let delivery_key = delivery_key_of "op-1" in
  [ user_row ~delivery_key; assistant_row ~delivery_key; tool_row ~delivery_key ]

let test_match () =
  Alcotest.(check verdict) "match" Audit.Match (Audit.compare match_entries match_rows)

let test_terminal_outcome_mismatch () =
  let rows =
    match match_rows with
    | [ user; assistant; tool ] ->
      [ user
      ; { assistant with Store.stream_lifecycle = Some [ Store.Run_started; Store.Run_error ] }
      ; tool
      ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  Alcotest.(check verdict)
    "terminal outcome"
    (Audit.Mismatch [ Audit.Terminal_outcome ])
    (Audit.compare match_entries rows)

let test_assistant_text_mismatch () =
  let rows =
    match match_rows with
    | [ user; assistant; tool ] -> [ user; { assistant with Store.content = "other" }; tool ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  Alcotest.(check verdict)
    "assistant text"
    (Audit.Mismatch [ Audit.Assistant_text ])
    (Audit.compare match_entries rows)

let test_tool_row_missing () =
  let rows =
    match match_rows with
    | [ user; assistant; _ ] -> [ user; assistant ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  Alcotest.(check verdict)
    "tool row missing"
    (Audit.Mismatch [ Audit.Tool_rows ])
    (Audit.compare match_entries rows)

let test_tool_rows_duplicate_execution_id () =
  (* Two store tool rows carrying the same execution_id: subset-both-ways
     passed this silently; the sorted-multiset equality must not. *)
  let rows =
    match match_rows with
    | [ user; assistant; tool ] ->
      [ user; assistant; tool; { tool with Store.id = "m-tool-2" } ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  Alcotest.(check verdict)
    "duplicate execution_id on the store side"
    (Audit.Mismatch [ Audit.Tool_rows ])
    (Audit.compare match_entries rows)

let test_seq_gap () =
  let entries =
    [ journaled ~seq:0 ~ts:100.0 (E.Run_started { run_id = "run-1"; thread_id = "t" })
    ; journaled ~seq:1 ~ts:100.1 (E.Text_delta {text="hello"; response=Server_text})
    ; journaled ~seq:3 ~ts:100.3 (E.Run_finished { run_id = "run-1" })
    ]
  in
  (* No [Reply_details] and no [Tool_result_ready] in the journal; the rows
     carry no tool row either, so only the gap can fire. *)
  let rows =
    match match_rows with
    | [ user; assistant; _ ] -> [ user; assistant ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  Alcotest.(check verdict)
    "seq gap"
    (Audit.Mismatch [ Audit.Seq_gap ])
    (Audit.compare entries rows)

(* A process ended in the middle of the first run, and the request ran again.
   The stop kept the row of a result whose event was still queued. *)
let test_a_cut_run_before_the_one_that_answered () =
  let cut_run =
    [ E.Run_started { run_id = "run-0"; thread_id = "thread-1" }
    ; E.Text_message_start { message_id = "msg-0"; role = E.Assistant }
    ; E.Text_delta {text="hel"; response=Server_text}
    ]
  in
  let cut_execution = Ids.Execution_id.of_string "exec-cut" in
  let with_the_cut_result =
    match match_rows with
    | [ user; assistant; tool ] ->
      [ user; { tool with Store.id = "m-tool-cut"; execution_id = Some cut_execution }; assistant; tool ]
    | _ -> Alcotest.fail "match_rows shape"
  in
  List.iter
    (fun (name, events, rows, expected) ->
       Alcotest.(check verdict) name expected (Audit.compare (entries_from 0 events) rows))
    [ "both runs are in the journal", cut_run @ match_events, match_rows, Audit.Match
    ; ( "the cut run explains the row without an event"
      , cut_run @ match_events
      , with_the_cut_result
      , Audit.Results_cut_by_stop [ Ids.Execution_id.to_string cut_execution ] )
    ; ( "a run that ended by itself does not"
      , cut_run @ [ E.Run_finished { run_id = "run-0" } ] @ match_events
      , with_the_cut_result
      , Audit.Mismatch [ Audit.Tool_rows ] )
    ; ( "nor does the cut run explain a row of the run that answered"
      , cut_run @ match_events
      , (let own_key =
           Result.bind (Delivery.Request_id.of_string "op-1") (fun operation_id ->
             Masc.Keeper_chat_runs.later_run_key ~operation_id ~first_seq:(List.length cut_run))
         in
         match own_key with
         | Error detail -> Alcotest.fail detail
         | Ok delivery_key ->
           match_rows
           @ [ { (tool_row ~delivery_key) with
                 Store.id = "m-tool-lost"
               ; execution_id = Some cut_execution
               }
             ])
      , Audit.Mismatch [ Audit.Tool_rows ] )
    ];
  (* The journals of a batch can end at different numbers when the process
     dies, and the next run starts after the longest. *)
  let next_run = entries_from (List.length cut_run + 2) match_events in
  List.iter
    (fun (name, before, expected) ->
       Alcotest.(check verdict) name expected
         (Audit.compare (entries_from 0 before @ next_run) match_rows))
    [ "the numbers may jump after a cut run", cut_run, Audit.Match
    ; ( "they may not after a run that ended"
      , cut_run @ [ E.Run_finished { run_id = "run-0" } ]
      , Audit.Mismatch [ Audit.Seq_gap ] )
    ]

(* A message can join a request whose earlier run was cut. Its journal then
   starts with the number the shared run started with. *)
let test_a_journal_that_starts_with_a_later_run () =
  let joined = 5 in
  Alcotest.(check verdict)
    "the shared run is all of it"
    Audit.Match
    (Audit.compare (entries_from joined match_events) match_rows);
  List.iter
    (fun (name, entries) ->
       Alcotest.(check verdict) name
         (Audit.Mismatch [ Audit.Seq_gap ])
         (Audit.compare entries match_rows))
    [ "the start of the run is missing", entries_from joined (List.tl match_events)
    ; ( "a number inside the run is missing"
      , List.filter
          (fun (entry : L.journaled_event) -> entry.seq <> joined + 2)
          (entries_from joined match_events) )
    ]

let test_truncated () =
  let entries =
    [ journaled ~seq:0 ~ts:100.0 (E.Run_started { run_id = "run-1"; thread_id = "t" })
    ; journaled ~seq:1 ~ts:100.1 (E.Text_delta {text="half-finis"; response=Server_text})
    ]
  in
  Alcotest.(check verdict)
    "truncated regardless of rows"
    Audit.Journal_truncated
    (Audit.compare entries match_rows)

let test_missing_terminal_row () =
  Alcotest.(check verdict)
    "terminal events, no joined rows"
    (Audit.Mismatch [ Audit.Missing_terminal_row ])
    (Audit.compare match_entries [])

let test_surface_post_exclusion () =
  let surface_post_row =
    (* keeper_tool_in_process_runtime mid-turn post: no turn_ref, no
       provenance, ts inside the journal window. Never a mismatch. *)
    chat_message ~id:"m-surface" ~content:"posted to the surface" ~ts:100.25 ()
  in
  Alcotest.(check bool)
    "is_surface_post_row accepts the key-less in-window row"
    true
    (Audit.is_surface_post_row ~first_ts:100.0 ~last_ts:100.6 surface_post_row);
  Alcotest.(check bool)
    "is_surface_post_row rejects a joined row"
    false
    (Audit.is_surface_post_row
       ~first_ts:100.0
       ~last_ts:100.6
       (assistant_row ~delivery_key:(delivery_key_of "op-1")));
  Alcotest.(check verdict)
    "surface-post row does not break the match"
    Audit.Match
    (Audit.compare match_entries (match_rows @ [ surface_post_row ]))

let test_a_question_posted_mid_turn_is_not_the_answer () =
  (* masc_ask posts its question under the turn's own turn_ref and the turn
     goes on; it may then end without any words. *)
  let question = chat_message ~id:"m-question" ~content:"which one?" ~turn_ref () in
  let delivery_key = delivery_key_of "op-1" in
  let without_answer = [ user_row ~delivery_key; question; tool_row ~delivery_key ] in
  let ending ~turn_outcome ~reply =
    [ E.Run_started { run_id = "run-1"; thread_id = "thread-1" }
    ; E.Tool_result_ready
        { occurrence; tool_call_id = Some "tc-1"; execution_id; is_error = None }
    ; E.Reply_details { terminal_stream_scope = None; reply; turn_outcome; turn_ref }
    ; E.Run_finished { run_id = "run-1" }
    ]
    |> List.mapi (fun seq event -> journaled ~seq ~ts:(100.0 +. Float.of_int seq) event)
  in
  List.iter
    (fun turn_outcome ->
       Alcotest.(check verdict)
         ("no answer row is owed: " ^ Outcome.to_label turn_outcome)
         Audit.Match
         (Audit.compare (ending ~turn_outcome ~reply:"") without_answer))
    [ Outcome.No_visible_reply; Outcome.Input_restart; Outcome.Handed_to_next_turn ];
  List.iter
    (fun turn_outcome ->
       Alcotest.(check verdict)
         ("a question does not stand in for a lost answer: "
          ^ Outcome.to_label turn_outcome)
         (Audit.Mismatch [ Audit.Assistant_text ])
         (Audit.compare (ending ~turn_outcome ~reply:"done") without_answer))
    [ Outcome.Visible_reply; Outcome.No_visible_reply ];
  Alcotest.(check verdict)
    "a question before an ordinary answer"
    Audit.Match
    (Audit.compare match_entries (question :: match_rows))

(* --- temp-dir idiom (same as test_keeper_chat_event_log.ml) --- *)

let temp_base_path prefix =
  Filename.concat
    (Filename.get_temp_dir_name ())
    (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.bits ()))

let write_journal ~base_dir ~keeper_name ~operation_id events =
  let journal = L.open_journal ~base_dir ~keeper_name ~operation_id () in
  List.mapi
    (fun seq event -> { L.seq; ts = 100.0 +. (Float.of_int seq *. 0.1); event })
    events
  |> L.append_batch journal

let write_store_rows ~base_dir ~keeper_name ~delivery_key =
  let require = function
    | Ok _ -> ()
    | Error detail -> Alcotest.fail detail
  in
  require
    (Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key ~content:"hi" ());
  require
    (Store.append_assistant_message_once
       ~base_dir
       ~keeper_name
       ~delivery_key
       ~content:"done"
       ~turn_ref
       ~stream_lifecycle:ok_lifecycle
       ());
  require
    (Store.append_tool_calls_once
       ~base_dir
       ~keeper_name
       ~delivery_key
       ~tool_calls:
         [ { Store.call_id = "tc-1"
           ; execution_id = Some execution_id
           ; call_name = "read_file"
           ; args = "{}"
           }
         ]
       ~turn_ref
       ())

let test_audit_operation_match () =
  let base_dir = temp_base_path "keeper-chat-journal-audit" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "audit-keeper" in
       let operation_id = "op-1" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       write_store_rows
         ~base_dir
         ~keeper_name
         ~delivery_key:(delivery_key_of operation_id);
       Alcotest.(check verdict)
         "journal and store agree"
         Audit.Match
         (Audit.audit_operation ~base_dir ~keeper_name ~operation_id))

let test_audit_reply_followed_by_settled_failure () =
  let base_dir = temp_base_path "keeper-chat-audit-settled-failure" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "audit-failed-keeper" and operation_id = "op-host-rejected" in
    let delivery_key = delivery_key_of operation_id in
    write_store_rows ~base_dir ~keeper_name ~delivery_key;
    (match Store.append_settled_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content:"Keeper request failed: host rejected completion"
        ~route:(lazy Store.Row_route.none) ~tool_calls:(lazy []) () with
     | Ok (Store.Appended _) -> ()
     | Ok (Store.Already_present _) -> Alcotest.fail "failure was replaced by the earlier answer"
     | Error detail -> Alcotest.fail detail);
    write_journal ~base_dir ~keeper_name ~operation_id
      (match_events @ [E.event_error "host rejected completion"]);
    Alcotest.(check verdict) "reply text and accepted failure agree independently"
      Audit.Match (Audit.audit_operation ~base_dir ~keeper_name ~operation_id))

let operation_id_of s =
  match Masc.Keeper_owner.Chat_operation.Operation_id.of_string s with
  | Ok id -> id
  | Error detail -> Alcotest.fail detail

let test_audit_batched_follower_interrupted_after_tools () =
  let base_dir = temp_base_path "keeper-chat-audit-batch-follower" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "batch-follower-keeper" in
    let follower_op = "kmsg-follower-1" in
    let leader_op = "kmsg-leader-1" in
    let follower_key = delivery_key_of follower_op in
    let leader_key = delivery_key_of leader_op in
    let require = function Ok _ -> () | Error detail -> Alcotest.fail detail in
    (* Both batch members persist their own accepted user and settled failure
       rows; shared tool rows are written once under the batch execution leader
       with no [turn_ref] when the turn ends before a reply. *)
    require (Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key:follower_key ~content:"follow" ());
    require (Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key:leader_key ~content:"lead" ());
    require
      (Store.append_tool_calls_once
         ~base_dir
         ~keeper_name
         ~delivery_key:leader_key
         ~tool_calls:
           [ { Store.call_id = "tc-1"
             ; execution_id = Some execution_id
             ; call_name = "Execute"
             ; args = "{}"
             }
           ]
         ());
    require
      (Store.append_settled_failure_once
         ~base_dir
         ~keeper_name
         ~delivery_key:leader_key
         ~content:"Keeper request failed: the server restarted before this request finished."
         ~route:(lazy Store.Row_route.none)
         ~tool_calls:(lazy [])
         ());
    let follower_events =
      [ E.Run_started { run_id = "keeper-operation-run-" ^ follower_op; thread_id = "keeper:" ^ keeper_name }
      ; E.Batch_bound { operation_id = operation_id_of follower_op; execution_id = operation_id_of leader_op }
      ; E.Text_message_start { message_id = "keeper-operation-message-" ^ follower_op; role = E.Assistant }
      ; E.Tool_result_ready { occurrence; tool_call_id = Some "tc-1"; execution_id; is_error = None }
      ; E.event_error "the server restarted before this request finished."
      ]
    in
    write_journal ~base_dir ~keeper_name ~operation_id:follower_op follower_events;
    (* Without the follower's own settled failure row, the batch leader's
       failure row must NOT mask the missing follower terminal outcome. *)
    Alcotest.(check verdict)
      "leader terminal failure does not mask missing follower failure"
      (Audit.Mismatch [ Audit.Terminal_outcome ])
      (Audit.audit_operation ~base_dir ~keeper_name ~operation_id:follower_op);
    require
      (Store.append_settled_failure_once
         ~base_dir
         ~keeper_name
         ~delivery_key:follower_key
         ~content:"Keeper request failed: the server restarted before this request finished."
         ~route:(lazy Store.Row_route.none)
         ~tool_calls:(lazy [])
         ());
    Alcotest.(check verdict)
      "batched follower joins shared batch execution tool rows without Reply_details"
      Audit.Match
      (Audit.audit_operation ~base_dir ~keeper_name ~operation_id:follower_op))

(* The head of a batch can have run before the batch was made. The rows of that
   run are the head's alone. *)
let test_a_batch_member_does_not_answer_for_the_heads_earlier_run () =
  let base_dir = temp_base_path "keeper-chat-audit-batch-head" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "batch-head-keeper" in
    let member = "kmsg-member" and head = "kmsg-head" in
    let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
    let shared_from = 7 in
    let save delivery_key execution_id =
      match
        Store.append_tool_calls_once ~base_dir ~keeper_name ~delivery_key
          ~tool_calls:
            [ { Store.call_id = "tc-1"; execution_id = Some execution_id; call_name = "Read"
              ; args = "{}" } ] ()
      with
      | Ok (Store.Appended _) -> ()
      | Ok (Store.Already_present _) -> Alcotest.fail "the row was there already"
      | Error detail -> Alcotest.fail detail
    in
    save (delivery_key_of head) (Ids.Execution_id.of_string "exec-of-the-head");
    save
      (require
         (Masc.Keeper_chat_runs.later_run_key ~first_seq:shared_from
            ~operation_id:(require (Delivery.Request_id.of_string head))))
      execution_id;
    ignore
      (require
         (Store.append_settled_failure_once ~base_dir ~keeper_name
            ~delivery_key:(delivery_key_of member) ~content:"Keeper request failed: no answer"
            ~route:(lazy Store.Row_route.none) ~tool_calls:(lazy []) ()));
    [ E.Run_started { run_id = "run-shared"; thread_id = "keeper:" ^ keeper_name }
    ; E.Batch_bound { operation_id = operation_id_of member; execution_id = operation_id_of head }
    ; E.Tool_result_ready { occurrence; tool_call_id = Some "tc-1"; execution_id; is_error = None }
    ; E.event_error "no answer"
    ]
    |> entries_from shared_from
    |> L.append_batch (L.open_journal ~base_dir ~keeper_name ~operation_id:member ());
    Alcotest.(check verdict)
      "the member answers for the shared run alone"
      Audit.Match
      (Audit.audit_operation ~base_dir ~keeper_name ~operation_id:member))

let test_audit_resumed_operation_native_tool_rows () =
  let base_dir = temp_base_path "keeper-chat-audit-resumed-native" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "resumed-keeper" in
    let op_str = "kmsg-resumed-1" in
    let op_req =
      match Delivery.Request_id.of_string op_str with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail
    in
    let cont_req =
      match Delivery.Request_id.of_string "cont-sha-1" with
      | Ok id -> id
      | Error detail -> Alcotest.fail detail
    in
    let op_key = Delivery.Operation op_req in
    let native_tool_key =
      Delivery.Operation_native { operation_id = op_req; continuation_id = cont_req }
    in
    let require = function Ok _ -> () | Error detail -> Alcotest.fail detail in
    require (Store.append_user_message_once ~base_dir ~keeper_name ~delivery_key:op_key ~content:"retry" ());
    require
      (Store.append_tool_calls_once
         ~base_dir
         ~keeper_name
         ~delivery_key:native_tool_key
         ~tool_calls:
           [ { Store.call_id = "tc-1"
             ; execution_id = Some execution_id
             ; call_name = "Execute"
             ; args = "{}"
             }
           ]
         ());
    require
      (Store.append_settled_failure_once
         ~base_dir
         ~keeper_name
         ~delivery_key:op_key
         ~content:"Keeper request failed: resumed attempt failed"
         ~route:(lazy Store.Row_route.none)
         ~tool_calls:(lazy [])
         ());
    let events =
      [ E.Run_started { run_id = "run-resumed"; thread_id = "keeper:" ^ keeper_name }
      ; E.Tool_result_ready { occurrence; tool_call_id = Some "tc-1"; execution_id; is_error = None }
      ; E.event_error "resumed attempt failed"
      ]
    in
    write_journal ~base_dir ~keeper_name ~operation_id:op_str events;
    Alcotest.(check verdict)
      "resumed operation joins Operation_native tool rows without Reply_details"
      Audit.Match
      (Audit.audit_operation ~base_dir ~keeper_name ~operation_id:op_str))

let test_audit_operation_missing_journal () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-missing" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       Alcotest.(check verdict)
         "fail-open append may never have created the file"
         Audit.Journal_missing
         (Audit.audit_operation ~base_dir ~keeper_name:"k" ~operation_id:"op-gone"))

let test_audit_operation_corrupt_journal () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-corrupt" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let path = L.journal_path ~base_dir ~keeper_name:"k" ~operation_id:"op-bad" in
       Fs_compat.mkdir_p (Filename.dirname path);
       let oc = open_out path in
       output_string oc "this is not json\n";
       close_out oc;
       match Audit.audit_operation ~base_dir ~keeper_name:"k" ~operation_id:"op-bad" with
       | Audit.Journal_corrupt _ -> ()
       | other ->
         Alcotest.failf "expected Journal_corrupt, got %s" (Audit.show_verdict other))

let test_audit_operation_unsupported_epoch () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-epoch" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let path = L.journal_path ~base_dir ~keeper_name:"k" ~operation_id:"old" in
    Fs_compat.mkdir_p (Filename.dirname path);
    let channel = open_out_bin path in
    Fun.protect ~finally:(fun () -> close_out channel)
      (fun () -> output_string channel "{\"v\":1,\"payload\":\"historical\"}\n");
    let actual = Audit.audit_operation ~base_dir ~keeper_name:"k" ~operation_id:"old" in
    Alcotest.(check verdict) "foreign epoch is not a mismatch or corruption"
      (Audit.Journal_unsupported_version {expected=2;actual=1}) actual;
    Alcotest.(check string) "metrics retain the bounded epoch verdict"
      "journal_unsupported_version" (Audit.verdict_label actual))
;;

let test_audit_operation_store_unreadable () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-store" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "store-keeper" in
       let operation_id = "op-store" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       let store_path = Store.chat_path ~base_dir ~keeper_name in
       Fs_compat.mkdir_p (Filename.dirname store_path);
       Unix.mkdir store_path 0o700;
       match Audit.audit_operation ~base_dir ~keeper_name ~operation_id with
       | Audit.Store_unreadable _ -> ()
       | other -> Alcotest.failf "expected Store_unreadable, got %s" (Audit.show_verdict other))

let test_journal_path_round_trips_operation_ids () =
  (* The sweep recovers operation_id from the journal filename stem; the ids
     the TUI and dashboard actually mint survive sanitization unchanged. *)
  List.iter
    (fun operation_id ->
       let stem =
         Filename.remove_extension
           (Filename.basename
              (L.journal_path ~base_dir:"/tmp/base" ~keeper_name:"k" ~operation_id))
       in
       Alcotest.(check string) "operation_id round-trips" operation_id stem)
    [ "tui-0190f9e2-3b4a-7c2d-9e1f-0a1b2c3d4e5f"
    ; "kmsg-3f8a1c2e9b0d4e7fa5b6c7d8e9f0a1b2"
    ]

let sorted_dir_entries dir = Sys.readdir dir |> Array.to_list |> List.sort String.compare

(* No terminal event: the shape of a turn still streaming (or already
   crashed). The registry's answer is what separates the two. *)
let in_flight_events =
  [ E.Run_started { run_id = "run-1"; thread_id = "thread-1" }
  ; E.Text_delta {text="half-finis"; response=Server_text}
  ]

let settled ~keeper_name:_ ~operation_id:_ = Audit.Turn_settled
let running ~keeper_name:_ ~operation_id:_ = Audit.Turn_running

let sweep ?(audited = Audit.Audited.empty) ~liveness base_dir =
  Audit.sweep ~base_dir ~lookback_sec:3600. ~liveness ~audited ()

let test_sweep_reads_by_registry_liveness_not_file_age () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-liveness" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "sweep-keeper" in
       let operation_id = "op-live" in
       write_journal ~base_dir ~keeper_name ~operation_id in_flight_events;
       (* Fresh on disk and, per the registry, still running: left alone. *)
       let pass = sweep ~liveness:running base_dir in
       Alcotest.(check int) "a running turn's journal is not read" 0 (List.length pass.verdicts);
       Alcotest.(check bool) "nor marked audited" true (Audit.Audited.is_empty pass.audited);
       (* Same fresh file, registry says the turn ended: the missing terminal
          event is a truncated journal, whatever the file's age. *)
       (match sweep ~liveness:settled base_dir with
        | { verdicts = [ (keeper, op, Audit.Journal_truncated) ]; audited; _ } ->
          Alcotest.(check string) "keeper" keeper_name keeper;
          Alcotest.(check string) "operation id" operation_id op;
          Alcotest.(check bool)
            "the settled operation is marked audited"
            true
            (Audit.Audited.mem (keeper_name, operation_id) audited)
        | other ->
          Alcotest.failf
            "expected one Journal_truncated, got %d verdicts"
            (List.length other.verdicts)))

(* Pool jobs whose name ends with [suffix], over every lane: [Pool_wait]
   records a job when a worker takes it, so work run in place is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let json = Pool_wait.to_json () in
  List.fold_left
    (fun acc lane ->
       match member lane json with
       | `Null -> acc
       | lane_json ->
         List.fold_left
           (fun acc entry ->
              if String.ends_with ~suffix (to_string (member "name" entry))
              then acc + to_int (member "count" entry)
              else acc)
           acc
           (to_list (member "by_name" lane_json)))
    0
    [ "read"; "background" ]

(* Issue #46816: the walk and the reads are pool jobs, and the registry is
   asked between them on the caller's domain. *)
let test_sweep_walks_on_the_pool_and_asks_liveness_here () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-pool" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "pool-keeper" in
       let operation_id = "op-pool" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       write_store_rows ~base_dir ~keeper_name ~delivery_key:(delivery_key_of operation_id);
       Eio_main.run @@ fun env ->
       Eio.Switch.run @@ fun sw ->
       let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
       Domain_pool_ref.set pool;
       Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
       let caller = Domain.self () in
       let asked_on = ref [] in
       let liveness ~keeper_name:_ ~operation_id:_ =
         asked_on := Domain.self () :: !asked_on;
         Audit.Turn_settled
       in
       let suffix = "Keeper_chat_journal_audit.sweep" in
       let jobs_before = pool_jobs_named suffix in
       (match sweep ~liveness base_dir with
        | { verdicts = [ (_, _, Audit.Match) ]; _ } -> ()
        | other ->
          Alcotest.failf "expected one Match, got %d verdicts" (List.length other.verdicts));
       Alcotest.(check int) "the registry was asked once" 1 (List.length !asked_on);
       Alcotest.(check bool)
         "on the caller's domain"
         true
         (List.for_all (fun domain -> domain = caller) !asked_on);
       Alcotest.(check int)
         "the walk and the reads ran as two pool jobs"
         2
         (pool_jobs_named suffix - jobs_before))

let test_retry_until_transcript_is_readable () =
  let base_dir = temp_base_path "keeper-chat-recheck" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "retry-keeper" and operation_id = "retry-op" in
    let key = keeper_name, operation_id in
    write_journal ~base_dir ~keeper_name ~operation_id match_events;
    let path = Store.chat_path ~base_dir ~keeper_name in
    let journal = L.journal_path ~base_dir ~keeper_name ~operation_id in
    let missing = Audit.audit_operation ~base_dir ~keeper_name ~operation_id in
    (match missing with
     | Audit.Mismatch issues when List.mem Audit.Missing_terminal_row issues -> ()
     | other -> Alcotest.failf "missing transcript: %s" (Audit.show_verdict other));
    Fs_compat.mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o700;
    let first = sweep ~liveness:settled base_dir in
    let unresolved (pass : Audit.pass) =
      Alcotest.(check bool) "unresolved" true (Audit.Retry.mem key pass.retry);
      Alcotest.(check bool) "not done" false (Audit.Audited.mem key pass.audited) in
    unresolved first;
    (match first.verdicts with
     | [(_, _, Audit.Store_unreadable _)] -> ()
     | _ -> Alcotest.fail "read failure counted as mismatch");
    Unix.rmdir path;
    write_store_rows ~base_dir ~keeper_name ~delivery_key:(delivery_key_of operation_id);
    let valid = Fs_compat.load_file path in
    Fs_compat.invalidate_cached_writer path;
    let again (pass : Audit.pass) =
      Audit.sweep ~base_dir ~lookback_sec:3600. ~liveness:settled
        ~audited:pass.audited ~retry:pass.retry () in
    let old = Unix.gettimeofday () -. 7200. in
    Unix.utimes journal old old;
    Fs_compat.save_file path (valid ^ "{\"partial\":");
    let partial = again first in
    unresolved partial;
    (match partial.verdicts with
     | [(_, _, Audit.Store_unreadable _)] -> ()
     | _ -> Alcotest.fail "partial tail after matching rows was ignored");
    Fs_compat.save_file path "invalid row\n";
    let corrupt = again partial in
    unresolved corrupt;
    (match corrupt.verdicts with
     | [(_, _, Audit.Store_corrupt _)] -> ()
     | _ -> Alcotest.fail "invalid complete row not distinguished from incomplete tail");
    let waiting = again corrupt in
    unresolved waiting;
    Alcotest.(check int) "unchanged damage stays silent" 0 (List.length waiting.verdicts);
    let old_row = {|{"id":"kind-retired","role":"assistant","content":"old","ts":2.0,"kind":"reply"}|} in
    Fs_compat.save_file path (old_row ^ "\n" ^ valid);
    let recovered = again waiting in
    Alcotest.(check (list (triple string string verdict))) "same operation recovered"
      [keeper_name, operation_id, Audit.Match] recovered.verdicts;
    Alcotest.(check bool) "consumed" true (Audit.Retry.is_empty recovered.retry);
    Alcotest.(check bool) "final" true (Audit.Audited.mem key recovered.audited);
    Alcotest.(check int) "no duplicate report" 0 (List.length (again recovered).verdicts);
    Sys.remove journal;
    Alcotest.(check bool) "retention drops retry" true (Audit.Retry.is_empty (again first).retry);
    let operation_id = "wrong-answer" in
    write_journal ~base_dir ~keeper_name ~operation_id (successful_events ~reply:"different");
    match Audit.audit_operation ~base_dir ~keeper_name ~operation_id with
    | Audit.Mismatch issues when List.mem Audit.Assistant_text issues -> ()
    | other -> Alcotest.failf "retired row hid a readable mismatch: %s" (Audit.show_verdict other))

let test_sweep_audits_each_operation_once () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-once" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "once-keeper" in
       let operation_id = "op-once" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       write_store_rows ~base_dir ~keeper_name ~delivery_key:(delivery_key_of operation_id);
       let first = sweep ~liveness:settled base_dir in
       (match first.verdicts with
        | [ (_, _, Audit.Match) ] -> ()
        | _ -> Alcotest.fail "expected one Match on the first pass");
       let second = sweep ~audited:first.audited ~liveness:settled base_dir in
       Alcotest.(check int) "second pass with the same set reports nothing" 0
         (List.length second.verdicts);
       Alcotest.(check bool)
         "the set carries the operation forward"
         true
         (Audit.Audited.mem (keeper_name, operation_id) second.audited))

(* A cancel in the queue ends no run, so the journal has no end that the
   transcript could agree with. *)
let test_sweep_leaves_a_request_cancelled_in_the_queue () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-cancelled" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       write_journal ~base_dir ~keeper_name:"cancelled-keeper" ~operation_id:"op-cancelled"
         in_flight_events;
       let pass =
         sweep ~liveness:(fun ~keeper_name:_ ~operation_id:_ -> Audit.Cancelled_in_queue) base_dir
       in
       Alcotest.(check int) "no verdict" 0 (List.length pass.verdicts))

let test_sweep_reports_unanswered_registry_and_retries () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-unanswered" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "fenced-keeper" in
       let operation_id = "op-fenced" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       let unanswered ~keeper_name:_ ~operation_id:_ =
         Audit.Registry_unanswered "owner fenced"
       in
       (match sweep ~liveness:unanswered base_dir with
        | { verdicts = [ (_, _, Audit.Liveness_unknown "owner fenced") ]; audited; _ } ->
          Alcotest.(check bool)
            "an unanswered operation is not marked audited"
            true
            (Audit.Audited.is_empty audited)
        | other ->
          Alcotest.failf "expected one Liveness_unknown, got %d verdicts"
            (List.length other.verdicts));
       (* Once the registry answers, the same file is audited. *)
       match sweep ~liveness:settled base_dir with
       | { verdicts = [ (_, _, verdict) ]; _ } ->
         Alcotest.(check bool)
           "a later pass reads the journal"
           true
           (match verdict with
            | Audit.Liveness_unknown _ -> false
            | Audit.Match | Audit.Results_cut_by_stop _ | Audit.Mismatch _ | Audit.Journal_missing
            | Audit.Journal_unreadable _ | Audit.Journal_truncated
            | Audit.Journal_corrupt _ | Audit.Journal_unsupported_version _ | Audit.Store_unreadable _
            | Audit.Store_corrupt _ -> true)
       | other ->
         Alcotest.failf "expected one verdict, got %d" (List.length other.verdicts))

let test_sweep_reports_unreadable_journal () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-unreadable" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "eacces-keeper" in
       let operation_id = "op-eacces" in
       write_journal ~base_dir ~keeper_name ~operation_id match_events;
       let path = L.journal_path ~base_dir ~keeper_name ~operation_id in
       (* root reads a 0o000 file, so the verdict cannot be observed there. *)
       if Unix.geteuid () <> 0
       then begin
         Unix.chmod path 0o000;
         Fun.protect
           ~finally:(fun () -> try Unix.chmod path 0o600 with _ -> ())
           (fun () ->
              (match Audit.audit_operation ~base_dir ~keeper_name ~operation_id with
               | Audit.Journal_unreadable _ -> ()
               | other ->
                 Alcotest.failf
                   "audit_operation: expected Journal_unreadable, got %s"
                   (Audit.show_verdict other));
              match sweep ~liveness:settled base_dir with
              | { verdicts = [ (_, op, Audit.Journal_unreadable _) ]; _ } ->
                Alcotest.(check string) "sweep names the operation" operation_id op
              | other ->
                Alcotest.failf
                  "sweep: expected one Journal_unreadable, got %d verdicts"
                  (List.length other.verdicts))
       end)

let check_unlisted label expected (pass : Audit.pass) =
  Alcotest.(check (list string)) label expected
    (List.map (fun (entry : Audit.unlisted_folder) -> entry.folder) pass.unlisted)

let test_sweep_reports_a_file_at_the_events_root () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-root" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let root = L.events_dir ~base_dir in
    Fs_compat.mkdir_p (Filename.dirname root);
    check_unlisted "a missing events folder is empty" [] (sweep ~liveness:settled base_dir);
    Out_channel.with_open_bin root (fun _ -> ());
    let pass = sweep ~liveness:settled base_dir in
    check_unlisted "a file blocks the events folder" [ root ] pass;
    Alcotest.(check (list (triple string string verdict)))
      "the blocked folder produces no operation verdicts" [] pass.verdicts)

(* One Keeper's folder that cannot be listed is reported, and a broken journal
   of another Keeper is still found in the same pass. *)
let test_sweep_audits_past_a_folder_it_cannot_list () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-unlisted" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let write keeper_name events =
         write_journal ~base_dir ~keeper_name ~operation_id:"op-1" events;
         Filename.dirname (L.journal_path ~base_dir ~keeper_name ~operation_id:"op-1")
       in
       let locked = write "locked-keeper" match_events in
       let (_ : string) = write "broken-keeper" in_flight_events in
       let root = L.events_dir ~base_dir in
       Out_channel.with_open_bin (Filename.concat root "notes") (fun _ -> ());
       let broken = "broken-keeper", "op-1", Audit.Journal_truncated in
       let check label ~unlisted =
         let pass = sweep ~liveness:settled base_dir in
         check_unlisted label unlisted pass;
         pass
       in
       (* root lists a 0o000 folder, so the refusal cannot be observed there. *)
       if Unix.geteuid () <> 0
       then begin
         let with_mode mode folder f =
           Unix.chmod folder mode;
           Fun.protect ~finally:(fun () -> Unix.chmod folder 0o700) f
         in
         with_mode 0o000 locked (fun () ->
           let pass = check "the folder that cannot be listed" ~unlisted:[ locked ] in
           Alcotest.(check (list (triple string string verdict)))
             "the other Keeper was audited" [ broken ] pass.verdicts);
         with_mode 0o000 root (fun () ->
           let pass = check "the folder above every Keeper" ~unlisted:[ root ] in
           Alcotest.(check int) "nothing was audited" 0 (List.length pass.verdicts))
       end;
       Fs_compat.remove_tree locked;
       let pass = check "a removed folder and a plain file are skipped" ~unlisted:[] in
       Alcotest.(check (list (triple string string verdict)))
         "and the rest is audited" [ broken ] pass.verdicts)

let test_sweep_skips_non_canonical_stem () =
  let base_dir = temp_base_path "keeper-chat-journal-audit-noncanonical" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
       let keeper_name = "nc-keeper" in
       let dir =
         Filename.dirname
           (L.journal_path ~base_dir ~keeper_name ~operation_id:"placeholder")
       in
       Fs_compat.mkdir_p dir;
       let path = Filename.concat dir "Op-ABC.jsonl" in
       let oc = open_out path in
       List.iteri
         (fun seq event ->
            output_string
              oc
              (L.journaled_event_to_string
                 (journaled ~seq ~ts:(100.0 +. (Float.of_int seq *. 0.1)) event));
            output_char oc '\n')
         match_events;
       close_out oc;
       let before = sorted_dir_entries dir in
       (* Settled per the registry: only the non-canonical stem can keep it
          out of the verdicts. *)
       let pass = sweep ~liveness:settled base_dir in
       Alcotest.(check int) "a non-canonical stem is outside the audit" 0
         (List.length pass.verdicts);
       Alcotest.(check (list string))
         "the sweep created no junk directory or file"
         before
         (sorted_dir_entries dir))

let () =
  Alcotest.run
    "keeper_chat_journal_audit"
    [ ( "compare"
      , [ Alcotest.test_case "match" `Quick test_match
        ; Alcotest.test_case
            "terminal outcome mismatch"
            `Quick
            test_terminal_outcome_mismatch
        ; Alcotest.test_case
            "assistant text mismatch"
            `Quick
            test_assistant_text_mismatch
        ; Alcotest.test_case "tool row missing" `Quick test_tool_row_missing
        ; Alcotest.test_case
            "duplicate execution_id is a tool-rows mismatch"
            `Quick
            test_tool_rows_duplicate_execution_id
        ; Alcotest.test_case "seq gap" `Quick test_seq_gap
        ; Alcotest.test_case
            "a cut run before the one that answered"
            `Quick
            test_a_cut_run_before_the_one_that_answered
        ; Alcotest.test_case
            "a journal that starts with a later run"
            `Quick
            test_a_journal_that_starts_with_a_later_run
        ; Alcotest.test_case "truncated journal" `Quick test_truncated
        ; Alcotest.test_case "missing terminal row" `Quick test_missing_terminal_row
        ; Alcotest.test_case
            "surface-post rows are an exclusion class"
            `Quick
            test_surface_post_exclusion
        ; Alcotest.test_case
            "a question posted mid-turn is not the answer"
            `Quick
            test_a_question_posted_mid_turn_is_not_the_answer
        ] )
    ; ( "io"
      , [ Alcotest.test_case
            "audit_operation over a real journal and store"
            `Quick
            test_audit_operation_match
        ; Alcotest.test_case "reply followed by settled failure remains consistent" `Quick
            test_audit_reply_followed_by_settled_failure
        ; Alcotest.test_case
            "batched follower joins shared batch execution tool rows without masking missing follower failure"
            `Quick
            test_audit_batched_follower_interrupted_after_tools
        ; Alcotest.test_case
            "a batch member does not answer for the head's earlier run"
            `Quick
            test_a_batch_member_does_not_answer_for_the_heads_earlier_run
        ; Alcotest.test_case
            "resumed operation joins Operation_native tool rows without Reply_details"
            `Quick
            test_audit_resumed_operation_native_tool_rows
        ; Alcotest.test_case
            "missing journal is Journal_missing"
            `Quick
            test_audit_operation_missing_journal
        ; Alcotest.test_case
            "corrupt journal is Journal_corrupt"
            `Quick
            test_audit_operation_corrupt_journal
        ; Alcotest.test_case "unsupported journal epoch is explicit" `Quick test_audit_operation_unsupported_epoch
        ; Alcotest.test_case
            "unreadable store is Store_unreadable"
            `Quick
            test_audit_operation_store_unreadable
        ; Alcotest.test_case
            "operation ids round-trip through journal_path"
            `Quick
            test_journal_path_round_trips_operation_ids
        ] )
    ; ( "sweep"
      , [ Alcotest.test_case
            "reads by registry liveness, not file age"
            `Quick
            test_sweep_reads_by_registry_liveness_not_file_age
        ; Alcotest.test_case
            "audits each operation once"
            `Quick
            test_sweep_audits_each_operation_once
        ; Alcotest.test_case "retry incomplete reads by operation until resolved" `Quick
            test_retry_until_transcript_is_readable
        ; Alcotest.test_case
            "leaves a request cancelled in the queue"
            `Quick
            test_sweep_leaves_a_request_cancelled_in_the_queue
        ; Alcotest.test_case
            "reports an unanswered registry and retries"
            `Quick
            test_sweep_reports_unanswered_registry_and_retries
        ; Alcotest.test_case
            "reports an unreadable journal"
            `Quick
            test_sweep_reports_unreadable_journal
        ; Alcotest.test_case
            "a file at the events root blocks the pass"
            `Quick
            test_sweep_reports_a_file_at_the_events_root
        ; Alcotest.test_case
            "a folder that cannot be listed does not stop the pass"
            `Quick
            test_sweep_audits_past_a_folder_it_cannot_list
        ; Alcotest.test_case
            "non-canonical stems are skipped without side effects"
            `Quick
            test_sweep_skips_non_canonical_stem
        ; Alcotest.test_case
            "walks on the pool and asks liveness on the caller's domain"
            `Quick
            test_sweep_walks_on_the_pool_and_asks_liveness_here
        ] )
    ]
