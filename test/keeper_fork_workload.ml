(** Shared timing boundaries for the simulated and loopback workloads. *)
module F = Keeper_fork
module S = Keeper_fork_store
module R = Keeper_fork_runner
module Join = Masc.Keeper_fork_join
module Queue = Keeper_event_queue_persistence
module State = Keeper_event_queue_state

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

let require = function Ok value -> value | Error why -> failwith why

let persist ~base_path row receipt =
  let stimulus = require (Join.stimulus row ~receipt) in
  let already_delivered () = failwith "fork delivery must use an exact receipt" in
  let claim () = Ok (None : unit option) in
  match require (Queue.enqueue_or_claim_once_result ~base_path ~keeper_name:keeper
           ~already_delivered ~claim ~after_commit:ignore stimulus) with
  | Either.Left Enqueued -> ()
  | Either.Left Already_present | Either.Right () -> failwith "unexpected existing admission"
;;

let verify_queue ~base_path db expected =
  let state = require (Queue.load_state_result ~base_path ~keeper_name:keeper) in
  let selected = State.intake_ordered_selections state in
  let arrivals = List.map (fun (e:State.pending_selection) -> e.arrival) selected in
  if List.sort_uniq Int64.compare arrivals <> arrivals then failwith "arrival order changed";
  let observed = List.map (fun (e:State.pending_selection) ->
    let c = Option.get (Keeper_event_queue.fork_completion e.source) in
    let row = Option.get (ok (S.get db ~keeper ~id:c.fk_id)) in
    ignore (require (Join.pocket row ~keeper ~trace:"lifetime" ~post_id:e.source.post_id
        ~basis:None c));
    fst (Option.get row.settled)) selected in
  if observed <> expected then failwith "parent admissions differ from settlement order"
;;

let quantile rank values =
  let sorted = List.sort Float.compare values in
  List.nth sorted ((List.length sorted * rank - 1) / 100)
;;

(* Integrate pending submissions until prepare starts. Starts precede intake at
   equal times. A zero-length interval contributes neither depth nor area. *)
let queue_stats intervals =
  let events = List.concat_map (fun (start, finish) ->
    if start > finish then failwith "clock reversed";
    if start = finish then [] else [start, 1; finish, -1]) intervals
    |> List.sort (fun (a,x) (b,y) ->
      match Float.compare a b with 0 -> Int.compare x y | d -> d) in
  let rec scan last depth peak total = function
    | [] -> if depth <> 0 then failwith "unbalanced queue" else peak, total
    | (time, step) :: rest ->
      let next = depth + step in
      if next < 0 then failwith "negative queue";
      scan time next (max peak next) (total +. float depth *. (time -. last)) rest in
  scan 0. 0 0 0. events
;;

type model =
  { source : [ `Loopback | `Fixture ]
  ; question : int -> F.input -> F.input
  ; compute : base_path:string -> S.row -> (F.draft, R.failure) result
  ; correct : (S.row -> F.draft -> bool) option
  }

type reply = Answer of F.draft | Failed of string

type delivery =
  { request_id : string; source : F.source; ticket : int64; receipt : string; reply : reply }

type result_counts =
  { joined : int
  ; elapsed_ms : float
  ; peak_active : int
  ; answered : int
  ; correct : int
  ; wrong : int
  ; failed : int
  ; input_tokens : int
  ; output_tokens : int
  ; missing_usage : int
  }

let run_deadline_s ~jobs ~delay ~spacing ~uses_model =
  60. +. float jobs *. (spacing +. if uses_model then 120. else 2. *. delay)
;;

