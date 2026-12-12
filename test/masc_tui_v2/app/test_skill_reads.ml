open Alcotest
open Masc_tui_core
module Reads = Masc_tui_app.Skill_reads

let read ?(epoch = Epoch.initial) ?(reference = "alpha") ?(revision = "r1") reads f =
  let reference_json = `Assoc [ "content_revision", `String revision ] in
  Reads.run reads ~epoch ~reference ~reference_json f

let check_admitted msg expected result =
  check bool msg expected (Option.is_some result)

let test_overlapping () =
  let reads = Reads.create () in
  let started = Semaphore.Binary.make false in
  let finish = Semaphore.Binary.make false in
  let worker =
    Domain.spawn (fun () ->
      Fun.protect ~finally:(fun () -> Semaphore.Binary.release started)
        (fun () ->
          read reads (fun () ->
            Semaphore.Binary.release started;
            Semaphore.Binary.acquire finish)))
  in
  let joined = ref false in
  let release () =
    if not !joined then (
      joined := true;
      Semaphore.Binary.release finish;
      check_admitted "original request finished" true (Domain.join worker))
  in
  Fun.protect ~finally:release (fun () ->
    Semaphore.Binary.acquire started;
    check_admitted "same source is coalesced" false (read reads Fun.id);
    check_admitted "a reconnect can read it" true
      (read ~epoch:(Epoch.next Epoch.initial) reads Fun.id);
    check_admitted "another inspector can read" true (read ~reference:"beta" reads Fun.id);
    check_admitted "alpha stays claimed across beta" false (read reads Fun.id);
    let newer = read ~revision:"r2" reads (fun () ->
      release ();
      check_admitted "old completion cannot release r2" false
        (read ~revision:"r2" reads Fun.id))
    in
    check_admitted "changed revision starts independently" true newer);
  check_admitted "completion allows another request" true (read ~revision:"r2" reads Fun.id)

let test_exception () =
  let reads = Reads.create () in
  let exception Interrupted in
  check_raises "propagate the exception" Interrupted
    (fun () -> ignore (read reads (fun () -> raise Interrupted)));
  check_admitted "cleanup after exception" true (read reads Fun.id)

let test_cancel () =
  Eio_main.run (fun _ ->
      let reads = Reads.create () in
      let started, signal = Eio.Promise.create () in
      Eio.Fiber.first
        (fun () ->
          ignore (read reads (fun () ->
            Eio.Promise.resolve signal ();
            Eio.Fiber.await_cancel ()));
          fail "cancelled read returned")
        (fun () -> Eio.Promise.await started);
      check_admitted "cleanup after Eio cancellation" true (read reads Fun.id))

let () =
  run "skill reads" [ "ownership", [
    test_case "overlapping reads across domains" `Quick test_overlapping;
    test_case "Eio cancellation" `Quick test_cancel;
    test_case "interrupted callback" `Quick test_exception;
  ]]
