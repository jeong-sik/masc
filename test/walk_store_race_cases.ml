(* Two fibers on one receipt, with Fs_compat on the Eio file system so each
   file call yields as it does in the server. The store lock is what keeps
   the read and the write of one step together; without it these lose an
   update or let a step happen twice. Each race runs several times, as one
   run may happen to interleave harmlessly. *)

open Walk_store_support

let runs = 20

let each_run masc_dir f =
  for run = 1 to runs do
    f (key ~event:(Printf.sprintf "race-%d" run) ()) masc_dir
  done

(* Sends to two recipients at once: both results must be kept. *)
let test_record_send_race () =
  in_eio (fun () ->
      with_masc_dir (fun masc_dir ->
          each_run masc_dir (fun k masc_dir ->
              ignore (claim ~masc_dir k);
              ignore (ok "settle" (settle ~masc_dir k (R.Failed L.Walk_error) [ "a"; "b" ]));
              let send recipient () =
                ignore (ok recipient (Rc.record_send ~masc_dir ~key:k ~recipient L.Send_accepted))
              in
              Eio.Fiber.both (send "a") (send "b");
              Alcotest.(check (list string)) "both accepted" [ "a=accepted"; "b=accepted" ]
                (statuses (read_receipt ~masc_dir k)))))

(* Two settles of one claim: one settles, the other finds it settled. *)
let test_settle_race () =
  in_eio (fun () ->
      with_masc_dir (fun masc_dir ->
          each_run masc_dir (fun k masc_dir ->
              ignore (claim ~masc_dir k);
              let results = ref [] in
              let attempt recipient () =
                let result = settle ~masc_dir k (R.Failed L.Walk_error) [ recipient ] in
                results := result :: !results
              in
              Eio.Fiber.both (attempt "a") (attempt "b");
              let settled = List.filter Result.is_ok !results in
              Alcotest.(check int) "one settle" 1 (List.length settled);
              List.iter
                (function
                  | Ok _ -> ()
                  | Error e -> Alcotest.(check string) "the other" "step_refused" (error_name e))
                !results)))

(* Two restarts of one receipt another process left Claimed: one takes the
   rerun, the other is refused. *)
let test_take_rerun_race () =
  in_eio (fun () ->
      with_masc_dir (fun masc_dir ->
          each_run masc_dir (fun k masc_dir ->
              ignore (claim ~masc_dir k);
              make_foreign ~masc_dir k;
              let names = ref [] in
              let take () =
                (* The restart yields; read [names] only after it. *)
                let name = restart_name (restart ~masc_dir k) in
                names := name :: !names
              in
              Eio.Fiber.both take take;
              Alcotest.(check (list string)) "one rerun" [ "already_taken"; "rerun" ]
                (List.sort String.compare !names))))

let cases =
  [ Alcotest.test_case "sends to two recipients at once are both kept" `Quick
      test_record_send_race
  ; Alcotest.test_case "two settles at once settle once" `Quick test_settle_race
  ; Alcotest.test_case "two takes of one rerun run it once" `Quick test_take_rerun_race
  ]
