open Alcotest
open Masc
module Watch = Patchbay_cable_line_watch
module Input = Server_observation_input
module FC = Patchbay_first_class

let keeper change = Input.Keeper { keeper = "solo"; change }

(* Only a queue commit takes a cable row out of a queue. *)
let test_inputs_that_wake_the_watch () =
  List.iter
    (fun (label, input, expected) -> check bool label expected (Watch.can_wake input))
    [
      ("the event queue", keeper Input.Event_queue, true);
      ( "the queue's waiting rows",
        keeper
          (Input.Waiting_inventory Keeper_waiting_inventory_broadcast.Event_queue),
        true );
      ("a turn", keeper Input.Turn, false);
      ("a turn's start or finish", keeper Input.Composite, false);
      ("a Keeper made or removed", Input.Every_keeper_row, false);
      (* Routing's notice and the worker's own notice must not wake it. *)
      ( "the patchbay dataset",
        Input.Dataset Workspace_dataset_event.Patchbay,
        false );
    ]

let temp_dir () =
  let dir = Filename.temp_file "test_patchbay_cable_line_watch_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let rec remove path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path

let with_record ?(pooled = false) f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Time_compat.clear_clock ();
      remove base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      let run () = f ~masc_root:(Workspace.masc_dir config) in
      if pooled then
        (* [Pool_work] submits to the pool of [Executor_pool_ref]. *)
        Eio.Switch.run (fun sw ->
          let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
          Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) run)
      else run ())

