open Masc_tui_core

type key = {
  epoch : Epoch.t;
  reference : string;
  reference_json : Yojson.Safe.t;
}

type t = key list Atomic.t

let create () = Atomic.make []

let equal a b =
  Epoch.equal a.epoch b.epoch
  && String.equal a.reference b.reference
  && Yojson.Safe.equal a.reference_json b.reference_json

(* This list holds only active requests. An intervening read of B cannot
   displace A, and completion of A cannot release a newer revision. *)
let rec claim t key =
  let active = Atomic.get t in
  if List.exists (equal key) active then false
  else if Atomic.compare_and_set t active (key :: active) then true
  else claim t key

let rec release t key =
  let active = Atomic.get t in
  let keep = List.filter (fun other -> not (equal key other)) active in
  if not (Atomic.compare_and_set t active keep) then release t key

let run t ~epoch ~reference ~reference_json read =
  let key = { epoch; reference; reference_json } in
  if claim t key then
    Fun.protect ~finally:(fun () -> release t key) (fun () -> Some (read ()))
  else None
