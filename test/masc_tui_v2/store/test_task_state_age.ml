(* When a Task entered the state it is in, the order the Tasks table lists
   rows in, and which Task the cursor's row is. Each case asserts what the
   store hands to a screen or to an action. Nothing here pins wording or
   layout. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L

(* 2026-12-01T00:00:00Z, and the same day's later hours. *)
let day = "2026-12-01T"
let at hour = Printf.sprintf "%s%02d:00:00Z" day hour

let unix_of hour =
  match Wire_common.parse_rfc3339_unix (at hour) with
  | Ok unix -> unix
  | Error message -> Alcotest.fail message

let task ?created_at id status : Wire_tasks.task =
  {
    id;
    title = "Task " ^ id;
    description = None;
    priority = 1;
    status;
    goal_link = Wire_tasks.Unlinked;
    contract = None;
    created_at;
    updated_at = None;
    unanswered_rejection = None;
  }

let claimed hour = Wire_tasks.Claimed { assignee = "sample-keeper"; claimed_at = hour }

let in_progress hour =
  Wire_tasks.InProgress { assignee = "sample-keeper"; started_at = hour }

let awaiting ~started ~submitted =
  Wire_tasks.AwaitingVerification
    {
      assignee = "sample-keeper";
      started_at = started;
      submitted_at = submitted;
      verification_id = "vrf-1";
    }

let done_at hour =
  Wire_tasks.Done { assignee = "sample-keeper"; completed_at = hour; notes = None }

let cancelled_at hour =
  Wire_tasks.Cancelled
    { cancelled_by = "sample-operator"; cancelled_at = hour; reason = None }

let work_of tasks =
  Work_store.apply_planning ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:[] ~tasks) Work_store.empty

let ids tasks = List.map (fun (tk : Wire_tasks.task) -> tk.id) tasks

let under status work = Work_store.set_task_status_filter status work

let since = Alcotest.(option (float 0.0))

(* --- the instant a status carries --- *)

let test_each_status_names_its_own_instant () =
  let check label expected tk =
    Alcotest.check since label expected (Work_store.task_state_since_unix tk)
  in
  check "claimed: when it was claimed" (Some (unix_of 1))
    (task "a" (claimed (at 1)));
  check "in progress: when it was started" (Some (unix_of 2))
    (task "b" (in_progress (at 2)));
  check "awaiting verification: when it was submitted, not when it was started"
    (Some (unix_of 4))
    (task "c" (awaiting ~started:(at 3) ~submitted:(at 4)));
  check "done: when it was completed" (Some (unix_of 5)) (task "d" (done_at (at 5)));
  check "cancelled: when it was cancelled" (Some (unix_of 6))
    (task "e" (cancelled_at (at 6)));
  (* The server sends a creation time on every row. Each status still reads
     its own instant. *)
  let created = at 0 in
  check "claimed, with a creation time" (Some (unix_of 1))
    (task ~created_at:created "f" (claimed (at 1)));
  check "in progress, with a creation time" (Some (unix_of 2))
    (task ~created_at:created "g" (in_progress (at 2)));
  check "awaiting verification, with a creation time" (Some (unix_of 4))
    (task ~created_at:created "h" (awaiting ~started:(at 3) ~submitted:(at 4)));
  check "done, with a creation time" (Some (unix_of 5))
    (task ~created_at:created "i" (done_at (at 5)));
  check "cancelled, with a creation time" (Some (unix_of 6))
    (task ~created_at:created "j" (cancelled_at (at 6)))

let test_todo_reads_as_its_creation () =
  Alcotest.check since "todo with a creation time" (Some (unix_of 7))
    (Work_store.task_state_since_unix (task ~created_at:(at 7) "a" Wire_tasks.Todo));
  Alcotest.check since "todo with no creation time has no instant" None
    (Work_store.task_state_since_unix (task "b" Wire_tasks.Todo))

(* --- a Task whose rejection nobody has answered --- *)

let rejected ?(delivery = Wire_tasks.Delivered) ~started ~rejected_at id
    : Wire_tasks.task =
  {
    (task id (in_progress started)) with
    unanswered_rejection =
      Some { Wire_tasks.committed_at = rejected_at; delivery };
  }

(* A rejected Task is InProgress with the instant it was first started. The
   row carries the rejection, and the Task counts from that. *)
let test_a_rejected_task_counts_from_the_rejection () =
  Alcotest.check since
    "written to the producer's queue: when the rejection was committed, not \
     when the Task was first started"
    (Some (unix_of 6))
    (Work_store.task_state_since_unix
       (rejected ~started:(at 1) ~rejected_at:(at 6) "a"));
  Alcotest.check since "still to be delivered: the same instant"
    (Some (unix_of 6))
    (Work_store.task_state_since_unix
       (rejected ~delivery:Wire_tasks.Awaiting_delivery ~started:(at 1)
          ~rejected_at:(at 6) "b"));
  Alcotest.check since
    "a rejection time that is no instant gives none, not the first start" None
    (Work_store.task_state_since_unix
       (rejected ~started:(at 1) ~rejected_at:"not a time" "c"))

(* By first start the order would be rejected-2, rejected-5, started-3. *)
let test_a_rejected_task_takes_its_place_by_the_rejection () =
  let work =
    work_of
      [
        task "started-3" (in_progress (at 3));
        rejected ~started:(at 1) ~rejected_at:(at 5) "rejected-5";
        rejected ~started:(at 0) ~rejected_at:(at 2) "rejected-2";
      ]
  in
  Alcotest.(check (list string))
    "Active: the Task rejected longest ago first, among those started"
    [ "rejected-2"; "started-3"; "rejected-5" ]
    (ids (Work_store.filtered_tasks (under Work_store.Status_active work)))

let test_an_instant_that_is_not_rfc3339_is_no_instant () =
  List.iter
    (fun raw ->
      Alcotest.check since (Printf.sprintf "%S" raw) None
        (Work_store.task_state_since_unix (task "a" (in_progress raw))))
    [ ""; "now"; "yesterday"; "2026-12-01"; "1796083200" ]

(* The age cell draws nothing for an instant at or before the epoch. Such a
   row has no instant for the order either, so it is not the first row with an
   empty age. *)
let test_an_instant_at_or_before_the_epoch_is_no_instant () =
  List.iter
    (fun raw ->
      Alcotest.check since raw None
        (Work_store.task_state_since_unix (task "a" (in_progress raw))))
    [ "1970-01-01T00:00:00Z"; "1969-12-31T23:59:59Z"; "0001-01-01T00:00:00Z" ];
  let work =
    work_of
      [ task "epoch" (in_progress "1970-01-01T00:00:00Z"); task "timed" (in_progress (at 1)) ]
  in
  Alcotest.(check (list string)) "it comes after the rows that have an instant"
    [ "timed"; "epoch" ]
    (ids (Work_store.filtered_tasks (under Work_store.Status_active work)))

(* --- the order of the table --- *)

(* Backlog order: b, a, untimed, c, tie, todo-late, done-late, untimed-2,
   todo-early, done-early. Among the in-flight rows [a] began first, then [b]
   and [tie] at the same hour, then [c]; two have no instant. The Todo and the
   Done rows are each in the backlog with the later one first. *)
let backlog =
  [
    task "b" (in_progress (at 3));
    task "a" (claimed (at 1));
    task "untimed" (in_progress "not a time");
    task "c" (awaiting ~started:(at 2) ~submitted:(at 9));
    task "tie" (claimed (at 3));
    task ~created_at:(at 7) "todo-late" Wire_tasks.Todo;
    task "done-late" (done_at (at 8));
    task "untimed-2" (claimed "");
    task ~created_at:(at 0) "todo-early" Wire_tasks.Todo;
    task "done-early" (done_at (at 4));
  ]

let in_flight_longest_first = [ "a"; "b"; "tie"; "c"; "untimed"; "untimed-2" ]

let test_in_flight_rows_read_longest_first () =
  let work = work_of backlog in
  Alcotest.(check (list string))
    "Active: earliest instant first, same instant in backlog order, the rows \
     with no instant last and in backlog order"
    in_flight_longest_first
    (ids (Work_store.filtered_tasks (under Work_store.Status_active work)));
  Alcotest.(check bool) "Active is ordered by time in state" true
    (Work_store.tasks_ordered_by_time_in_state (under Work_store.Status_active work));
  Alcotest.(check bool) "Awaiting verification is ordered by time in state" true
    (Work_store.tasks_ordered_by_time_in_state
       (under Work_store.Status_awaiting_verification work));
  let two_waiting =
    work_of
      [
        task "late" (awaiting ~started:(at 0) ~submitted:(at 6));
        task "early" (awaiting ~started:(at 5) ~submitted:(at 2));
      ]
  in
  Alcotest.(check (list string))
    "Awaiting verification: the longest wait for a verdict first"
    [ "early"; "late" ]
    (ids
       (Work_store.filtered_tasks
          (under Work_store.Status_awaiting_verification two_waiting)))

let test_the_other_chips_keep_the_backlog_order () =
  let work = work_of backlog in
  let every = ids backlog in
  Alcotest.(check (list string)) "All" every
    (ids (Work_store.filtered_tasks (under Work_store.Status_all work)));
  Alcotest.(check (list string)) "Unlinked" every
    (ids (Work_store.filtered_tasks (under Work_store.Status_unlinked work)));
  (* In each pair the backlog has the later row first. *)
  Alcotest.(check (list string)) "Todo" [ "todo-late"; "todo-early" ]
    (ids (Work_store.filtered_tasks (under Work_store.Status_todo work)));
  Alcotest.(check (list string)) "Done" [ "done-late"; "done-early" ]
    (ids (Work_store.filtered_tasks (under Work_store.Status_done work)));
  List.iter
    (fun status ->
      Alcotest.(check bool) "not ordered by time in state" false
        (Work_store.tasks_ordered_by_time_in_state (under status work)))
    Work_store.[ Status_all; Status_unlinked; Status_todo; Status_done ]

let test_a_search_narrows_the_ordered_rows () =
  let work =
    { (under Work_store.Status_active (work_of backlog)) with filter_query = "t" }
  in
  (* "t" is in every title ("Task …"); the ids narrow it no further. *)
  Alcotest.(check (list string)) "the order holds under a search"
    in_flight_longest_first
    (ids (Work_store.filtered_tasks work));
  let only_tie = { work with filter_query = "tie" } in
  Alcotest.(check (list string)) "one row" [ "tie" ]
    (ids (Work_store.filtered_tasks only_tie))

(* --- the row under the cursor --- *)

(* An action is sent for [selected_task]; the screen draws [filtered_tasks].
   They must name the same Task at every index, under every chip. *)
let test_the_cursor_row_is_the_task_an_action_is_sent_for () =
  let base = work_of backlog in
  List.iter
    (fun status ->
      List.iter
        (fun query ->
          let work =
            { base with task_status_filter = status; filter_query = query }
          in
          let rows = Work_store.filtered_tasks work in
          List.iter
            (fun index ->
              let expected = if index < 0 then None else List.nth_opt rows index in
              let seen = Work_store.selected_task { work with selected_index = index } in
              Alcotest.(check (option string))
                (Printf.sprintf "index %d" index)
                (Option.map (fun (tk : Wire_tasks.task) -> tk.id) expected)
                (Option.map (fun (tk : Wire_tasks.task) -> tk.id) seen))
            [ -1; 0; 1; 2; 3; 4; 5; 6; 7; 8; 9; 10 ])
        [ ""; "tie"; "task"; "unmatched" ])
    Work_store.all_task_status_filters

let test_selecting_a_task_by_id_lands_on_its_row () =
  let work = under Work_store.Status_active (work_of backlog) in
  List.iter
    (fun id ->
      match Work_store.select_task_by_id ~task_id:id work with
      | Error `Not_listed -> Alcotest.failf "%s is listed under Active" id
      | Ok selected ->
          Alcotest.(check (option string)) id (Some id)
            (Option.map
               (fun (tk : Wire_tasks.task) -> tk.id)
               (Work_store.selected_task selected)))
    in_flight_longest_first

(* --- the cursor across a Tasks reply --- *)

let selected_id work =
  Option.map (fun (tk : Wire_tasks.task) -> tk.id) (Work_store.selected_task work)

let on_tasks_tab work = Work_store.set_tab Nav.Work_tasks work

let reply tasks work =
  Work_store.apply_planning_tasks ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:[] ~tasks) work

let cursor_on id work =
  match Work_store.select_task_by_id ~task_id:id work with
  | Ok selected -> selected
  | Error `Not_listed -> Alcotest.failf "%s is not listed" id

(* Three Tasks in flight: [a] claimed first, then [b], then [c]. *)
let a = task "a" (in_progress (at 1))
let b = task "b" (claimed (at 2))
let c = task "c" (awaiting ~started:(at 0) ~submitted:(at 3))

let check_cursor label ~before ~after ~on ~rows ~chip =
  let work = cursor_on on (under chip (on_tasks_tab (work_of before))) in
  let next = reply after work in
  Alcotest.(check (list string)) (label ^ ": the rows after the reply") rows
    (ids (Work_store.filtered_tasks next));
  Alcotest.(check (option string)) (label ^ ": the cursor is on the same Task")
    (Some on) (selected_id next)

(* A Task that changes state under an ordered chip takes a new place, and the
   cursor follows the Task it was on. *)
let test_the_cursor_follows_its_task_when_a_reply_reorders_rows () =
  let active = Work_store.Status_active in
  check_cursor "the cursor's Task is submitted and goes last" ~chip:active
    ~before:[ a; b; c ]
    ~after:[ task "a" (awaiting ~started:(at 1) ~submitted:(at 5)); b; c ]
    ~on:"a" ~rows:[ "b"; "c"; "a" ];
  check_cursor "a Task above the cursor is started and goes last" ~chip:active
    ~before:[ a; b; c ]
    ~after:[ a; task "b" (in_progress (at 6)); c ]
    ~on:"c" ~rows:[ "a"; "c"; "b" ];
  check_cursor "a rejected Task returns with its first start and goes first"
    ~chip:active ~before:[ a; b; c ]
    ~after:[ a; b; task "c" (in_progress (at 0)) ]
    ~on:"a" ~rows:[ "c"; "a"; "b" ];
  let waiting hour id = task id (awaiting ~started:(at 0) ~submitted:(at hour)) in
  check_cursor "a resubmitted Task goes last under Awaiting verification"
    ~chip:Work_store.Status_awaiting_verification
    ~before:[ waiting 1 "x"; waiting 2 "y"; waiting 3 "z" ]
    ~after:[ waiting 9 "x"; waiting 2 "y"; waiting 3 "z" ]
    ~on:"y" ~rows:[ "y"; "z"; "x" ]

(* Under a chip in backlog order a row added or removed above the cursor
   shifts the rest. *)
let test_the_cursor_follows_its_task_when_rows_are_added_or_removed () =
  let todo id = task ~created_at:(at 1) id Wire_tasks.Todo in
  check_cursor "a row is added above the cursor" ~chip:Work_store.Status_all
    ~before:[ todo "p"; todo "q" ]
    ~after:[ todo "new"; todo "p"; todo "q" ]
    ~on:"q" ~rows:[ "new"; "p"; "q" ];
  check_cursor "a row above the cursor is removed" ~chip:Work_store.Status_all
    ~before:[ todo "p"; todo "q"; todo "r" ]
    ~after:[ todo "q"; todo "r" ]
    ~on:"r" ~rows:[ "q"; "r" ]

let test_a_task_no_longer_listed_leaves_the_index () =
  let work =
    cursor_on "b" (under Work_store.Status_active (on_tasks_tab (work_of [ a; b; c ])))
  in
  Alcotest.(check int) "the cursor is on the second row" 1 work.selected_index;
  (* [b] is done: it leaves the Active chip. *)
  let next = reply [ a; task "b" (done_at (at 7)); c ] work in
  Alcotest.(check int) "the index is where it was" 1 next.selected_index;
  Alcotest.(check (option string)) "the row there is another Task" (Some "c")
    (selected_id next);
  (* The list shrinks below the index: no Task is under the cursor. *)
  let last = cursor_on "c" (under Work_store.Status_active (on_tasks_tab (work_of [ a; b; c ]))) in
  let shrunk = reply [ a ] last in
  Alcotest.(check int) "the index is kept past the end" 2 shrunk.selected_index;
  Alcotest.(check (option string)) "no Task is under it" None (selected_id shrunk)

(* Two rows can carry one id. A cursor on the second stays on the second. *)
let test_a_cursor_on_a_repeated_id_does_not_move () =
  let twice = [ task "same" (in_progress (at 1)); task "same" (in_progress (at 2)) ] in
  let work = under Work_store.Status_all (on_tasks_tab (work_of twice)) in
  let second = Work_store.move_selection ~max_detail_scroll:(lazy 0) ~delta:1 work in
  Alcotest.(check int) "the cursor is on the second row" 1 second.selected_index;
  Alcotest.(check int) "it is still there after the same reply" 1
    (reply twice second).selected_index

(* Off the Tasks tab the index belongs to another list. *)
let test_a_reply_on_another_tab_leaves_the_index () =
  let work = cursor_on "a" (under Work_store.Status_active (on_tasks_tab (work_of [ a; b; c ]))) in
  let elsewhere = { (Work_store.set_tab Nav.Work_schedules work) with selected_index = 0 } in
  let next = reply [ task "a" (awaiting ~started:(at 1) ~submitted:(at 5)); b; c ] elsewhere in
  Alcotest.(check int) "the index is untouched" 0 next.selected_index

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "masc_tui_v2 task state age"
    [
      ( "instant"
      , [
          case "each status names its own instant"
            test_each_status_names_its_own_instant;
          case "todo reads as its creation" test_todo_reads_as_its_creation;
          case "an instant that is not RFC 3339 is no instant"
            test_an_instant_that_is_not_rfc3339_is_no_instant;
          case "an instant at or before the epoch is no instant"
            test_an_instant_at_or_before_the_epoch_is_no_instant;
        ] );
      ( "rejection"
      , [
          case "a rejected Task counts from the rejection"
            test_a_rejected_task_counts_from_the_rejection;
          case "a rejected Task takes its place by the rejection"
            test_a_rejected_task_takes_its_place_by_the_rejection;
        ] );
      ( "order"
      , [
          case "in-flight rows read longest first"
            test_in_flight_rows_read_longest_first;
          case "the other chips keep the backlog order"
            test_the_other_chips_keep_the_backlog_order;
          case "a search narrows the ordered rows"
            test_a_search_narrows_the_ordered_rows;
        ] );
      ( "cursor"
      , [
          case "the cursor row is the Task an action is sent for"
            test_the_cursor_row_is_the_task_an_action_is_sent_for;
          case "selecting a Task by id lands on its row"
            test_selecting_a_task_by_id_lands_on_its_row;
        ] );
      ( "reply"
      , [
          case "the cursor follows its Task when a reply reorders rows"
            test_the_cursor_follows_its_task_when_a_reply_reorders_rows;
          case "the cursor follows its Task when rows are added or removed"
            test_the_cursor_follows_its_task_when_rows_are_added_or_removed;
          case "a Task no longer listed leaves the index"
            test_a_task_no_longer_listed_leaves_the_index;
          case "a cursor on a repeated id does not move"
            test_a_cursor_on_a_repeated_id_does_not_move;
          case "a reply on another tab leaves the index"
            test_a_reply_on_another_tab_leaves_the_index;
        ] );
    ]
