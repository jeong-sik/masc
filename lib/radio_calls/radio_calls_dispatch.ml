module Database = Radio_store.Database
module Kinds = Radio_signals_laws
module Laws = Radio_calls_laws
module Line = Radio_calls_line
module Receipts = Radio_calls_receipts
module Return = Radio_calls_return
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

type t = {
  running : bool Atomic.t;
  returns : Return.t;
  receipts : Receipts.t;
  wake : (unit Eio.Promise.t * unit Eio.Promise.u) Atomic.t;
}

type 'a controls = {
  connected : unit -> bool;
  generation : unit -> int;
  early : unit -> bool;
  check : 'a;
  urgent : Database.t -> Signal.kept -> at:float -> (bool, string) result;
}

type station = Line.check controls

type flight = {
  item : Signal.kept;
  stop : unit Eio.Promise.t;
  cancel : unit Eio.Promise.u;
}

(* These are the installed sender's limits, independent of the number
   of channels and of the number of roles attached to a return line. *)
let capacity = 8
let page = 20
let interval = 0.15

let create () =
  { running = Atomic.make false; returns = Return.create (); receipts = Receipts.create ();
    wake = Atomic.make (Eio.Promise.create ()) }

let wake t =
  let _, resolve = Atomic.exchange t.wake (Eio.Promise.create ()) in
  Eio.Promise.resolve resolve ()

let controller_ready t ~generation =
  if Return.notify t.returns generation then wake t

let unconfirmed t db ~current = Receipts.count t.receipts db ~current

let allowed t station db =
  Return.may_send t.returns db ~generation:station.generation ~connected:station.connected

let guard work =
  match work () with
  | answer -> answer
  | exception ((Eio.Cancel.Cancelled _ | Out_of_memory | Stack_overflow | Sys.Break) as exn) -> raise exn
  | exception exn -> Error (Printexc.to_string exn)

let check t (station : Line.inspect controls) ~warn db item ~at =
  let leave = Ok { Line.action = Laws.Keep_waiting; publish = Fun.id } in
  let read = Database.reading db in
  let* ready = allowed t station read in
  if not ready then leave
  else
    let* due = Signals.eligible read item.Signal.id ~early:(station.early ()) ~now:at in
    if not due then leave
    else
      let* review = station.check db item ~at in
      let+ ready = allowed t station read in
      (* Failure to announce a change must not consume an already
         committed attempt without sending it. *)
      let publish () =
        match guard (fun () -> review.publish (); Ok ()) with
        | Ok () -> ()
        | Error _ -> warn "could not publish the committed radio call decision" in
      let action = if ready then review.action else Laws.Keep_waiting in
      { Line.action; publish }

(* One person can be both the next presenter and the current guest.
   Give a live, still valid request the line. Never cancel a preparation
   just because a stale or unroutable request is waiting behind it. *)
let preempt t db station ~now ~active flight =
  Database.transaction db (fun writer ->
    let read = Database.reading writer and at = now () in
    let* found = Signal.find read flight.item.id in
    match found with
    | Some current when active () && Kinds.waits current.signal &&
        current.signal.sg_attempts = flight.item.signal.sg_attempts &&
        Kinds.preparation current.signal.sg_call &&
        String.equal (Signal.line current) (Signal.line flight.item) ->
      let* urgent = Signals.urgent read ~line:(Signal.line current) ~now:at in
      let rec first = function
        | [] -> Ok false
        | (call : Signal.kept) :: rest ->
          let* due = Signals.eligible read call.id ~early:(station.early ()) ~now:at in
          let* ready = if due then station.urgent read call ~at else Ok false in
          let* current = allowed t station read in
          if not current || not (active ()) then Ok false
          else if ready then Signals.interrupt writer flight.item Preempted
          else first rest in
      first urgent
    | Some _ | None -> Ok false)

