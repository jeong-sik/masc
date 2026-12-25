(* The part of radio-store-driver that addons/tests/test_radio_calls_in_ocaml.py
   asks. A server of the test stands in for MASC. *)

module Laws = Radio_calls_laws
module Line = Radio_calls.Line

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

let act db = function
  | `List [ `String "make a call"; `String workspace; `Int port; `String id; `Float now; `Bool back ] ->
    Result.map ended (deliver db { Line.workspace; port; installation = "radio" } id ~now ~back)
  | request -> Radio_sound_requests.act db request
