(* The part of radio-store-driver that
   addons/tests/test_radio_rota_in_ocaml.py asks. *)

module Config = Radio_station.Config
module Rota = Radio_store.Rota

open Result.Syntax

(* A refusal is an answer here, so that the test sees its code. *)
let answered = function
  | Ok answer -> Ok (`List [ `String "ok"; answer ])
  | Error (Rota.Refused { code; reason }) -> Ok (`List [ `String "refused"; `String code; `String reason ])
  | Error (Rota.Failed reason) -> Error reason

(* A second connection tells whether the desk holds the writer lock at
   the instant it reads its clock. No sleep or scheduling order is involved. *)
let at_lock path before after () =
  let probe = Sqlite3.db_open ~mode:`NO_CREATE ~cache:`PRIVATE path in
  Fun.protect ~finally:(fun () -> ignore (Sqlite3.db_close probe : bool)) (fun () ->
    let rc = Sqlite3.exec probe "BEGIN IMMEDIATE" in
    if rc = Sqlite3.Rc.BUSY then after
    else begin
      Sqlite3.Rc.check rc;
      Sqlite3.Rc.check (Sqlite3.exec probe "ROLLBACK");
      before
    end)

let clock : Yojson.Safe.t -> (unit -> float, string) result = function
  | `Float now -> Ok (fun () -> now)
  | `List [ `String "at lock"; `String path; `Float before; `Float after ] -> Ok (at_lock path before after)
  | _ -> Error "no clock for the shift desk"

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "shift desk"; `String file; by; `Assoc outputs; time; asked ] ->
    let* now = clock time in
    let* station = Config.load file in
    let* by = Radio_shift_requests.or_nothing by in
    let mic host = match List.assoc_opt host outputs with
      | Some (`String output) -> output
      | Some _ | None -> Radio_store.Signal.cue in
    answered
      (Result.bind (Rota.request asked) (fun request ->
         Rota.answer db station ~by ~mic ~returns:(fun (_ : string) -> None) ~now request))
  | request -> Radio_presenter_requests.act db request
