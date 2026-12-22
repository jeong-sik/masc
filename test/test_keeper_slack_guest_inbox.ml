(** A Keeper's Slack guest inbox and its table (RFC
    a-keeper-answers-its-slack-guests §3.2): the transition matrix, one
    [received] row per event, one message at a time per conversation, a
    message that acted never runs again, claims that end with their run and
    name the row that made them, released messages that wait for a newer
    message or a new run, what a server start closes, one shared inbox per
    file, the threads guests joined, and a table built from the whole file,
    on real files in a temporary directory. *)

open Alcotest

module Inbox = Masc.Keeper_slack_guest_inbox
module Line = Masc.Keeper_slack_guest_inbox_line
module Table = Masc.Keeper_slack_guest_inbox_table
module Wire = Masc.Keeper_slack_guest_inbox_wire
module Conversation = Masc.Keeper_slack_guest_conversation

let engine_name = "sangsu"
let team_id = "T0001"
let channel_id = "C0001"

let get label = function
  | Ok value -> value
  | Error detail -> failf "%s: %s" label detail
;;

let event n = get "event id" (Line.Event_id.of_string (Printf.sprintf "Ev%04d" n))
let ts value = get "ts" (Line.Ts.of_string value)
let old_run = Line.Run_id.fresh ()
let new_run = Line.Run_id.fresh ()
let run_word run = Line.Run_id.to_string run

let authz label of_string value =
  of_string value |> Result.map_error Authz_id.error_to_string |> get label
;;

let sender_of user =
  { Conversation.team = authz "team" Authz_types.Slack_team_id.of_string team_id
  ; user = authz "user" Authz_types.Slack_user_id.of_string user
  }
;;

let thread_key ?(engine_name = engine_name) ?(channel_id = channel_id) root_ts =
  Conversation.key
    ~engine_name
    ~team_id
    ~channel_id
    ~thread:(Conversation.Thread root_ts)
    ~sender:(sender_of "U0001")
  |> Result.map_error Conversation.key_error_to_string
  |> get "key"
;;

let dm_key dm_channel =
  Conversation.key
    ~engine_name
    ~team_id
    ~channel_id:dm_channel
    ~thread:Conversation.Direct_message
    ~sender:(sender_of "U0001")
  |> Result.map_error Conversation.key_error_to_string
  |> get "dm key"
;;

(* Message [n] in [conversation]; its own [ts] is unique per [n]. *)
let message ?dm_thread ?(text = "hello") conversation n : Line.received =
  { event_id = event n
  ; conversation
  ; grant_id = authz "grant" Authz_types.Slack_guest_grant_id.of_string "grant-1"
  ; text
  ; ts = ts (Printf.sprintf "1700000000.%06d" n)
  ; dm_thread
  }
;;

let ok label = function
  | Ok value -> value
  | Error error -> failf "%s: %s" label (Inbox.error_to_string error)
;;

let with_base_path f =
  Eio_main.run
  @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "slack-guest-inbox-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)
;;

let load ?(engine_name = engine_name) base_path =
  ok "load" (Inbox.load ~base_path ~engine_name)
;;

let inbox_path ?(engine_name = engine_name) base_path = Inbox.path ~base_path ~engine_name

let file_bytes ?(engine_name = engine_name) base_path =
  In_channel.with_open_bin (inbox_path ~engine_name base_path) In_channel.input_all
;;

let write_file path bytes =
  Out_channel.with_open_gen
    [ Open_wronly; Open_creat; Open_trunc; Open_binary ]
    0o600
    path
    (fun channel -> Out_channel.output_string channel bytes)
;;

let append_raw base_path bytes =
  Fs_compat.mkdir_p (Filename.dirname (inbox_path base_path));
  Out_channel.with_open_gen
    [ Open_append; Open_binary; Open_creat ]
    0o600
    (inbox_path base_path)
    (fun channel -> Out_channel.output_string channel bytes)
;;

(* A process holds one inbox per file, so a later process is played by the
   same bytes under another base path: its load reads them afresh. *)
let restarts = Atomic.make 0

let restart ?(engine_name = engine_name) base_path =
  let next = Filename.concat base_path (Printf.sprintf "restart-%d" (Atomic.fetch_and_add restarts 1)) in
  let target = inbox_path ~engine_name next in
  Fs_compat.mkdir_p (Filename.dirname target);
  write_file target (file_bytes ~engine_name base_path);
  next, load ~engine_name next
;;

let receive inbox received =
  match ok "receive" (Inbox.receive inbox received) with
  | Inbox.Received_new -> ()
  | Inbox.Duplicate -> fail "a new message was a duplicate"
;;

let claim inbox run_id = ok "claim" (Inbox.claim_next inbox run_id)

let claimed_id inbox run_id =
  claim inbox run_id
  |> Option.map (fun (claimed : Inbox.claimed) -> Line.Event_id.to_string claimed.received.event_id)
;;

(* The claim of the message [claim_next] must give: event [n]. *)
let claim_of inbox run_id n =
  match claim inbox run_id with
  | Some claimed when Line.Event_id.equal claimed.received.event_id (event n) -> claimed.claim
  | Some claimed ->
    failf "claimed %s, not %s" (Line.Event_id.to_string claimed.received.event_id)
      (Line.Event_id.to_string (event n))
  | None -> failf "nothing to claim, not %s" (Line.Event_id.to_string (event n))
;;

let ids events = List.map Line.Event_id.to_string events
let some_id n = Some (Line.Event_id.to_string (event n))

let state_of inbox n =
  match Table.find (Inbox.table inbox) (event n) with
  | Some entry -> Table.state_to_string entry.Table.state
  | None -> "absent"
;;

