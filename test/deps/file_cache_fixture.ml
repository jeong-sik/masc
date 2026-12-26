module Version = File_version_cache.Strict

let timeout_ns = 5e9
let tick_s = 0.001

let await_settled paths =
  let inspect path =
    match Version.stat_regular path with
    | Some version -> path, version
    | None -> Alcotest.failf "Expected a readable regular file at %s" path
  in
  let versions = List.map inspect paths in
  let started = Mtime_clock.counter () in
  (* File times follow the wall clock. Bound the wait with a monotonic
     clock so a clock adjustment cannot hang the test. *)
  let rec wait () =
    let now = Unix.gettimeofday () in
    match List.find_opt (fun (_, version) -> not (Version.settled ~now version)) versions with
    | None -> ()
    | Some (path, _) ->
        if Mtime.Span.to_float_ns (Mtime_clock.count started) >= timeout_ns then
          Alcotest.failf "File %s is still too recent for the cache at %.6f" path now;
        Unix.sleepf tick_s;
        wait ()
  in
  wait ()
;;
