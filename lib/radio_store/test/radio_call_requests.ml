(* The part of radio-store-driver that addons/tests/test_radio_calls_in_ocaml.py
   asks. A server of the test stands in for MASC. *)

module Laws = Radio_calls_laws
module Line = Radio_calls.Line
module Dispatch = Radio_calls.Dispatch
module Database = Radio_store.Database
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

(* The answer cancels the shift alarm before the receipt is stored.
   Commit preemption in that gap. In the old nested race the outer stop
   waiter could still run at the yield. The single race cancels it with
   the alarm, so the assertion here is about the durable receipt.
   Only the shift deadline is controlled. Other waits use the real clock. *)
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

let with_signal db id run =
  let* known = Signal.find db id in
  let* kept = Option.to_result known ~none:"no such signal" in
  Eio_main.run (fun env -> Eio.Switch.run (fun sw -> run env sw kept))

let with_call db id send =
  with_signal db id (fun env sw kept ->
    Masc_http_client.with_scoped_pool ~sw ~env (fun () -> send (Eio.Stdenv.clock env) kept))

(* For a buffered POST, the pool consults its clock to acquire the
   connection, then to return it after publishing the decoded response.
   The peer marks the request between those two operations. Only the
   delivery runs with [on_return] bound, not the pool's idle timer. *)
let pool_for_return (env : Eio_unix.Stdenv.base) ~replying ~on_return : Eio_unix.Stdenv.base =
  let module Clock = struct
    type time = float
    type t = unit
    let sleep_until () at = Eio.Time.sleep_until env#clock at
    let now () =
      (match Eio.Fiber.get on_return with
       | Some interrupt when Sys.file_exists replying -> interrupt ()
       | Some _ | None -> ());
      Eio.Time.now env#clock
  end in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T ((), Eio.Time.Pi.clock (module Clock)) in
  object
    method clock = clock
    method mono_clock = env#mono_clock
    method net = env#net
    method stdin = env#stdin
    method stdout = env#stdout
    method stderr = env#stderr
    method domain_mgr = env#domain_mgr
    method process_mgr = env#process_mgr
    method fs = env#fs
    method cwd = env#cwd
    method secure_random = env#secure_random
    method debug = env#debug
    method backend_id = env#backend_id
  end

let cancel_on_return db line id ~now ~replying ~caller =
  let exception Caller_stopped in
  with_signal db id (fun env sw kept ->
    let on_return = Eio.Fiber.create_key () in
    let pool_env = pool_for_return env ~replying ~on_return in
    let stop, preempt = Eio.Promise.create () in
    let committed = ref (Ok false) and cancelled = ref false and returned = ref false in
    Masc_http_client.with_scoped_pool ~sw ~env:pool_env (fun () ->
      let result =
        try Eio.Cancel.sub (fun parent ->
          let interrupt () =
            try
              if caller then Eio.Cancel.cancel parent Caller_stopped
              else begin
                committed := Database.transaction db (fun writer -> Signals.interrupt writer kept Preempted);
                Eio.Promise.resolve preempt ()
              end;
              (* The HTTP call cannot return an Answer. The stop arm must
                 cancel it, or the caller must cancel the whole race. *)
              Eio.Fiber.await_cancel ()
            with Eio.Cancel.Cancelled _ as exn -> cancelled := true; raise exn in
          (* Keep the outer timeout asleep. Only the selected interruption
             can win, even if the real peer takes time to answer. *)
          Eio.Fiber.with_binding on_return interrupt (fun () ->
            let response = Line.deliver (Eio_mock.Clock.make ()) db line ~now:(fun () -> now)
                ~connections:(fun () -> 0) ~stop kept in
            returned := true;
            Result.map ended response))
        with Eio.Cancel.Cancelled Caller_stopped -> Ok (`String "caller cancelled") in
      let* interrupted = !committed in
      if not !cancelled then Error "the HTTP request was not cancelled while returning its client"
      else if caller && !returned then Error "delivery swallowed its caller's cancellation"
      else if not caller && not interrupted then Error "the stop did not interrupt a claimed preparation"
      else result))

(* [back]: MASC connects again during the call. *)
let deliver ?preempt_at db line id ~now ~back =
  let connected = ref 0 in
  let connections () =
    if back then incr connected;
    !connected in
  with_call db id (fun clock kept ->
    let send ?stop clock = Line.deliver clock db line ~now:(fun () -> now) ~connections ?stop kept in
    match preempt_at with
    | None -> send clock
    | Some deadline -> preempt_on_answer db kept clock ~at:now ~deadline (fun clock stop -> send ~stop clock))

type reservation = Postpone | Bad_letter | Failed_commit

(* The insert succeeds. Only COMMIT discovers the missing track, after
   inspection has returned a decision and its publication. *)
let defer_failure writer =
  let* _ = Database.change writer "PRAGMA defer_foreign_keys = ON" [] in
  let+ _ = Database.change writer
      "INSERT INTO segments(id, kind, status, track_id, duration, created_at) \
       VALUES ('uncommitted', 'track', 'queued', 'absent', 1, 1)" [] in
  ()

let reservation db line id ~state ~now ~until scenario =
  let* reader = Database.open_ ~state in
  Fun.protect ~finally:(fun () -> Database.close reader) (fun () ->
    let decisions = ref 0 and published = ref [] in
    let check writer (signal : Signal.kept) ~at =
      let* () = match scenario with
        | Failed_commit -> defer_failure writer
        | Postpone | Bad_letter -> Ok () in
      let action, until = match scenario with
        (* Change the stored time but leave it due. The invalid installation
           below makes the event name fail while writing the letter. *)
        | Bad_letter -> Laws.Send, at
        | Postpone | Failed_commit -> Laws.Keep_waiting, until in
      let+ () = Signals.put_off writer signal.id ~until in
      incr decisions;
      let publish () =
        (* The writer itself could read an uncommitted time. *)
        published := Signal.find reader signal.id :: !published in
      { Line.action; publish } in
    let line = match scenario with
      | Bad_letter -> { line with Line.installation = "\xff" }
      | Postpone | Failed_commit -> line in
    let result = with_call db id (fun clock kept ->
      let stop, _ = Eio.Promise.create () in
      Line.inspected clock db line ~now:(fun () -> now) ~connections:(fun () -> 0) ~check ~stop kept) in
    let+ times = Masc_result_list.map (fun read ->
      let* found = read in
      let+ (signal : Signal.kept) = Option.to_result found ~none:"published a missing signal" in
      `Float signal.next_attempt_at) (List.rev !published) in
    let reply = match result with Ok value -> "ended", ended value | Error why -> "error", `String why in
    `Assoc [ "decisions", `Int !decisions; "published", `List times; reply ])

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
let serve_until_settled db prepare =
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
    let* run = prepare env (Dispatch.create ()) connected ~warn in
    let serve () = Ok (Eio.Fiber.first run (fun () -> Eio.Promise.await finished)) in
    match Eio.Time.with_timeout (Eio.Stdenv.clock env) 4.0 serve with
    | Error `Timeout -> Error "the radio sender did not settle the pending calls"
    | Ok result -> result)

let dispatch db line make_station =
  serve_until_settled db (fun env sender connected ~warn ->
    let+ make = make_station db in
    let station = make connected in
    fun () -> Dispatch.run env sender db line station ~warn)

(* Replace a pending call on the very same line. The replacement's own
   publication fails after reservation. Its receipt must still arrive. *)
let reassign db line original coalesce =
  let published = ref [] and warnings = ref 0 in
  let+ () = serve_until_settled db (fun env sender connected ~warn:_ ->
    let check writer (kept : Signal.kept) ~at =
      let first = String.equal kept.id original in
      let+ action =
        if not first then Ok Laws.Send
        else
          let+ _ = Signals.post writer ~binding:kept.binding kept.signal.sg_call.cl_kind kept.payload
              ~key:"replacement" ~coalesce ~returns:(fun _ -> kept.back) ~at () in
          Laws.Keep_waiting in
      let publish () =
        published := `String kept.id :: !published;
        if first then Dispatch.wake sender else failwith "publication unavailable" in
      { Line.action; publish } in
    let station = { (normally connected) with Dispatch.check } in
    Ok (fun () -> Dispatch.run_reviewed env sender db line station ~warn:(fun _ -> incr warnings))) in
  `Assoc [ "published", `List (List.rev !published); "warnings", `Int !warnings ]

let act db = function
  | `List [ `String "controller return"; `String workspace; `Int port; `String live; `String probe; `Float until ] ->
    Radio_return_case.exercise db { Line.workspace; port; installation = "radio" } ~live ~probe ~until
  | `List [ `String "inspect reservation"; `String state; `String workspace; `Int port; `String id;
            `Float now; `Float until; `String scenario ] ->
    let* scenario = match scenario with
      | "postpone" -> Ok Postpone
      | "bad letter" -> Ok Bad_letter
      | "failed commit" -> Ok Failed_commit
      | _ -> Error "unknown reservation case" in
    reservation db { Line.workspace; port; installation = "radio" } id ~state ~now ~until scenario
  | `List [ `String "reassign"; `String workspace; `Int port; `String original; `String coalesce ] ->
    reassign db { Line.workspace; port; installation = "radio" } original coalesce
  | `List [ `String "preempt on answer"; `String workspace; `Int port; `String id; `Float now; `Int start ] ->
    Result.map ended
      (deliver ~preempt_at:(float_of_int start) db { Line.workspace; port; installation = "radio" } id ~now ~back:false)
  | `List [ `String "cancel on return"; `String workspace; `Int port; `String id; `Float now;
            `String replying; `Bool caller ] ->
    cancel_on_return db { Line.workspace; port; installation = "radio" } id ~now ~replying ~caller
  | `List [ `String "dispatch"; `String workspace; `Int port ] ->
    Result.map (fun () -> `Null) (dispatch db { Line.workspace; port; installation = "radio" } (fun _ -> Ok normally))
  | `List [ `String "refuse interrupted receipt"; `String workspace; `Int port ] ->
    Result.map (fun () -> `Null) (dispatch db { Line.workspace; port; installation = "radio" } refuse_receipt)
  | `List [ `String "make a call"; `String workspace; `Int port; `String id; `Float now; `Bool back ] ->
    Result.map ended (deliver db { Line.workspace; port; installation = "radio" } id ~now ~back)
  | request -> Radio_sound_requests.act db request