let last_row ?(engine_name = engine_name) base_path =
  match
    List.rev (String.split_on_char '\n' (file_bytes ~engine_name base_path) |> List.filter (( <> ) ""))
  with
  | last :: (_ : string list) ->
    (match Wire.of_row last with
     | Ok line -> line
     | Error error -> failf "the last row: %s" (Wire.decode_error_to_string error))
  | [] -> fail "the inbox has no row"
;;

let row_count base_path =
  String.split_on_char '\n' (file_bytes base_path) |> List.filter (( <> ) "") |> List.length
;;

let check_same_table_after_reload label base_path inbox =
  let (_ : string), reloaded = restart base_path in
  check bool label true (Table.equal (Inbox.table inbox) (Inbox.table reloaded))
;;

let refused_stale label = function
  | Error (Inbox.Stale_claim (_ : Table.stale_claim)) -> ()
  | Error error -> failf "%s: %s" label (Inbox.error_to_string error)
  | Ok (_ : unit) -> failf "%s: a stale claim was written" label
;;

(* ---- the rows ---- *)

let every_kind_of_row =
  let id = event 1 in
  [ Line.Received (message (thread_key "1700000000.000001") 1)
  ; Line.Received (message (dm_key "D0001") 1)
  ; Line.Received (message ~dm_thread:(Line.Direct_reply (ts "1700000000.000001")) (dm_key "D0001") 2)
  ; Line.Received (message ~dm_thread:(Line.Messages_tab (ts "1700000000.000001")) (dm_key "D0001") 3)
  ; Line.Claimed { event_id = id; run_id = old_run }
  ; Line.Released { event_id = id; reason = Line.Before_answer_cause.Account_busy }
  ; Line.Acting { event_id = id }
  ; Line.Answering { event_id = id; text = "an answer" }
  ; Line.Answered { event_id = id; reply_ts = ts "1700000001.000001" }
  ; Line.Failed { event_id = id; reason = Line.Executor Line.Executor_failure.Send_not_applied }
  ; Line.Failed { event_id = id; reason = Line.Executor Line.Executor_failure.Send_failed }
  ; Line.Failed { event_id = id; reason = Line.Executor Line.Executor_failure.Executor_raised }
  ; Line.Failed { event_id = id; reason = Line.After_acting Line.Before_answer_cause.Zone_uncertain }
  ; Line.Failed { event_id = id; reason = Line.Restart_while_answering }
  ]
;;

let test_every_row_reads_back_as_written () =
  List.iter
    (fun line ->
       let row = Wire.to_row line in
       let body = String.sub row 0 (String.length row - 1) in
       match Wire.of_row body with
       | Ok decoded -> check string "the row again" row (Wire.to_row decoded)
       | Error error -> failf "%s: %s" body (Wire.decode_error_to_string error))
    every_kind_of_row;
  (match Wire.of_row {|{"kind":"forgotten","event_id":"Ev0001"}|} with
   | Error (Wire.Unknown_kind "forgotten") -> ()
   | Error error -> failf "an unknown kind: %s" (Wire.decode_error_to_string error)
   | Ok (_ : Line.t) -> fail "an unknown kind was read");
  match Wire.of_row {|{"kind":"acting","event_id":"Ev0001","extra":1}|} with
  | Error (Wire.Bad_shape Line.Acting_kind) -> ()
  | Error error -> failf "an extra member: %s" (Wire.decode_error_to_string error)
  | Ok (_ : Line.t) -> fail "a row with an extra member was read"
;;

(* A [received] row names the app that received the message: the
   conversation's Keeper's own. A row naming another Keeper's app does not
   read. *)
