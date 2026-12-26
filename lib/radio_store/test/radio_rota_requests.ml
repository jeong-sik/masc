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

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "shift desk"; `String file; by; `Assoc outputs; `Float now; asked ] ->
    let* station = Config.load file in
    let* by = Radio_shift_requests.or_nothing by in
    let mic host = match List.assoc_opt host outputs with
      | Some (`String output) -> output
      | Some _ | None -> Radio_store.Signal.cue in
    answered
      (Result.bind (Rota.request asked) (fun request ->
         Rota.answer db station ~by ~mic ~returns:(fun (_ : string) -> None) ~now request))
  | request -> Radio_presenter_requests.act db request
