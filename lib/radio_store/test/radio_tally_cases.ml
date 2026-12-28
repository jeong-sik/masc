module Audience = Radio_store.Audience
module Config = Radio_station.Config
module Database = Radio_store.Database
module Db = Addon_database
module Tally = Radio_store.Tally

let ok = Radio_desk_fixture.ok
let limits : Config.listener_limits = { period = Config.min_listener_period; tabs = 2 }
let station : Config.t = { Radio_aircheck_cases.station with listener_counts = Some limits }

let report tally receiver listening =
  let channel _ name = if String.equal name "main" then Ok name else Error "closed" in
  Tally.report tally ~channel
    (`Assoc ["channel", `String "main"; "receiver", `String (String.make 22 receiver);
             "listening", `Bool listening; "source", `String "voice";
             "hidden", `Bool false; "apple", `Bool false])

let record tally receiver listening =
  match ok (report tally receiver listening) with
  | Tally.Recorded -> ()
  | Bad_report why -> Alcotest.fail why
  | Full | Off -> Alcotest.fail "the receiver should be heard"

let listening db tally now =
  ok (Database.snapshot db (fun _ ->
    let counts = Audience.counts ~limits ~now (Tally.current tally) in
    Ok counts.listening))

let hours db =
  let row fields =
    let open Result.Syntax in
    let* start = Db.number_at fields 0 in
    let+ seconds = Db.real_at fields 1 in
    start, seconds in
  ok (Database.rows db "SELECT hour_start, seconds FROM listener_hours ORDER BY hour_start" [] row)

let reopened db =
  Alcotest.(check (list (pair int (float 0.)))) "each part of the interval is stored exactly once"
    [0, 10.; 3600, 15.] (hours db)

let retry ~change db =
  let now = ref 3590. in
  let config = ref station in
  let tally = Tally.create db ~config:(fun () -> !config) ~now:(fun () -> !now) in
  record tally 'a' true;
  change "CREATE TRIGGER refuse_second_hour BEFORE INSERT ON listener_hours \
          WHEN NEW.hour_start=3600 AND NEW.seconds < 10 \
          BEGIN SELECT RAISE(ABORT,'second hour unavailable'); END";
  now := 3605.;
  Alcotest.(check bool) "the operator hears of the rejected write" true
    (Result.is_error (report tally 'a' false));
  Alcotest.(check bool) "the first hour rolled back too" true (List.is_empty (hours db));
  Alcotest.(check int) "the failed stop is not published" 1 (listening db tally !now);
  now := 3615.;
  record tally 'a' false;
  Alcotest.(check int) "publish the committed stop" 0 (listening db tally !now);
  reopened db;
  record tally 'b' true;
  config := { station with listener_counts = None };
  Alcotest.(check bool) "a report released after disabling counts is refused" true
    (ok (report tally 'b' true) = Tally.Off);
  Alcotest.(check int) "no former listeners after disabling" 0 (listening db tally !now)

let concurrent db = Eio_mock.Backend.run_full (fun env ->
  let zero = Eio.Time.now env#clock in
  let now () = 100. +. (Eio.Time.now env#clock -. zero) in
  let tally = Tally.create db ~config:(fun () -> station) ~now in
  (* Both reports reach the busy connection before either can take it. *)
  Eio.Switch.run (fun sw ->
    ok (Database.snapshot db (fun _ ->
      let enqueue receiver =
        let waiting, arrived = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () ->
          Eio.Promise.resolve arrived ();
          record tally receiver true);
        Eio.Promise.await waiting in
      enqueue 'a';
      enqueue 'b';
      Ok ())));
  Alcotest.(check int) "neither report overwrote the other" 2 (listening db tally (now ()));
  let sample () =
    match Tally.run tally ~mono:env#mono_clock ~warn:(fun why -> Alcotest.fail why) with
    | Error why -> Alcotest.fail why
    | Ok () -> Alcotest.fail "unexpected sampler exit" in
  let count () =
    let period = float_of_int limits.period in
    Eio.Time.sleep env#clock (2. *. period +. 1.);
    record tally 'a' true;
    record tally 'b' true;
    Eio.Time.sleep env#clock period;
    let samples = ok (Audience.station_hours db ~first:0 ~last:0) in
    match samples with
    | [hour] ->
      Alcotest.(check int) "the first complete sample" 1 hour.samples;
      Alcotest.(check int) "the same two listeners as the operator"
        (listening db tally (now ())) hour.total
    | [] | _ :: _ :: _ -> Alcotest.fail "expected a single station hour" in
  Eio.Fiber.first sample count)
