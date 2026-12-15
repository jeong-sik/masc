(** Compare one Keeper running the same private requests with different
    capacities. Wall time covers intake, SQLite, simulated model latency
    and durable receipt acknowledgement. No model, network or TTS. *)
module F = Keeper_fork
module S = Keeper_fork_store
module R = Keeper_fork_runner

type dependencies = Independent | Paired | Serial

let name = function Independent -> "independent" | Paired -> "pairs" | Serial -> "serial"
let keeper = "presenter"

let input dependencies n : F.input =
  let call = string_of_int n in
  let resource = match dependencies with
    | Independent -> None
    | Paired -> Some (string_of_int (n / 2))
    | Serial -> Some "programme" in
  { keeper; trace="lifetime"; parent="turn-1"; task=Some "episode"; basis=Some "episode-1"
  ; persona="radio presenter"; route="local"; subject="propose a discussion"; context=String.make 1024 'x'
  ; source=Thought {turn="turn-1";call;resource;channel=None}
  }
;;

let ok = function Ok value -> value | Error why -> failwith (S.describe why)

let run env ~jobs ~delay ~slots dependencies =
  let dir = Filename.temp_dir "bench-forks-" ".workspace" in
  Fun.protect ~finally:(fun () ->
    Sys.readdir dir |> Array.iter (fun f -> Unix.unlink (Filename.concat dir f));
    Unix.rmdir dir) (fun () ->
    let db = ok (S.open_store ~directory:dir) in
    let clock = Eio.Stdenv.clock env in
    let now () = Eio.Time.now clock in
    let active = ref [] and peak = ref 0 and reads = ref 0 and steps = ref [] in
    let delivered = Hashtbl.create jobs in
    let done_,finish = Eio.Promise.create () in
    let report why = ignore (Eio.Promise.try_resolve finish (Error why) : bool) in
    let prepare (r : S.row) =
      let key = F.resource r.input in
      if List.exists (F.same_resource key) !active then report "overlap on the same resource";
      active := key :: !active;
      peak := max !peak (List.length !active);
      if !peak > slots then report "slot overrun";
      Fun.protect ~finally:(fun () ->
        active := List.filter (fun k -> not (F.same_resource key k)) !active) (fun () ->
          Eio.Time.sleep clock delay;
          R.Proposal {text=r.id;runtime="latency fixture";input_tokens=None;output_tokens=None})
    in
    let deliver (row : S.row) ~receipt =
      if Hashtbl.mem delivered row.id then report "repeated delivery";
      Hashtbl.replace delivered row.id ();
      (match row.phase, row.settled with
       | Ready (Proposed answer),Some (seq,_) when String.equal answer.text row.id ->
         steps := seq :: !steps
       | _ -> report "different draft");
      if Hashtbl.length delivered = jobs then ignore (Eio.Promise.try_resolve finish (Ok ()) : bool);
      Ok receipt in
    let io : R.io = {run=(fun f -> incr reads; Eio_unix.run_in_systhread f)} in
    let hooks : R.hooks =
      {now;io;active_owner=(fun ~keeper:_ -> Some {trace="lifetime";current=(fun () -> true)});slots=(fun ~keeper:_ -> slots)
      ;capture=(fun _ -> failwith "unexpected station");panel=(fun ~owner:_ ~same_station:_ _ -> R.Prepared prepare);prepare=(fun ~owner:_ -> prepare);deliver;observe=(fun _ -> None)
      ;error=(fun ~keeper:_ -> report)} in
    let requests = List.init jobs (input dependencies) in
    let start = Mtime_clock.counter () in
    Eio.Time.with_timeout_exn clock (60. +. 2. *. float jobs *. delay) (fun () ->
      Eio.Switch.run (fun sw ->
        List.iter (fun req -> ignore (ok (S.submit db ~now:(now ()) req))) requests;
        ignore (R.start ~sw db hooks);
        (match Eio.Promise.await done_ with Ok () -> () | Error why -> failwith why);
        let rec flushed () =
          match ok (Eio_unix.run_in_systhread (fun () -> S.owners db)) with
          | [] -> ()
          | _ -> Eio.Fiber.yield (); flushed ()
        in flushed ()));
    let elapsed = Mtime.Span.to_float_ns (Mtime_clock.count start) /. 1e6 in
    if List.sort_uniq (fun a b -> Int64.compare b a) !steps <> !steps
       || List.length !steps <> jobs then failwith ("order or receipt mismatch, settlement sequence: " ^
        String.concat "," (List.rev_map Int64.to_string !steps));
    let rows = ok (S.history db ~keeper ~before:None ~limit:jobs) in
    let waits = List.map (fun (row:S.row) ->
      match row.joined,row.claims with
      | Some _,Some claims when claims.first >= row.created -> (claims.first -. row.created) *. 1000.
      | _ -> failwith "incomplete delivery") rows |> List.sort Float.compare in
    let p95 = List.nth waits ((jobs * 95 - 1) / 100) in
    Printf.printf "%s,%d,%d,%.0f,%.2f,%.2f,%d,%d,%d\n%!"
      (name dependencies) slots jobs (delay *. 1000.) elapsed p95 !peak !reads (List.length rows))
;;

let () =
  let positive n = if n <= 0 then invalid_arg "expected a positive number" else n in
  let jobs = if Array.length Sys.argv > 1 then positive (int_of_string Sys.argv.(1)) else 12 in
  let delay = if Array.length Sys.argv > 2 then positive (int_of_string Sys.argv.(2)) else 100 in
  let repeats = if Array.length Sys.argv > 3 then positive (int_of_string Sys.argv.(3)) else 1 in
  Printf.printf "dependencies,slots,requests,delay_ms,elapsed_ms,p95_wait_ms,peak,store_calls,joined\n%!";
  Eio_main.run (fun env ->
    for _ = 1 to repeats do
      List.iter (fun dependencies ->
        List.iter (fun slots -> run env ~jobs ~delay:(float delay /. 1000.) ~slots dependencies)
          [1;2;4]) [Independent;Paired;Serial]
    done)
;;
