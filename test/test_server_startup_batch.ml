(** Late startup workers can share the task name of a new boot. Only
    the batch that reserved the current pending entry may finish it. *)
open Alcotest
module S = Masc.Server_startup_state

let prepare tasks = S.prepare_lazy_tasks ~tasks
let finish batch task = S.finish_lazy_task ~batch ~task
let fail_task batch task error = S.fail_lazy_task ~batch ~task ~error

let batch names = match prepare names with
  | Ok batch -> batch
  | Error e -> fail (S.lazy_prepare_error_to_string e)

let ready () = match S.mark_state_ready () with
  | Ok () -> ()
  | Error e -> fail (S.state_ready_error_to_string e)

let unchanged f =
  let snapshot = S.snapshot () in
  f ();
  check bool "no publication" true (snapshot == S.snapshot ())
;;

let stale completion restart () =
  S.reset ();
  let first = batch ["restore"] in
  ready ();
  restart ();
  let next = batch ["restore"] in
  unchanged (fun () -> completion first "restore");
  check bool "still blocking" true ((S.snapshot ()).phase = S.Blocking);
  ready ();
  check bool "new work remains" true ((S.snapshot ()).phase = S.Lazy);
  finish next "restore";
  check bool "new boot completes" true ((S.snapshot ()).phase = S.Ready)
;;

let duplicate () =
  S.reset ();
  let first = batch ["a"; "b"] in
  finish first "a";
  unchanged (fun () -> fail_task first "a" "late");
  unchanged (fun () -> fail_task first "foreign" "unowned");
  finish first "b";
  let second = batch ["a"] in
  unchanged (fun () -> finish first "a");
  ready ();
  fail_task second "a" "current";
  unchanged (fun () -> fail_task second "a" "replayed");
  check (option string) "first error" (Some "current") (S.snapshot ()).last_error;
  check bool "degraded" true ((S.snapshot ()).phase = S.Degraded)
;;

let admission () =
  S.reset ();
  let reject tasks = unchanged (fun () ->
      check bool "unambiguous reservation" true (Result.is_error (prepare tasks))) in
  reject ["a"; "a"];
  let empty = batch [] in
  let live = batch ["a"] in
  reject ["a"];
  reject ["b"];
  reject [];
  unchanged (fun () -> finish empty "a");
  finish live "a";
  check (list string) "released" [] (S.pending_lazy_tasks ())
;;

let concurrent () =
  S.reset ();
  let names = ["a"; "b"; "c"; "d"] in
  let first = batch names in
  S.reset ();
  let current = batch names in
  ready ();
  let publish task () =
    fail_task first task "old";
    if String.equal task "d" then fail_task current task "new"
    else finish current task in
  let workers = List.map (fun name -> Domain.spawn (publish name)) names in
  List.iter Domain.join workers;
  check (list string) "all current names consumed" [] (S.pending_lazy_tasks ());
  check (option string) "only the new failure sticks" (Some "new") (S.snapshot ()).last_error;
  check bool "readiness preserved" true (S.snapshot ()).state_ready;
  check bool "degraded" true ((S.snapshot ()).phase = S.Degraded)
;;

let () =
  let late batch name = fail_task batch name "late error" in
  run "server_startup_batch" [
    "batch", [
      test_case "late success after reset" `Quick (stale finish S.reset);
      test_case "late failure after reset" `Quick (stale late S.reset);
      test_case "late failure after marking blocking" `Quick (stale late S.mark_blocking);
      test_case "duplicates and reused names" `Quick duplicate;
      test_case "overlapping and duplicate reservations" `Quick admission;
      test_case "concurrent current and stale completions" `Quick concurrent
    ]
  ]
;;
