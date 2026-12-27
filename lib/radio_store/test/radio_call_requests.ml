(* The part of radio-store-driver that addons/tests/test_radio_calls_in_ocaml.py
   asks. A server of the test stands in for MASC. *)

module Laws = Radio_calls_laws
module Line = Radio_calls.Line
module Dispatch = Radio_calls.Dispatch
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

let outcome = function
  | Laws.O_arrived -> "arrived"
  | Laws.O_taken_for_another -> "taken for another"
  | Laws.O_refused -> "refused"
  | Laws.O_unknown -> "unknown"
  | Laws.O_never_left -> "never left"

let ended ended =
  let word, counts, trouble = match ended with
    | Line.Not_now -> "not now", false, None
    | Line.Too_late -> "too late", false, None
    | Line.Called { outcome = said; counts; trouble } -> outcome said, counts, trouble in
  `List [ `String word; `Bool counts; Radio_shift_requests.or_null (fun trouble -> `String trouble) trouble ]

(* The response has returned when it cancels the shift alarm. Commit a
   preemption during that alarm's cleanup, before the race can return.
   Yield behind the stop waiter we just woke, without sleeping or polling.
   Only the shift deadline is controlled here. Other waits use the real clock. *)
let preempt_on_answer db kept clock ~at ~deadline send =
  let stop, cancel = Eio.Promise.create () in
  let interrupted = ref (Ok false) in
  let preempt () =
    Eio.Cancel.protect (fun () ->
      interrupted := Radio_store.Database.transaction db (fun writer ->
        Signals.interrupt writer kept Preempted);
      Eio.Promise.resolve cancel ();
      Eio.Fiber.yield ()) in
  let module Alarm = struct
    type t = unit
    type time = float
    let now () = at
    let sleep_until () instant =
      if Float.equal instant deadline then Fun.protect ~finally:preempt Eio.Fiber.await_cancel
      else Eio.Time.sleep clock (instant -. at)
  end in
  let result = send (Eio.Resource.T ((), Eio.Time.Pi.clock (module Alarm))) stop in
  let* committed = !interrupted in
  if committed then result else Error "the preparation was not interrupted before settlement"

(* [back]: MASC connects again during the call. *)
let deliver ?preempt_at db line id ~now ~back =
  let connected = ref 0 in
  let connections () =
    if back then incr connected;
    !connected in
  let* known = Radio_store.Signal.find db id in
  let* kept = Option.to_result known ~none:"no such signal" in
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        let clock = Eio.Stdenv.clock env in
        let send ?stop clock = Line.deliver clock db line ~now:(fun () -> now) ~connections ?stop kept in
        match preempt_at with
        | None -> send clock
        | Some deadline -> preempt_on_answer db kept clock ~at:now ~deadline (fun clock stop -> send ~stop clock))))

(* Hold the preempting writer until the preparation has an HTTP answer.
   The second generation read is between receipt and its transaction.
   Abort only the receipt write that follows the committed preemption. *)
let refuse_receipt db =
  let held, locked = Eio.Promise.create () and reply, arrived = Eio.Promise.create () in
  let started = ref false in
  let generation () =
    if not !started then started := true
    else if not (Eio.Promise.is_resolved reply) then (
      Eio.Promise.await held;
      Eio.Promise.resolve arrived ());
    0 in
  let urgent _ _ ~at:_ =
    Eio.Promise.resolve locked ();
    Eio.Promise.await reply;
    Ok true in
  let check writer (kept : Signal.kept) ~at =
    if not (Signal.Laws.preparation kept.signal.sg_call) then Ok Laws.Send
    else
      let+ _ = Signals.post writer ~binding:kept.binding Signal.Laws.Shift_start kept.payload
          ~key:"interrupt" ~returns:(fun _ -> kept.back) ~at () in
      Laws.Send in
  let+ _ = Radio_store.Database.transaction db (fun writer ->
    Radio_store.Database.change writer
      {|CREATE TEMP TRIGGER refuse_receipt BEFORE UPDATE OF receipt_id ON signals
        WHEN OLD.terminal_error = 'preparation_unconfirmed' AND NEW.receipt_id IS NOT NULL
        BEGIN SELECT RAISE(ABORT, 'interrupted receipt refused'); END|} []) in
  fun connected -> { Dispatch.connected; generation; early = (fun () -> false); check; urgent }

let normally connected =
  { Dispatch.connected; generation = (fun () -> 0); early = (fun () -> false);
    check = (fun _ _ ~at:_ -> Ok Laws.Send); urgent = (fun _ _ ~at:_ -> Ok true) }

(* Let the real sender own the line until all posted calls have settled. *)
let dispatch db line make_station =
  Eio_main.run (fun env ->
    let finished, finish = Eio.Promise.create () in
    let end_with result =
      if not (Eio.Promise.is_resolved finished) then Eio.Promise.resolve finish result in
    let warn why = end_with (Error why) in
    let connected () =
      match Radio_store.Signals.how_many_wait db with
      | Error why -> warn why; false
      | Ok 0 -> end_with (Ok ()); false
      | Ok _ -> true in
    let* make = make_station db in
    let station = make connected in
    let run () = Dispatch.run env (Dispatch.create ()) db line station ~warn in
    let serve () = Ok (Eio.Fiber.first run (fun () -> Eio.Promise.await finished)) in
    match Eio.Time.with_timeout (Eio.Stdenv.clock env) 4.0 serve with
    | Error `Timeout -> Error "the urgent call did not take the line before the first request timed out"
    | Ok result -> result)

let act db = function
  | `List [ `String "preempt on answer"; `String workspace; `Int port; `String id; `Float now; `Int start ] ->
    Result.map ended
      (deliver ~preempt_at:(float_of_int start) db { Line.workspace; port; installation = "radio" } id ~now ~back:false)
  | `List [ `String "dispatch"; `String workspace; `Int port ] ->
    Result.map (fun () -> `Null) (dispatch db { Line.workspace; port; installation = "radio" } (fun _ -> Ok normally))
  | `List [ `String "refuse interrupted receipt"; `String workspace; `Int port ] ->
    Result.map (fun () -> `Null) (dispatch db { Line.workspace; port; installation = "radio" } refuse_receipt)
  | `List [ `String "make a call"; `String workspace; `Int port; `String id; `Float now; `Bool back ] ->
    Result.map ended (deliver db { Line.workspace; port; installation = "radio" } id ~now ~back)
  | request -> Radio_sound_requests.act db request
