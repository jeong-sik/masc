module Command = Radio_store.Command
module Database = Radio_store.Database
module Signal = Radio_store.Signal
module Signals = Radio_store.Signals

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason
let require why = function Some value -> value | None -> Alcotest.fail why
let write db act = ok (Database.transaction db act)
let now = 120.
let command db act = Command.in_one_piece db ~now:(fun () -> now) (fun writer ~now:_ -> act writer)

let accepted = function
  | Ok value -> value
  | Error (Command.Refused { code; reason }) -> Alcotest.failf "%s: %s" code reason
  | Error (Command.Failed detail) -> Alcotest.fail detail

let refused expected = function
  | Error (Command.Refused { code; _ }) -> Alcotest.(check string) "refusal" expected code
  | Error (Command.Failed detail) -> Alcotest.fail detail
  | Ok _ -> Alcotest.failf "expected %s" expected

let due db = ok (Signals.due db ~busy:[] ~early:false ~most:2 ~now)

let next db =
  match due db with
  | [ notice ] -> notice
  | notices -> Alcotest.failf "expected one notice, got %d" (List.length notices)

let deliver db (notice : Signal.kept) =
  Alcotest.(check bool) "the sender reserves the request" true
    (write db (fun writer -> Signals.claim writer notice));
  Alcotest.(check bool) "the desk receives it" true
    (write db (fun writer -> Signals.delivered writer notice.id ~receipt:"desk-receipt" ~at:now))
