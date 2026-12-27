(* Exercise a single sender across a rehearsal, an aborted write, and two
   connections. End each step at a commit, a receipt or a reported error. *)
module Database = Radio_store.Database
module Dispatch = Radio_calls.Dispatch
module Laws = Radio_calls_laws
module Line = Radio_calls.Line
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

open Result.Syntax

type step = Postpone of string | Deliver of string

let find db id =
  let* row = Signal.find db id in
  Option.to_result row ~none:"the station lost a call"

let run env db line sender ~generation ~until step =
  let finished, resolve = Eio.Promise.create () in
  let finish result =
    if not (Eio.Promise.is_resolved finished) then Eio.Promise.resolve resolve result in
  let warn why = finish (Error why) in
  let connected () =
    match step with
    | Postpone _ -> not (Eio.Promise.is_resolved finished)
    | Deliver id ->
      match find db id with
      | Error why -> warn why; false
      | Ok { receipt = Some _; _ } -> finish (Ok ()); false
      | Ok { receipt = None; _ } -> true in
  let check writer (item : Signal.kept) ~at:_ =
    match step with
    | Deliver id when String.equal id item.id -> Ok { Line.action = Laws.Send; publish = Fun.id }
    | Postpone id when String.equal id item.id ->
      let+ () = Signals.put_off writer id ~until in
      { Line.action = Laws.Keep_waiting; publish = (fun () -> finish (Ok ())) }
    | Deliver _ | Postpone _ -> Error ("unexpected call on this connection: " ^ item.id) in
  let station =
    { Dispatch.connected; generation = (fun () -> generation); check;
      early = (fun () -> false); urgent = (fun _ _ ~at:_ -> Ok false) } in
  let serve () = Dispatch.run_reviewed env sender db line station ~warn in
  let race () = Ok (Eio.Fiber.first serve (fun () -> Eio.Promise.await finished)) in
  match Eio.Time.with_timeout (Eio.Stdenv.clock env) 4.0 race with
  | Error `Timeout -> Error "no decision from the reconnected sender"
  | Ok result -> result

let exercise db line ~live ~probe ~until =
  Eio_main.run (fun env ->
    let sender = Dispatch.create () in
    let send = run env db line sender ~until in
    let next () = let+ row = find db live in row.next_attempt_at in
    let change writer sql = Result.map ignore (Database.change writer sql []) in
    let mode writer value = Database.set_meta writer "mode" (Radio_store.Mode.to_string value) in
    let* () = Database.transaction db (fun writer -> mode writer Rehearsal) in
    Dispatch.controller_ready sender ~generation:2;
    (* A script change can be considered in rehearsal. A live call must wait. *)
    let* () = send ~generation:2 (Postpone probe) in
    let* rehearsing = next () in
    let* () = Database.transaction db (fun writer ->
      let* () = mode writer Live in
      change writer
        {|CREATE TEMP TRIGGER keep_delay BEFORE UPDATE OF next_attempt_at ON signals
          WHEN NEW.next_attempt_at < OLD.next_attempt_at
          BEGIN SELECT RAISE(ABORT, 'cannot advance this call'); END|}) in
    let* refused = match send ~generation:2 (Postpone live) with
      | Error why -> Ok why
      | Ok () -> Error "the retry was selected despite the failed write" in
    let* rolled_back = next () in
    let* () = Database.transaction db (fun writer -> change writer "DROP TRIGGER keep_delay") in
    (* No new notification. The uncommitted return must still be pending. *)
    let* () = send ~generation:2 (Postpone live) in
    let* () = Database.transaction db (fun writer -> Signals.put_off writer probe ~until:0.) in
    Dispatch.controller_ready sender ~generation:2;
    Dispatch.controller_ready sender ~generation:1;
    let* () = send ~generation:2 (Postpone probe) in
    let* duplicate = next () in
    Dispatch.controller_ready sender ~generation:3;
    let+ () = send ~generation:3 (Deliver live) in
    `Assoc [ "rehearsing", `Float rehearsing; "refused", `String refused;
             "rolled_back", `Float rolled_back; "duplicate", `Float duplicate ])