let run ?(emit=print_endline) ?(observe_delivery=ignore) ?model ?deadline_s env
    ~jobs ~delay ~spacing ~varied ~trial dependencies =
  (* A caller's remaining budget includes the next workspace setup. *)
  let started = Mtime_clock.counter () in
  let dir = Filename.temp_dir "bench-forks-" ".workspace" in
  Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Fs_compat.remove_tree dir)) (fun () ->
    let directory = Filename.concat dir ".masc" in
    Unix.mkdir directory 0o700;
    let db = ok (S.open_store ~directory) in
    let clock = Eio.Stdenv.clock env in
    let wall = Eio.Time.now clock and timer = Mtime_clock.counter () in
    let elapsed () = Mtime.Span.to_float_ns (Mtime_clock.count timer) /. 1e9 in
    let now () = wall +. elapsed () in
    let correct = ref 0 and wrong = ref 0 and errors = ref 0 and prompt = ref 0 and output = ref 0 in
    let unreported = ref 0 in
    let service_starts = Hashtbl.create jobs in
    let next_for_key = Hashtbl.create jobs and durations = Hashtbl.create jobs in
    let active = ref [] and peak = ref 0 and reads = ref 0 and steps = ref [] in
    let done_,finish = Eio.Promise.create () in
    let delivered = Hashtbl.create jobs in
    let complete = ref None in
    let changed ~keeper:_ =
      if Hashtbl.length delivered = jobs then
        ignore (Eio.Promise.try_resolve finish (Ok ()) : bool)
    in
    let report why = ignore (Eio.Promise.try_resolve finish (Error why) : bool) in
    let prepare (r : S.row) =
      let started = now () in
      let key = F.resource r.input in
      if List.exists (F.same_resource key) !active then report "overlap on the same resource";
      if Hashtbl.mem service_starts r.id then report "same request ran twice";
      Hashtbl.replace service_starts r.id started;
      (match r.input.source with
       | Thought {resource=Some ordered; _} ->
         if Option.exists (fun ticket -> ticket >= r.ticket) (Hashtbl.find_opt next_for_key ordered)
         then report "resource ran out of order";
         Hashtbl.replace next_for_key ordered r.ticket
       | Thought {resource=None; _} -> ()
       | Dialogue _ | Panel _ | Panel_delivery _ -> failwith "unexpected external request");
      active := key :: !active;
      peak := max !peak (List.length !active);
      Fun.protect ~finally:(fun () ->
        (* The runner also settles raised exceptions as failures. *)
        Hashtbl.replace durations r.id ((now () -. started) *. 1000.);
        active := List.filter (fun k -> not (F.same_resource key k)) !active) (fun () ->
          let duration =
            if not varied then delay else
              match Int64.to_int (Int64.rem r.ticket 3L) with
              | 1 -> delay *. 2.
              | _ -> delay /. 2. in
          match model with
            | None ->
              Eio.Time.sleep clock duration;
              R.Proposal {text=r.id;runtime="latency fixture";input_tokens=None;output_tokens=None}
            | Some m ->
              match m.compute ~base_path:dir r with
              | Ok draft -> R.Proposal draft
              | Error reason -> R.Failed reason)
    in
    let deliver (row : S.row) ~receipt =
      if Hashtbl.mem delivered row.id then report "repeated delivery";
      persist ~base_path:dir row receipt;
      let queued = now () in
      Hashtbl.replace delivered row.id queued;
      if Hashtbl.length delivered = jobs then complete := Some (queued, Sys.time (), !reads);
      let observe reply =
        observe_delivery {request_id=row.id;source=row.input.source;ticket=row.ticket;receipt;reply} in
      (match row.phase, row.settled with
       | Ready (Proposed answer),Some (seq,_) ->
         (match model with
          | None -> if answer.text=row.id then incr correct else report "different draft"
          | Some m ->
            Option.iter (fun check -> if check row answer then incr correct else incr wrong) m.correct;
            Option.iter (fun n -> prompt := !prompt + n) answer.input_tokens;
            Option.iter (fun n -> output := !output + n) answer.output_tokens;
            if Option.is_none answer.input_tokens || Option.is_none answer.output_tokens
            then incr unreported);
         steps := seq :: !steps;
         observe (Answer answer)
       | Ready (Failed why),Some (seq,_) when Option.is_some model ->
         incr errors;
         incr unreported;
         steps := seq :: !steps;
         observe (Failed why)
       | _ -> report "unexpected terminal state");
      Ok receipt in
    let io : R.io = {run=(fun f -> incr reads; Eio_unix.run_in_systhread f)} in
    let hooks : R.hooks =
      {now;io;active_owner=(fun ~keeper:_ -> Some {trace="lifetime";uid=None;current=(fun () -> true)})
      ;capture=(fun _ -> failwith "unexpected station");panel=(fun ~owner:_ ~same_station:_ _ -> R.Prepared prepare);prepare=(fun ~owner:_ -> prepare);deliver;observe=(fun _ -> None)
      ;error=(fun ~keeper:_ -> report)} in
    let requests = List.init jobs (fun i ->
      let original = input dependencies i in
      match model with None -> original | Some m -> m.question i original) in
    let start = elapsed () in
    let cpu = Sys.time () in
    let timeout = match deadline_s with
      | None -> run_deadline_s ~jobs ~delay ~spacing ~uses_model:(Option.is_some model)
      | Some budget -> budget -. Mtime.Span.to_float_ns (Mtime_clock.count started) /. 1e9 in
    if timeout <= 0. then raise Eio.Time.Timeout;
    Eio.Time.with_timeout_exn clock timeout (fun () ->
      Eio.Switch.run (fun sw ->
        (if spacing = 0. then (
           List.iter (fun req -> ignore (ok (S.submit db ~now:(now ()) req))) requests;
           ignore (R.start ~changed ~sw db hooks))
         else (
           let runner = R.start ~changed ~sw db hooks in
           List.iteri (fun i req ->
             let remaining = start +. float i *. spacing -. elapsed () in
             if remaining > 0. then Eio.Time.sleep clock remaining;
             ignore (ok (R.submit runner req))) requests));
        match Eio.Promise.await done_ with Ok () -> () | Error why -> failwith why));
    let end_time, end_cpu, io_count = Option.get !complete in
    let cpu_ms = (end_cpu -. cpu) *. 1000. in
    let elapsed = (end_time -. (wall +. start)) *. 1000. in
    if ok (S.owners db) <> [] then failwith "last delivery has not settled";
    if List.sort_uniq (fun a b -> Int64.compare b a) !steps <> !steps
       || List.length !steps <> jobs then failwith ("order or receipt mismatch, settlement sequence: " ^
        String.concat "," (List.rev_map Int64.to_string !steps));
    let db = ok (S.open_store ~directory) in
    verify_queue ~base_path:dir db (List.rev !steps);
    let rows = ok (S.history db ~keeper ~before:None ~limit:jobs) in
    if List.length rows <> jobs || Hashtbl.length service_starts <> jobs
    then failwith "not all unique requests reached the worker";
    let by_ticket = List.sort (fun (a:S.row) b -> Int64.compare a.ticket b.S.ticket) rows in
    let waits = ref [] and service = ref [] and latency = ref [] and lag = ref [] in
    let end_to_end = ref [] and claimed = ref [] in
    let overtaken = ref 0 and lowest = ref Int64.max_int in
    List.iteri (fun index (row:S.row) ->
      match row.joined,row.claims,row.settled with
      | Some _,Some {count=1;first;_},Some (sequence,_) ->
        if sequence > !lowest then incr overtaken;
        lowest := Int64.min sequence !lowest;
        let planned = wall +. start +. float (jobs - index - 1) *. spacing in
        let queued = Hashtbl.find delivered row.id in
        waits := (row.created, Hashtbl.find service_starts row.id) :: !waits;
        claimed := (first -. row.created) *. 1000. :: !claimed;
        service := Hashtbl.find durations row.id :: !service;
        latency := (queued -. row.created) *. 1000. :: !latency;
        end_to_end := (queued -. planned) *. 1000. :: !end_to_end;
        lag := (row.created -. planned) *. 1000. :: !lag
      | _ -> failwith "incomplete delivery or repeated claim") (List.rev by_ticket);
    let depth, area = queue_stats !waits in
    let waits = List.map (fun (created,claimed) -> (claimed -. created) *. 1000.) !waits in
    let p50 = quantile 50 and p95 = quantile 95 in
    List.iter (fun request ->
      match ok (S.submit db ~now:(now ()) request) with
      | Existing row when Option.is_some row.joined && row.id = F.id request -> ()
      | Existing _ | Created _ -> failwith "replay lost the committed receipt") requests;
    if ok (S.owners db) <> [] then failwith "replay queued another job";
    let answered = jobs - !errors in
    let result = {joined=List.length rows;elapsed_ms=elapsed;peak_active= !peak;
                  answered;correct= !correct;wrong= !wrong;
                  failed= !errors;input_tokens= !prompt;output_tokens= !output;missing_usage= !unreported} in
    let rate n = float n *. 1000. /. elapsed in
    let workload = match model with
      | Some {source=`Loopback;_} -> "loopback"
      | Some {source=`Fixture;_} | None -> "fixture" in
    emit (Printf.sprintf "%s,%d,%.0f,%.2f,%.2f,%d,%d,%d,%d,%.0f,%b,%.2f,%d,%.2f,%.3f,%.3f,%.2f,%.2f,%.2f,%.2f,%d,%d,%.2f,%.2f,%.2f,%d,%d,%d,%d,%d,%d,%d,%.3f,%.3f,%s"
      (name dependencies) jobs (delay *. 1000.) elapsed (p95 waits) !peak io_count
      (List.length rows) trial (spacing *. 1000.) varied (p50 waits) depth (area *. 1000.)
      (area *. 1000. /. elapsed) (rate jobs)
      (p95 !service) (p50 !latency) (p95 !latency) (p95 !lag)
      !overtaken jobs cpu_ms (p95 !end_to_end) (p95 !claimed)
      !correct !errors !prompt !output !unreported answered result.wrong (rate answered) (rate !correct) workload);
    result)