(* The line routing writes when a cable adds a row to [keeper]'s queue. *)
let delivered ~at ~keeper ~event_id : Patchbay_passage.t =
  let ends : Patchbay_signal.cable_ends =
    {
      from_end = { FC.owner = FC.Mod_tasks; port = FC.Out_task_submitted };
      to_end = { FC.target = FC.Mod_keeper keeper; port = FC.In_keeper_inbox };
    }
  in
  {
    Patchbay_passage.at;
    patch_id = "p";
    cable_id = "cable-1";
    ends;
    envelope =
      {
        Patchbay_signal.event_id;
        source = FC.Mod_tasks;
        subject_key = "task-" ^ event_id;
        fact = Patchbay_signal.Task_submitted;
        refs = [];
        actor = None;
      };
    receiver = Patchbay_passage.Keeper { name = keeper; wake = FC.Wake_carry };
    outcome = Patchbay_passage.Delivered { row_id = Some event_id };
  }

let append ~masc_root line =
  match Patchbay_passage_store.append ~masc_root line with
  | Ok () -> ()
  | Error detail -> failf "append: %s" detail

(* The queues the test sets, the Keepers whose queue is not read, whether a
   notice fails, and how many notices were tried. [compute] is one
   computation of the watch, run when the test calls it. *)
type harness = {
  queues : (string * string list) list ref;
  unread : string list ref;
  fails : bool ref;
  notices : int ref;
  compute : unit -> unit;
}

let harness ~masc_root =
  let watch = Watch.create () in
  let queues = ref [] in
  let unread = ref [] in
  let fails = ref false in
  let notices = ref 0 in
  let queue keeper =
    if List.mem keeper !unread then Error "the queue was not read"
    else Ok (Option.value (List.assoc_opt keeper !queues) ~default:[])
  in
  let compute () =
    match Watch.read ~masc_root ~now:(Unix.gettimeofday ()) ~queue with
    | Error detail -> failf "read: %s" detail
    | Ok reading -> (
        match
          Watch.offer watch reading ~announce:(fun () ->
              incr notices;
              if !fails then Error (Failure "down") else Ok ())
        with
        | Last_announced.Announced | Unchanged | Not_sent (_ : exn) -> ())
  in
  { queues; unread; fails; notices; compute }

(* RFC a-notice-names-the-read-that-changed §3.8, server 2: a Keeper no group
   holds is still watched. *)
let test_a_taken_cable_row_sends_one_notice () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  w.queues := [ ("solo", [ "ev-1" ]) ];
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  w.compute ();
  check int "a row still waiting sends nothing" 0 !(w.notices);
  w.queues := [ ("solo", []) ];
  w.compute ();
  check int "the turn took the row" 1 !(w.notices);
  w.compute ();
  check int "the same rows send nothing again" 1 !(w.notices)

let judged_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
         String.ends_with ~suffix:"Patchbay_cable_line_watch.judge"
           (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let test_a_reading_is_judged_on_the_pool () =
  with_record ~pooled:true @@ fun ~masc_root ->
  let w = harness ~masc_root in
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  let before = judged_on_the_pool () in
  w.compute ();
  check int "the taken row is news" 1 !(w.notices);
  w.compute ();
  check int "the same reading is not" 1 !(w.notices);
  check int "each was judged by one pool job" 2 (judged_on_the_pool () - before)

(* The queue commits a row before routing writes its passage line, and the
   line itself sends no input. *)
let test_a_row_read_before_its_passage_line () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  w.compute ();
  check int "the first row is gone" 1 !(w.notices);
  w.queues := [ ("solo", [ "ev-2" ]) ];
  w.compute ();
  check int "a row with no passage line yet sends nothing" 1 !(w.notices);
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-2");
  w.queues := [ ("solo", []) ];
  w.compute ();
  check int "the turn took the second row" 2 !(w.notices)

(* A queue that was not read is not an empty queue, and the patchbay names
   it: a queue that goes unread, and one read again, each send one notice. *)
let test_a_queue_not_read () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  w.compute ();
  check int "the row is gone" 1 !(w.notices);
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-2");
  w.queues := [ ("solo", [ "ev-2" ]) ];
  w.compute ();
  check int "the second row still waits" 1 !(w.notices);
  w.unread := [ "solo" ];
  w.compute ();
  check int "the patchbay names the queue it could not read" 2 !(w.notices);
  w.compute ();
  check int "a queue still not read sends nothing again" 2 !(w.notices);
  (* A row a panel fork took never entered the queue. *)
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"duo" ~event_id:"ev-3");
  w.compute ();
  check int "another Keeper's row still counts" 3 !(w.notices);
  (* Read as empty, the queue would have lost ev-2 and stayed off the unread
     list: the reading that finds ev-2 again would send nothing. *)
  w.unread := [];
  w.compute ();
  check int "the queue read again draws its rows again" 4 !(w.notices);
  w.compute ();
  check int "then nothing" 4 !(w.notices)

(* [<masc_root>/patchbay-passages/YYYY-MM/DD.jsonl], by the UTC day. *)
let day_file ~masc_root at =
  let tm = Unix.gmtime at in
  Filename.concat masc_root
    (Printf.sprintf "patchbay-passages/%04d-%02d/%02d.jsonl" (tm.Unix.tm_year + 1900)
       (tm.Unix.tm_mon + 1) tm.Unix.tm_mday)

(* Removing a day takes rows away; a new row in the same computation keeps the
   count, and the watch still sees it. *)
let test_a_removed_day_does_not_hide_a_new_row () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  let now = Unix.gettimeofday () in
  let earlier = now -. (2.0 *. 86_400.0) in
  append ~masc_root (delivered ~at:earlier ~keeper:"solo" ~event_id:"ev-old");
  w.compute ();
  check int "the old row is gone" 1 !(w.notices);
  let old_file = day_file ~masc_root earlier in
  check bool "the old day file exists" true (Sys.file_exists old_file);
  Unix.unlink old_file;
  append ~masc_root (delivered ~at:now ~keeper:"solo" ~event_id:"ev-new");
  w.compute ();
  check int "the new row is gone" 2 !(w.notices);
  w.compute ();
  check int "nothing new after that" 2 !(w.notices);
  (* The removed day's row left the baseline: the same row again is new. *)
  append ~masc_root (delivered ~at:now ~keeper:"solo" ~event_id:"ev-old");
  w.compute ();
  check int "a removed day's row is not held" 3 !(w.notices)

let test_a_notice_that_fails_goes_out_with_the_next_computation () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  w.fails := true;
  w.compute ();
  check int "the notice is tried" 1 !(w.notices);
  w.fails := false;
  w.compute ();
  check int "the same rows are announced again" 2 !(w.notices);
  w.compute ();
  check int "then nothing" 2 !(w.notices)

(* A notice that fails leaves no baseline, so the next computation sends one
   even when it reads what the baseline held before the failed notice. *)
let test_a_failed_notice_of_an_unread_queue_goes_out_next () =
  with_record @@ fun ~masc_root ->
  let w = harness ~masc_root in
  append ~masc_root (delivered ~at:(Unix.gettimeofday ()) ~keeper:"solo" ~event_id:"ev-1");
  w.queues := [ ("solo", [ "ev-1" ]) ];
  w.compute ();
  check int "a row still waiting sends nothing" 0 !(w.notices);
  w.unread := [ "solo" ];
  w.fails := true;
  w.compute ();
  check int "the notice of the unread queue is tried" 1 !(w.notices);
  w.fails := false;
  w.unread := [];
  w.compute ();
  check int "the next computation sends it" 2 !(w.notices);
  w.compute ();
  check int "then nothing" 2 !(w.notices)

let () =
  run "patchbay_cable_line_watch"
    [
      ( "inputs",
        [ test_case "the inputs that wake the watch" `Quick test_inputs_that_wake_the_watch ] );
      ( "rows",
        [
          test_case "a taken cable row sends one notice" `Quick
            test_a_taken_cable_row_sends_one_notice;
          test_case "a reading is judged on the pool" `Quick
            test_a_reading_is_judged_on_the_pool;
          test_case "a row read before its passage line" `Quick
            test_a_row_read_before_its_passage_line;
          test_case "a queue not read" `Quick test_a_queue_not_read;
          test_case "a removed day does not hide a new row" `Quick
            test_a_removed_day_does_not_hide_a_new_row;
          test_case "a notice that fails goes out with the next computation"
            `Quick test_a_notice_that_fails_goes_out_with_the_next_computation;
          test_case "a failed notice of an unread queue goes out next" `Quick
            test_a_failed_notice_of_an_unread_queue_goes_out_next;
        ] );
    ]
