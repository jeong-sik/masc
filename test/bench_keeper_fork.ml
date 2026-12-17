(** Compare one Keeper running the same private requests with different
    capacities. Wall time covers intake, SQLite, simulated model latency
    and the last committed parent queue entry. Verify the final journal
    acknowledgement separately. Reopen both stores
    afterwards to verify their identities in settlement order.
    No model, actor wake, parent turn, network or TTS.

    Arguments: jobs, simulated milliseconds, repetitions, spacing in ms
    (zero preloads a burst), and optionally "varied" for deterministic
    uneven service times. Each triplet rotates the slot order. The reader
    verifies replay after timing, outside the measured window. *)
open Keeper_fork_workload

let () =
  let positive n = if n <= 0 then invalid_arg "expected a positive number" else n in
  let jobs = if Array.length Sys.argv > 1 then positive (int_of_string Sys.argv.(1)) else 12 in
  let delay = if Array.length Sys.argv > 2 then positive (int_of_string Sys.argv.(2)) else 100 in
  let repeats = if Array.length Sys.argv > 3 then positive (int_of_string Sys.argv.(3)) else 1 in
  let spacing = if Array.length Sys.argv > 4 then int_of_string Sys.argv.(4) else 0 in
  if spacing < 0 then invalid_arg "expected nonnegative spacing";
  let varied = match Array.length Sys.argv with
    | 6 when Sys.argv.(5)="varied" -> true
    | n when n <= 5 -> false
    | _ -> invalid_arg "expected [jobs] [delay] [repeats] [spacing] [varied]" in
  print_header ();
  Eio_main.run (fun env ->
    for trial = 1 to repeats do
      let capacities = order trial in
      List.iter (fun dependencies ->
        List.iter (fun slots -> ignore (run env ~jobs ~delay:(float delay /. 1000.)
          ~spacing:(float spacing /. 1000.) ~varied ~trial ~slots dependencies))
          capacities) [Independent;Paired;Serial]
    done)
;;