let yield_to_calls t db station ~now busy =
  let rec next = function
    | [] -> Ok ()
    | (line, flight) :: rest ->
      (* The snapshot can outlive a sender which was committing its
         failure when we asked for the lock. Check the actual flight. *)
      let active () = match Hashtbl.find_opt busy line with
        | Some running -> running == flight && not (Eio.Promise.is_resolved flight.stop)
        | None -> false in
      let preparing = Kinds.preparation flight.item.signal.sg_call in
      let* stop =
        if not preparing || not (active ()) then Ok false
        else preempt t db station ~now ~active flight in
      if stop then Eio.Promise.resolve flight.cancel ();
      next rest in
  next (Hashtbl.to_seq busy |> List.of_seq)

let send t ~sw ~clock ~now db line station busy ~warn item =
  let destination = Signal.line item in
  let stop, cancel = Eio.Promise.create () in
  let flight = { item; stop; cancel } in
  let run () =
    Line.inspected clock db line ~now ~connections:station.generation ~check:(check t station ~warn) ~stop item in
  Hashtbl.add busy destination flight;
  Eio.Fiber.fork ~sw (fun () ->
    (* The line stays occupied through transport cancellation and cleanup. *)
    let finished = Fun.protect ~finally:(fun () -> Hashtbl.remove busy destination)
        (fun () -> guard run) in
    match finished with
    | Error why ->
      warn why;
      if Eio.Promise.is_resolved stop then wake t
    | Ok Line.Not_now -> if Eio.Promise.is_resolved stop then wake t
    | Ok Line.Too_late -> wake t
    | Ok (Line.Called result) ->
      (* Receipt diagnostics can neither roll back a successful call
         nor cause another attempt. Count only a committed resolution. *)
      let observed () =
        Receipts.observe t.receipts db item.id ~settled:result.counts result.outcome in
      (match guard observed with
       | Ok () -> ()
       | Error _ -> warn "could not update the radio receipt watch");
      Option.iter warn result.trouble;
      wake t)

let dispatch t ~sw ~clock ~now db line station busy ~warn =
  let* () = yield_to_calls t db station ~now busy in
  let occupied = Hashtbl.to_seq_keys busy |> List.of_seq in
  let free = capacity - List.length occupied in
  if free <= 0 || not (station.connected ()) then Ok ()
  else
    let* due = Database.snapshot db (fun db ->
      Signals.due db ~busy:occupied ~early:(station.early ()) ~most:page ~now:(now ())) in
    let selected = Laws.batch Signal.line due occupied free in
    List.iter (send t ~sw ~clock ~now db line station busy ~warn) selected;
    Ok ()

let pump t ~sw ~clock ~now db line station busy ~warn =
  let* ready = Return.reconsider t.returns db ~generation:station.generation ~connected:station.connected ~now in
  if ready then dispatch t ~sw ~clock ~now db line station busy ~warn
  else Ok ()

let run_reviewed env t db line station ~warn =
  let clock = Eio.Stdenv.clock env and mono = Eio.Stdenv.mono_clock env in
  let now () = Eio.Time.now clock in
  let work () =
    let busy = Hashtbl.create capacity in
    Eio.Switch.run (fun pool ->
      Masc_http_client.with_scoped_pool ~sw:pool ~env (fun () ->
        Eio.Switch.run (fun sw ->
          let rec loop () =
            let signal = fst (Atomic.get t.wake) in
            if station.connected () then (
              match guard (fun () -> pump t ~sw ~clock ~now db line station busy ~warn) with
              | Ok () -> ()
              | Error why -> warn why);
            Eio.Fiber.first
              (fun () -> Eio.Promise.await signal)
              (fun () -> Eio.Time.Mono.sleep mono interval);
            loop () in
          loop ()))) in
  if Atomic.compare_and_set t.running false true then
    Fun.protect ~finally:(fun () -> Atomic.set t.running false) work
  else Error "this radio sender is already serving the station"

let run env t db line (station : station) ~warn =
  run_reviewed env t db line { station with check = Line.plain station.check } ~warn