let test_a_row_naming_another_keepers_app_does_not_read () =
  let row = Wire.to_row (Line.Received (message (thread_key "1700000000.000001") 1)) in
  let body = String.sub row 0 (String.length row - 1) in
  let other_app =
    match Yojson.Safe.from_string body with
    | `Assoc members ->
      `Assoc
        (List.map
           (fun (name, value) ->
              if String.equal name "app"
              then name, `Assoc [ "kind", `String "keeper_app"; "keeper_name", `String "luna" ]
              else name, value)
           members)
    | other -> failf "a received row is a JSON object: %s" (Yojson.Safe.to_string other)
  in
  (match Wire.of_row body with
   | Ok (Line.Received received) ->
     check string "its own Keeper's app" engine_name received.conversation.engine_name
   | Ok (_ : Line.t) -> fail "a received row read back as another kind"
   | Error error -> failf "the written row: %s" (Wire.decode_error_to_string error));
  match Wire.of_row (Yojson.Safe.to_string other_app) with
  | Error (Wire.Invalid_value { kind = Line.Received_kind; field = "app"; _ }) -> ()
  | Error error -> failf "another Keeper's app: %s" (Wire.decode_error_to_string error)
  | Ok (_ : Line.t) -> fail "a row naming another Keeper's app was read"
;;

(* ---- the transition matrix ---- *)

(* Each state, as the rows that put event 1 in it, all claims by [old_run]. *)
let states =
  let id = event 1 in
  let received = Line.Received (message (thread_key "1700000000.000001") 1) in
  let claimed = Line.Claimed { event_id = id; run_id = old_run } in
  let answering = Line.Answering { event_id = id; text = "an answer" } in
  [ "none", []
  ; "received", [ received ]
  ; "claimed", [ received; claimed ]
  ; ( "released"
    , [ received
      ; claimed
      ; Line.Released { event_id = id; reason = Line.Before_answer_cause.Zone_uncertain }
      ] )
  ; "acting", [ received; claimed; Line.Acting { event_id = id } ]
  ; "answering", [ received; claimed; answering ]
  ; "answered", [ received; claimed; answering; Line.Answered { event_id = id; reply_ts = ts "1700000001.000002" } ]
  ; ( "failed"
    , [ received
      ; claimed
      ; Line.Failed { event_id = id; reason = Line.Executor Line.Executor_failure.Walk_failed }
      ] )
  ]
;;

let rows =
  let id = event 1 in
  [ "received", Line.Received (message (thread_key "1700000000.000001") 1)
  ; "claimed by the holder's run", Line.Claimed { event_id = id; run_id = old_run }
  ; "claimed by another run", Line.Claimed { event_id = id; run_id = new_run }
  ; "released", Line.Released { event_id = id; reason = Line.Before_answer_cause.Account_busy }
  ; "acting", Line.Acting { event_id = id }
  ; "answering", Line.Answering { event_id = id; text = "an answer" }
  ; "answered", Line.Answered { event_id = id; reply_ts = ts "1700000001.000003" }
  ; "failed", Line.Failed { event_id = id; reason = Line.Executor Line.Executor_failure.Refused_on_recheck }
  ]
;;

let claimed_by run = "claimed by run " ^ run_word run
let in_run word run = word ^ " in run " ^ run_word run

(* The pairs RFC §3.2 allows, with the state each leads to. Every other
   pair of [states] and [rows] must be refused. The run that released a
   message does not take it again before a newer message arrives. *)
let allowed =
  [ ("none", "received"), "received"
  ; ("received", "claimed by the holder's run"), claimed_by old_run
  ; ("received", "claimed by another run"), claimed_by new_run
  ; ("released", "claimed by another run"), claimed_by new_run
  ; ("claimed", "claimed by another run"), claimed_by new_run
  ; ("claimed", "released"), "released by run " ^ run_word old_run
  ; ("claimed", "acting"), in_run "acting" old_run
  ; ("claimed", "answering"), in_run "answering" old_run
  ; ("claimed", "failed"), "failed"
  ; ("acting", "answering"), in_run "answering" old_run
  ; ("acting", "failed"), "failed"
  ; ("answering", "answered"), "answered"
  ; ("answering", "failed"), "failed"
  ]
;;

let table_of label lines =
  List.fold_left
    (fun table line ->
       match Table.apply table line with
       | Ok table -> table
       | Error error -> failf "%s: %s" label (Table.apply_error_to_string error))
    (Table.empty ~engine_name)
    lines
;;

let test_the_matrix_takes_exactly_the_allowed_pairs () =
  let pairs = ref 0 in
  List.iter
    (fun (state_name, prefix) ->
       let table = table_of state_name prefix in
       List.iter
         (fun (row_name, line) ->
            incr pairs;
            let label = Printf.sprintf "%s then %s" state_name row_name in
            match List.assoc_opt (state_name, row_name) allowed, Table.apply table line with
            | Some expected, Ok table ->
              (match Table.find table (event 1) with
               | Some entry -> check string label expected (Table.state_to_string entry.Table.state)
               | None -> failf "%s: the event is gone" label)
            | Some (_ : string), Error error ->
              failf "%s was refused: %s" label (Table.apply_error_to_string error)
            | None, Ok (_ : Table.t) -> failf "%s was taken" label
            | None, Error (Table.Illegal (_ : Table.illegal_transition)) -> ()
            | None, Error (Table.Foreign_keeper _ as error) ->
              failf "%s: %s" label (Table.apply_error_to_string error))
         rows)
    states;
  check int "every pair was tried" (List.length states * List.length rows) !pairs
;;

type outcome =
  | Writes
  | Writes_nothing  (** Taken, with no row: a close of a message being answered. *)
  | Matrix_refuses
  | Claim_refuses

(* The executor's writes through the store, from each state a claim
   reaches, with that claim. A claim that no longer holds the message is
   refused before the matrix is asked; one that holds it gets the matrix's
   answer. A refusal writes nothing. *)
let test_the_store_takes_a_write_only_from_the_claim_that_holds_it () =
  with_base_path
  @@ fun base_path ->
  let reach inbox claim = function
    | "claimed" -> ()
    | "released" ->
      let (_ : Inbox.closed) =
        ok "close" (Inbox.close_before_answer inbox claim Line.Before_answer_cause.Account_busy)
      in
      ()
    | "acting" -> ok "acting" (Inbox.mark_acting inbox claim)
    | "answering" -> ok "answering" (Inbox.answering inbox claim ~text:"an answer")
    | "answered" ->
      ok "answering" (Inbox.answering inbox claim ~text:"an answer");
      ok "answered" (Inbox.answered inbox claim ~reply_ts:(ts "1700000001.000003"))
    | "failed" -> ok "fail" (Inbox.fail inbox claim Line.Executor_failure.Refused_on_recheck)
    | other -> failf "no way to reach %s" other
  in
  let write inbox claim = function
    | "close" ->
      Inbox.close_before_answer inbox claim Line.Before_answer_cause.Zone_uncertain
      |> Result.map (fun (_ : Inbox.closed) -> ())
    | "acting" -> Inbox.mark_acting inbox claim
    | "answering" -> Inbox.answering inbox claim ~text:"an answer"
    | "answered" -> Inbox.answered inbox claim ~reply_ts:(ts "1700000001.000003")
    | "failed" -> Inbox.fail inbox claim Line.Executor_failure.Walk_failed
    | other -> failf "no write %s" other
  in
  let writes = [ "close"; "acting"; "answering"; "answered"; "failed" ] in
  let stale = [ Claim_refuses; Claim_refuses; Claim_refuses; Claim_refuses; Claim_refuses ] in
  let expected =
    [ "claimed", [ Writes; Writes; Writes; Matrix_refuses; Writes ]
    ; "released", stale
    ; "acting", [ Writes; Matrix_refuses; Writes; Matrix_refuses; Writes ]
    ; "answering", [ Writes_nothing; Matrix_refuses; Matrix_refuses; Writes; Writes ]
    ; "answered", stale
    ; "failed", stale
    ]
  in
  List.iteri
    (fun index (state_name, outcomes) ->
       List.iteri
         (fun write_index (write_name, outcome) ->
            let engine_name = Printf.sprintf "k%d-%d" index write_index in
            let inbox = load ~engine_name base_path in
            receive inbox (message (thread_key ~engine_name "1700000000.000001") 1);
            let claim = claim_of inbox old_run 1 in
            reach inbox claim state_name;
            let before = file_bytes ~engine_name base_path in
            let label = Printf.sprintf "%s then %s" state_name write_name in
            match outcome, write inbox claim write_name with
            | Writes, Ok () -> ()
            | (Writes | Writes_nothing), Error error -> failf "%s: %s" label (Inbox.error_to_string error)
            | (Matrix_refuses | Claim_refuses), Ok () -> failf "%s was written" label
            | Writes_nothing, Ok ()
            | Matrix_refuses, Error (Inbox.Refused (Table.Illegal (_ : Table.illegal_transition)))
            | Claim_refuses, Error (Inbox.Stale_claim (_ : Table.stale_claim)) ->
              check string (label ^ ": the file is as it was") before (file_bytes ~engine_name base_path)
            | (Matrix_refuses | Claim_refuses), Error error ->
              failf "%s: %s" label (Inbox.error_to_string error))
         (List.combine writes outcomes))
    expected
;;

(* ---- the store ---- *)

let test_every_load_of_one_file_shares_one_inbox () =
  with_base_path
  @@ fun base_path ->
  let gateway = load base_path in
  let runner = load (base_path ^ "/./") in
  check bool "one value for two spellings" true (gateway == runner);
  check (option string) "an idle runner finds nothing" None (claimed_id runner old_run);
  receive gateway (message (thread_key "1700000000.000001") 1);
  check (option string) "the runner takes the gateway's row at once" (some_id 1) (claimed_id runner old_run);
  check string "the gateway sees the runner's claim" (claimed_by old_run) (state_of gateway 1)
;;

let test_one_received_row_per_event () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  let first = message (thread_key "1700000000.000001") 1 in
  receive inbox first;
  let again = ok "receive again" (Inbox.receive inbox first) in
  check bool "the second is a duplicate" true (again = Inbox.Duplicate);
  let (_ : string), restarted = restart base_path in
  let after_restart = ok "receive after a restart" (Inbox.receive restarted first) in
  check bool "a resend after a restart is a duplicate" true (after_restart = Inbox.Duplicate);
  check int "one row" 1 (row_count base_path)
;;

let test_send_outcomes_survive_restart () =
  List.iter (fun failure ->
    with_base_path (fun base_path ->
      let inbox = load base_path in
      receive inbox (message (thread_key "1700000000.000001") 1);
      let current = claim_of inbox old_run 1 in
      ok "answering" (Inbox.answering inbox current ~text:"answer");
      ok "close delivery" (Inbox.fail inbox current failure);
      let next, reloaded = restart base_path in
      let (_ : Inbox.restart_plan) = ok "restart" (Inbox.on_start reloaded new_run) in
      check bool "the recorded result is preserved" true
        (last_row next = Line.Failed { event_id = event 1; reason = Line.Executor failure });
      check (option string) "no automatic second delivery" None (claimed_id reloaded new_run)))
    Line.Executor_failure.[Send_not_applied; Send_failed]
;;

let test_a_conversation_takes_one_message_at_a_time () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  let thread = thread_key "1700000000.000001" in
  let dm = dm_key "D0001" in
  receive inbox (message thread 1);
  receive inbox (message thread 2);
  receive inbox (message dm 3);
  receive inbox (message dm 4);
  let one = claim_of inbox old_run 1 in
  let three = claim_of inbox old_run 3 in
  check (option string) "both conversations wait" None (claimed_id inbox old_run);
  ok "answering" (Inbox.answering inbox one ~text:"one");
  check (option string) "an answer being sent still holds the thread" None (claimed_id inbox old_run);
  ok "answered" (Inbox.answered inbox one ~reply_ts:(ts "1700000001.000001"));
  let (_ : Inbox.claim) = claim_of inbox old_run 2 in
  (match Inbox.close_before_answer inbox three Line.Before_answer_cause.Account_busy with
   | Ok Inbox.Put_back -> ()
   | Ok Inbox.Closed_after_acting -> fail "a message that never acted was closed"
   | Ok Inbox.Already_answering -> fail "a message never answered was answering"
   | Error error -> fail (Inbox.error_to_string error));
  check (option string) "a released message waits" None (claimed_id inbox old_run);
  receive inbox (message dm 5);
  let three = claim_of inbox old_run 3 in
  ok "fail" (Inbox.fail inbox three Line.Executor_failure.Walk_failed);
  check (option string) "after a failure the next one" (some_id 4) (claimed_id inbox old_run);
  check_same_table_after_reload "the file gives the same table" base_path inbox
;;

let test_a_message_that_acted_is_never_claimed_again () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  let one = claim_of inbox old_run 1 in
  ok "acting" (Inbox.mark_acting inbox one);
  check (option string) "not by another run" None (claimed_id inbox new_run);
  let restarted_base, restarted = restart base_path in
  check (option string) "not after a restart" None (claimed_id restarted new_run);
  let plan = ok "on start" (Inbox.on_start restarted (Line.Run_id.fresh ())) in
  check (list string) "the guest is told" (ids [ event 1 ])
    (List.map (fun (received : Line.received) -> Line.Event_id.to_string received.event_id) plan.Inbox.notify);
  check string "closed" "failed" (state_of restarted 1);
  let (_ : string), again = restart restarted_base in
  check (option string) "not after the start" None (claimed_id again (Line.Run_id.fresh ()))
;;

let test_a_claim_ends_with_its_run () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  check (option string) "claimed" (some_id 1) (claimed_id inbox old_run);
  check (option string) "not twice by the same run" None (claimed_id inbox old_run);
  let (_ : string), restarted = restart base_path in
  check (option string) "the same run after a restart" None (claimed_id restarted old_run);
  check (option string) "a later run takes it" (some_id 1) (claimed_id restarted new_run);
  check (option string) "not twice by the later run" None (claimed_id restarted new_run);
  check string "held by the later run" (claimed_by new_run) (state_of restarted 1)
;;

(* A claim names its row, so a claim the message was taken again under,
   or one of a run that ended, writes nothing. *)
let test_a_claim_that_no_longer_holds_its_message_writes_nothing () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  let first = claim_of inbox old_run 1 in
  let (_ : Inbox.closed) =
    ok "close" (Inbox.close_before_answer inbox first Line.Before_answer_cause.Account_busy)
  in
  receive inbox (message (thread_key "1700000000.000002") 2);
  let second = claim_of inbox old_run 1 in
  let before = file_bytes base_path in
  refused_stale "the first claim of the same run" (Inbox.mark_acting inbox first);
  check string "nothing written" before (file_bytes base_path);
  ok "the claim that holds it" (Inbox.mark_acting inbox second);
  let ended_run = claim_of inbox old_run 2 in
  let restarted_base, restarted = restart base_path in
  let (_ : Inbox.claim) = claim_of restarted new_run 2 in
  let before = file_bytes restarted_base in
  refused_stale "a claim of the run that ended" (Inbox.answering restarted ended_run ~text:"late");
  check string "nothing written after the restart" before (file_bytes restarted_base)
;;

let test_a_released_message_waits_for_a_newer_message_or_a_new_run () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  let one = claim_of inbox old_run 1 in
  let (_ : Inbox.closed) =
    ok "close" (Inbox.close_before_answer inbox one Line.Before_answer_cause.Account_busy)
  in
  let rows = row_count base_path in
  check (option string) "not at once by the run that gave it back" None (claimed_id inbox old_run);
  check (option string) "nor when asked again" None (claimed_id inbox old_run);
  check int "asking wrote nothing" rows (row_count base_path);
  let (_ : string), restarted = restart base_path in
  check (option string) "the next start's run takes it" (some_id 1) (claimed_id restarted new_run);
  receive inbox (message (thread_key "1700000000.000002") 2);
  check (option string) "a newer guest message lets the same run take it" (some_id 1)
    (claimed_id inbox old_run)
;;

let causes =
  [ Line.Before_answer_cause.Account_busy
  ; Line.Before_answer_cause.Zone_uncertain
  ; Line.Before_answer_cause.Exit_without_state
  ]
;;

(* The inbox, not the executor, picks the row: [released] without an
   [acting] row, [failed] after one, for each cause; after [answering] no
   row, and the message is still [answering]. *)
let test_close_before_answer_puts_back_or_closes_by_the_table () =
  with_base_path
  @@ fun base_path ->
  List.iteri
    (fun index cause ->
       let engine_name = Printf.sprintf "c%d" index in
       let inbox = load ~engine_name base_path in
       let last_row () = last_row ~engine_name base_path in
       List.iter
         (fun n -> receive inbox (message (thread_key ~engine_name (Printf.sprintf "1700000000.%06d" n)) n))
         [ 1; 2; 3 ];
       let one = claim_of inbox old_run 1 in
       (match Inbox.close_before_answer inbox one cause with
        | Ok Inbox.Put_back -> ()
        | Ok Inbox.Closed_after_acting -> fail "a message that never acted was closed"
        | Ok Inbox.Already_answering -> fail "a message never answered was answering"
        | Error error -> fail (Inbox.error_to_string error));
       (match last_row () with
        | Line.Released { reason; event_id = _ } when reason = cause -> ()
        | other -> failf "without acting: %s" (Wire.to_row other));
       let two = claim_of inbox old_run 2 in
       ok "acting" (Inbox.mark_acting inbox two);
       (match Inbox.close_before_answer inbox two cause with
        | Ok Inbox.Closed_after_acting -> ()
        | Ok Inbox.Put_back -> fail "a message that acted was put back"
        | Ok Inbox.Already_answering -> fail "a message never answered was answering"
        | Error error -> fail (Inbox.error_to_string error));
       (match last_row () with
        | Line.Failed { reason = Line.After_acting closed; event_id = _ } when closed = cause -> ()
        | other -> failf "after acting: %s" (Wire.to_row other));
       let three = claim_of inbox old_run 3 in
       ok "answering" (Inbox.answering inbox three ~text:"three");
       (match Inbox.close_before_answer inbox three cause with
        | Ok Inbox.Already_answering -> ()
        | Ok (Inbox.Put_back | Inbox.Closed_after_acting) ->
          fail "a message being answered was closed as before the answer"
        | Error error -> fail (Inbox.error_to_string error));
       match last_row () with
       | Line.Answering { event_id = _; text = "three" } -> ()
       | other -> failf "while answering: %s" (Wire.to_row other))
    causes
;;

let test_a_start_sorts_what_was_left () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  let conversation n = thread_key (Printf.sprintf "1700000000.%06d" n) in
  (* Messages 1..6 are worked on by [old_run]; 7 and 8 are only received. *)
  List.iter (fun n -> receive inbox (message (conversation n) n)) [ 1; 2; 3; 4; 5; 6; 7; 8 ];
  let claims = List.map (fun n -> n, claim_of inbox old_run n) [ 1; 2; 3; 4; 5; 6; 7; 8 ] in
  let claim n = List.assoc n claims in
  (* 1 and 8 stay claimed by [old_run], 2 is released, 3 acted, 4 is being
     answered, 5 acted and is being answered, 6 is answered, 7 failed, and 9
     arrives after the claims. *)
  let (_ : Inbox.closed) =
    ok "release 2" (Inbox.close_before_answer inbox (claim 2) Line.Before_answer_cause.Zone_uncertain)
  in
  ok "act 3" (Inbox.mark_acting inbox (claim 3));
  ok "answering 4" (Inbox.answering inbox (claim 4) ~text:"four");
  ok "acting 5" (Inbox.mark_acting inbox (claim 5));
  ok "answering 5" (Inbox.answering inbox (claim 5) ~text:"five");
  ok "answering 6" (Inbox.answering inbox (claim 6) ~text:"six");
  ok "answered 6" (Inbox.answered inbox (claim 6) ~reply_ts:(ts "1700000006.000001"));
  ok "fail 7" (Inbox.fail inbox (claim 7) Line.Executor_failure.Size_refused);
  receive inbox (message (conversation 9) 9);
  let restarted_base, restarted = restart base_path in
  let plan = ok "on start" (Inbox.on_start restarted new_run) in
  check (list string) "run again" (ids [ event 1; event 2; event 8; event 9 ]) (ids plan.Inbox.rerunnable);
  check (list string) "acted: tell the guest" (ids [ event 3 ])
    (List.map (fun (received : Line.received) -> Line.Event_id.to_string received.event_id) plan.Inbox.notify);
  check (list string) "answering: close without a word" (ids [ event 4; event 5 ]) (ids plan.Inbox.closed_silently);
  List.iter (fun n -> check string "closed" "failed" (state_of restarted n)) [ 3; 4; 5 ];
  check_same_table_after_reload "the closing rows are in the file" restarted_base restarted;
  check (option string) "the start's run takes the oldest" (some_id 1) (claimed_id restarted new_run)
;;

(* A run id is made new at each start. One the inbox has seen would make
   the old rows look like the new run's own work in flight, so the start is
   refused and the run's rows stay as they are. *)
let test_a_start_refuses_a_run_that_already_claimed () =
  with_base_path
  @@ fun base_path ->
  let run = Line.Run_id.fresh () in
  check bool "a new id each start" false (Line.Run_id.equal run (Line.Run_id.fresh ()));
  let inbox = load base_path in
  List.iter
    (fun n -> receive inbox (message (thread_key (Printf.sprintf "1700000000.%06d" n)) n))
    [ 1; 2; 3 ];
  let one = claim_of inbox run 1 in
  ok "acting" (Inbox.mark_acting inbox one);
  let two = claim_of inbox run 2 in
  ok "answering" (Inbox.answering inbox two ~text:"two");
  let three = claim_of inbox run 3 in
  let before = file_bytes base_path in
  let refused label inbox =
    match Inbox.on_start inbox run with
    | Error (Inbox.Start_refused (Table.Run_seen seen)) ->
      check bool (label ^ ": the run is named") true (Line.Run_id.equal seen run)
    | Error error -> failf "%s: %s" label (Inbox.error_to_string error)
    | Ok (_ : Inbox.restart_plan) -> failf "%s: a start reused a run id that claimed" label
  in
  refused "in the same process" inbox;
  check string "nothing written" before (file_bytes base_path);
  check string "its acting row is left alone" (in_run "acting" run) (state_of inbox 1);
  check string "its answering row is left alone" (in_run "answering" run) (state_of inbox 2);
  check string "its claim is left alone" (claimed_by run) (state_of inbox 3);
  let (_ : string), restarted = restart base_path in
  refused "in a later process" restarted;
  ok "its walks go on" (Inbox.answered inbox two ~reply_ts:(ts "1700000002.000001"));
  ok "and close" (Inbox.fail inbox one Line.Executor_failure.Walk_failed);
  ok "and end" (Inbox.fail inbox three Line.Executor_failure.Runtime_refused)
;;

let test_a_start_that_closes_an_acting_head_lets_the_next_message_in () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  let thread = thread_key "1700000000.000001" in
  receive inbox (message thread 1);
  receive inbox (message thread 2);
  let one = claim_of inbox old_run 1 in
  ok "acting" (Inbox.mark_acting inbox one);
  check (option string) "the second message waits" None (claimed_id inbox old_run);
  let (_ : string), restarted = restart base_path in
  let plan = ok "on start" (Inbox.on_start restarted new_run) in
  check (list string) "the acted head is closed" (ids [ event 1 ])
    (List.map (fun (received : Line.received) -> Line.Event_id.to_string received.event_id) plan.Inbox.notify);
  check (list string) "the next one is left to run" (ids [ event 2 ]) (ids plan.Inbox.rerunnable);
  check (option string) "the thread's next message" (some_id 2) (claimed_id restarted new_run)
;;

let test_joined_threads_come_back_after_a_reload () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  receive inbox (message (dm_key "D0001") 2);
  let one = claim_of inbox old_run 1 in
  ok "fail" (Inbox.fail inbox one Line.Executor_failure.Walk_failed);
  let (_ : string), reloaded = restart base_path in
  let joined ?(grant = "grant-1") channel thread_ts =
    Inbox.joined_thread
      reloaded
      ~grant_id:(authz "grant" Authz_types.Slack_guest_grant_id.of_string grant)
      ~team_id:(authz "team" Authz_types.Slack_team_id.of_string team_id)
      ~channel_id:(authz "channel" Authz_types.Slack_channel_id.of_string channel)
      ~thread_ts
  in
  check bool "the guest's thread, after its message failed" true (joined channel_id "1700000000.000001");
  check bool "a new grant must join separately" false
    (joined ~grant:"grant-2" channel_id "1700000000.000001");
  check bool "another thread" false (joined channel_id "1700000000.000009");
  check bool "a direct message joins no thread" false (joined "D0001" "1700000000.000002")
;;

let test_another_keepers_message_is_refused () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  match Inbox.receive inbox (message (thread_key ~engine_name:"other" "1.1") 1) with
  | Error (Inbox.Refused (Table.Foreign_keeper { engine_name = "other"; _ })) -> ()
  | Error error -> fail (Inbox.error_to_string error)
  | Ok (_ : Inbox.receipt) -> fail "another Keeper's message was received"
;;

(* ---- the file ---- *)

let test_an_inbox_past_64_kib_loads_whole () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  let text = String.make 600 'x' in
  for n = 1 to 200 do
    receive inbox (message ~text (thread_key (Printf.sprintf "1700000000.%06d" (n mod 10))) n)
  done;
  check bool "the file is past 64 KiB" true (String.length (file_bytes base_path) > 65_536);
  let (_ : string), reloaded = restart base_path in
  check int "every message" 200 (List.length (Table.entries (Inbox.table reloaded)));
  check bool "the same table" true (Table.equal (Inbox.table inbox) (Inbox.table reloaded));
  check (option string) "the first message is the first claim" (some_id 1) (claimed_id reloaded old_run)
;;

let test_a_bad_row_stops_the_load_at_its_byte () =
  with_base_path (fun base_path ->
    append_raw base_path (Wire.to_row (Line.Received (message (thread_key "1700000000.000001") 1)));
    let offset = String.length (file_bytes base_path) in
    append_raw base_path "not json\n";
    append_raw base_path (Wire.to_row (Line.Received (message (thread_key "1700000000.000002") 2)));
    (match Inbox.load ~base_path ~engine_name with
     | Error (Inbox.Bad_row { offset = at; problem = Inbox.Undecodable_row (Wire.Not_json _); path = _ }) ->
       check int "the bad row's byte" offset at
     | Error error -> fail (Inbox.error_to_string error)
     | Ok (_ : Inbox.t) -> fail "an inbox with a bad row loaded");
    (* A failed load leaves nothing behind: the next one reads the file. *)
    write_file (inbox_path base_path) (String.sub (file_bytes base_path) 0 offset);
    check int "the next load reads the mended file" 1
      (List.length (Table.entries (Inbox.table (load base_path)))));
  with_base_path (fun base_path ->
    append_raw base_path (Wire.to_row (Line.Received (message (thread_key "1700000000.000001") 1)));
    let offset = String.length (file_bytes base_path) in
    append_raw base_path (Wire.to_row (Line.Answered { event_id = event 9; reply_ts = ts "1700000009.000009" }));
    match Inbox.load ~base_path ~engine_name with
    | Error (Inbox.Bad_row { offset = at; problem = Inbox.Refused_row (Table.Illegal _); path = _ }) ->
      check int "the refused row's byte" offset at
    | Error error -> fail (Inbox.error_to_string error)
    | Ok (_ : Inbox.t) -> fail "an inbox with an unknown event's row loaded")
;;

(* A row's app is the conversation Keeper's own; a row naming any other app
   stops the load, and the error names the file, so an operator finds the
   inbox to delete (changelog of #60624). *)
let test_a_row_of_another_app_stops_the_load () =
  with_base_path
  @@ fun base_path ->
  let rec another_app = function
    | `Assoc members ->
      `Assoc
        (List.map
           (fun (name, value) ->
             if String.equal name "app" then name, `Assoc [ "kind", `String "another" ]
             else name, another_app value)
           members)
    | `List items -> `List (List.map another_app items)
    | json -> json
  in
  let row = Wire.to_row (Line.Received (message (thread_key "1700000000.000001") 1)) in
  append_raw
    base_path
    (Yojson.Safe.to_string (another_app (Yojson.Safe.from_string (String.trim row))) ^ "\n");
  let path = inbox_path base_path in
  match Inbox.load ~base_path ~engine_name with
  | Error
      (Inbox.Bad_row
         { offset; problem = Inbox.Undecodable_row (Wire.Invalid_value { field; _ }); path = at } as
       error) ->
    check string "the member" "app" field;
    check int "the first row" 0 offset;
    check string "the file" path at;
    let text = Inbox.error_to_string error in
    let n = String.length path in
    let rec names i = i + n <= String.length text && (String.sub text i n = path || names (i + 1)) in
    check bool "the message names the file" true (names 0)
  | Error error -> fail (Inbox.error_to_string error)
  | Ok (_ : Inbox.t) -> fail "a row of another app loaded"
;;

(* An append past rows the table does not know writes nothing; the write
   reads the file and decides once more on what it holds. *)
let test_rows_written_behind_the_table_are_read_and_the_write_decided_again () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  append_raw base_path (Wire.to_row (Line.Received (message (thread_key "1700000000.000002") 2)));
  receive inbox (message (thread_key "1700000000.000003") 3);
  check int "the table read the row it missed" 3 (List.length (Table.entries (Inbox.table inbox)));
  append_raw base_path (Wire.to_row (Line.Received (message (thread_key "1700000000.000004") 4)));
  (match Inbox.receive inbox (message (thread_key "1700000000.000004") 4) with
   | Ok Inbox.Duplicate -> ()
   | Ok Inbox.Received_new -> fail "a message written behind the table was written again"
   | Error error -> fail (Inbox.error_to_string error));
  check int "one row per message" 4 (row_count base_path);
  check_same_table_after_reload "the file gives the same table" base_path inbox
;;

let test_a_torn_row_is_no_row_and_the_next_write_cuts_it () =
  with_base_path
  @@ fun base_path ->
  let inbox = load base_path in
  receive inbox (message (thread_key "1700000000.000001") 1);
  append_raw base_path {|{"kind":"claimed","event_id":"Ev00|};
  let restarted_base, reloaded = restart base_path in
  check string "the row is still received" "received" (state_of reloaded 1);
  check (option string) "claimed" (some_id 1) (claimed_id reloaded old_run);
  check_same_table_after_reload "the fragment is gone" restarted_base reloaded
;;

(* The append refuses an inbox with a second hard link before it writes a
   byte: a real failure, with no hook in the store. Whether the [claimed]
   row reached the file anyway is played by writing it behind the table. *)
let test_a_claim_whose_append_failed_is_settled_by_the_next_write () =
  let failed_claim base_path inbox =
    let link = inbox_path base_path ^ ".second-link" in
    Unix.link (inbox_path base_path) link;
    Fun.protect
      ~finally:(fun () -> Unix.unlink link)
      (fun () ->
         match Inbox.claim_next inbox old_run with
         | Error
             (Inbox.Write_failed
                { failure = Inbox.Append_failed { error = Fs_compat.Existing_jsonl_refused _; _ }
                ; path = _
                }) -> ()
         | Error error -> fail (Inbox.error_to_string error)
         | Ok (_ : Inbox.claimed option) -> fail "a claim was written to a refused file")
  in
  with_base_path (fun base_path ->
    let inbox = load base_path in
    receive inbox (message (thread_key "1700000000.000001") 1);
    failed_claim base_path inbox;
    append_raw base_path (Wire.to_row (Line.Claimed { event_id = event 1; run_id = old_run }));
    check (option string) "the row reached the file: no executor holds it" None (claimed_id inbox old_run);
    (match last_row base_path with
     | Line.Released { reason = Line.Before_answer_cause.Exit_without_state; event_id = _ } -> ()
     | other -> failf "the last row is %s" (Wire.to_row other));
    check string "given back" ("released by run " ^ run_word old_run) (state_of inbox 1);
    receive inbox (message (thread_key "1700000000.000002") 2);
    check (option string) "taken again after a newer message" (some_id 1) (claimed_id inbox old_run);
    check_same_table_after_reload "the file gives the same table" base_path inbox);
  with_base_path (fun base_path ->
    let inbox = load base_path in
    receive inbox (message (thread_key "1700000000.000001") 1);
    failed_claim base_path inbox;
    let rows = row_count base_path in
    check (option string) "the row did not reach the file: claimed at once" (some_id 1)
      (claimed_id inbox old_run);
    check int "one row more, the claim" (rows + 1) (row_count base_path))
;;

let () =
  run
    "Keeper_slack_guest_inbox"
    [ ( "rows"
      , [ test_case "every row reads back as written" `Quick test_every_row_reads_back_as_written
        ; test_case "a row naming another Keeper's app does not read" `Quick
            test_a_row_naming_another_keepers_app_does_not_read
        ] )
    ; ( "matrix"
      , [ test_case "the matrix takes exactly the allowed pairs" `Quick
            test_the_matrix_takes_exactly_the_allowed_pairs
        ; test_case "the store takes a write only from the claim that holds it" `Quick
            test_the_store_takes_a_write_only_from_the_claim_that_holds_it
        ] )
    ; ( "store"
      , [ test_case "every load of one file shares one inbox" `Quick
            test_every_load_of_one_file_shares_one_inbox
        ; test_case "one received row per event" `Quick test_one_received_row_per_event
        ; test_case "send outcomes survive restart" `Quick test_send_outcomes_survive_restart
        ; test_case "a conversation takes one message at a time" `Quick
            test_a_conversation_takes_one_message_at_a_time
        ; test_case "a message that acted is never claimed again" `Quick
            test_a_message_that_acted_is_never_claimed_again
        ; test_case "a claim ends with its run" `Quick test_a_claim_ends_with_its_run
        ; test_case "a claim that no longer holds its message writes nothing" `Quick
            test_a_claim_that_no_longer_holds_its_message_writes_nothing
        ; test_case "a released message waits for a newer message or a new run" `Quick
            test_a_released_message_waits_for_a_newer_message_or_a_new_run
        ; test_case "close before answer puts back or closes by the table" `Quick
            test_close_before_answer_puts_back_or_closes_by_the_table
        ; test_case "a start sorts what was left" `Quick test_a_start_sorts_what_was_left
        ; test_case "a start refuses a run that already claimed" `Quick
            test_a_start_refuses_a_run_that_already_claimed
        ; test_case "a start that closes an acting head lets the next message in" `Quick
            test_a_start_that_closes_an_acting_head_lets_the_next_message_in
        ; test_case "joined threads come back after a reload" `Quick
            test_joined_threads_come_back_after_a_reload
        ; test_case "another Keeper's message is refused" `Quick test_another_keepers_message_is_refused
        ] )
    ; ( "file"
      , [ test_case "an inbox past 64 KiB loads whole" `Quick test_an_inbox_past_64_kib_loads_whole
        ; test_case "a bad row stops the load at its byte" `Quick
            test_a_bad_row_stops_the_load_at_its_byte
        ; test_case "a row of another app stops the load" `Quick
            test_a_row_of_another_app_stops_the_load
        ; test_case "rows written behind the table are read and the write decided again" `Quick
            test_rows_written_behind_the_table_are_read_and_the_write_decided_again
        ; test_case "a torn row is no row and the next write cuts it" `Quick
            test_a_torn_row_is_no_row_and_the_next_write_cuts_it
        ; test_case "a claim whose append failed is settled by the next write" `Quick
            test_a_claim_whose_append_failed_is_settled_by_the_next_write
        ] )
    ]
;;