;;

let print_header () =
  Printf.printf "dependencies,requests,delay_ms,elapsed_ms,p95_wait_ms,peak,runner_io_calls,joined,trial,spacing_ms,varied,p50_wait_ms,peak_queue,queue_ms,mean_queue,jobs_s,p95_service_ms,p50_parent_ms,p95_parent_ms,p95_submit_lag_ms,overtaken,replays,cpu_ms,p95_scheduled_to_parent_ms,p95_claim_call_ms,correct,model_failures,input_tokens,output_tokens,missing_usage,answered,wrong,answered_s,correct_s,workload\n%!"
;;

type comparison_mode = Single_request | Serial_forks | Independent_forks

let mode_name = function
  | Single_request -> "single-request"
  | Serial_forks -> "serial-forks"
  | Independent_forks -> "independent-forks"
;;

let all_requests_correct ~requests result =
  result.joined = requests && result.correct = requests
;;

let matches_codes ~expected text =
  let lines = String.split_on_char '\n' (String.trim text) in
  List.equal String.equal expected (List.map String.trim lines)
;;

(* Cycle through all orders to place each configuration in each position
   equally often at the same endpoint. *)
let comparison_orders =
  [| [ Single_request; Serial_forks; Independent_forks ]
   ; [ Serial_forks; Independent_forks; Single_request ]
   ; [ Independent_forks; Single_request; Serial_forks ]
   ; [ Independent_forks; Serial_forks; Single_request ]
   ; [ Serial_forks; Single_request; Independent_forks ]
   ; [ Single_request; Independent_forks; Serial_forks ]
   |]
;;

let comparison_order ~trial =
  comparison_orders.((trial - 1) mod Array.length comparison_orders)
;;

type comparison_outcome = Measured of result_counts | Deadline_expired

let compare_trial ~record ~model_for env ~sources ~trial =
  let delay = 0. and spacing = 0. in
  let deadline_s = run_deadline_s ~jobs:sources ~delay ~spacing ~uses_model:true in
  let run_mode position mode =
    let jobs, dependencies =
      match mode with
      | Single_request -> 1, Independent
      | Serial_forks -> sources, Serial
      | Independent_forks -> sources, Independent
    in
    let outcome =
      match run ~emit:ignore ~model:(model_for mode) ~deadline_s env ~jobs ~delay ~spacing
              ~varied:false ~trial dependencies with
      | result -> Measured result
      | exception Eio.Time.Timeout -> Deadline_expired
    in
    record ~position:(position + 1) ~mode ~requests:jobs outcome
  in
  List.iteri run_mode (comparison_order ~trial)
;;
