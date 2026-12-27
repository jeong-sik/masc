(* The part of radio-store-driver that addons/tests/test_radio_calls_in_ocaml.py
   asks. A server of the test stands in for MASC. *)

module Laws = Radio_calls_laws
module Line = Radio_calls.Line
module Dispatch = Radio_calls.Dispatch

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

(* [back]: MASC connects again during the call. *)
let deliver db line id ~now ~back =
  let connected = ref 0 in
  let connections () =
    if back then incr connected;
    !connected in
  let* known = Radio_store.Signal.find db id in
  let* kept = Option.to_result known ~none:"no such signal" in
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
        Line.deliver (Eio.Stdenv.clock env) db line ~now:(fun () -> now) ~connections kept)))

(* Let the real sender own the line until all posted calls have settled.
   The peer, not a timer, decides when to post the urgent call. *)
let dispatch db line =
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
    let station : Dispatch.station = {
      connected; generation = (fun () -> 0); early = (fun () -> false);
      check = (fun _ _ ~at:_ -> Ok Laws.Send);
      urgent = (fun _ _ ~at:_ -> Ok true);
    } in
    let run () = Dispatch.run env (Dispatch.create ()) db line station ~warn in
    let serve () = Ok (Eio.Fiber.first run (fun () -> Eio.Promise.await finished)) in
    match Eio.Time.with_timeout (Eio.Stdenv.clock env) 4.0 serve with
    | Error `Timeout -> Error "the urgent call did not take the line before the first request timed out"
    | Ok result -> result)

let act db = function
  | `List [ `String "dispatch"; `String workspace; `Int port ] ->
    Result.map (fun () -> `Null) (dispatch db { Line.workspace; port; installation = "radio" })
  | `List [ `String "make a call"; `String workspace; `Int port; `String id; `Float now; `Bool back ] ->
    Result.map ended (deliver db { Line.workspace; port; installation = "radio" } id ~now ~back)
  | request -> Radio_sound_requests.act db request
