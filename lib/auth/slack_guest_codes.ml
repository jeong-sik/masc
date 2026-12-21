(* See the interface. *)

open Authz_types

let code_bytes = 16
let prefix = "masc-guest-"
let is_invitation text = String.starts_with ~prefix (String.trim text)
let lifetime = Ptime.Span.of_int_s (24 * 60 * 60)

type entry =
  { author : User_id.t
  ; owner_link : Slack_link_id.t
  ; engine_name : Engine_name.t
  ; issued_at : Ptime.t
  }

module Code_map = Map.Make (String)

(* The lock is held for map work only, with no I/O and no Eio switch
   inside, as {!Slack_account.Link_codes} holds its own. *)
type store =
  { mutex : Mutex.t
  ; mutable codes : entry Code_map.t
  }

let create () = { mutex = Mutex.create (); codes = Code_map.empty }
let age ~now entry = Ptime.diff now entry.issued_at
let expired ~now entry = Ptime.Span.compare (age ~now entry) lifetime >= 0

(* A code issued after [now] is not live, but it is not expired either: a
   clock that went back hides it until the clock passes its issue again. *)
let live ~now entry =
  Ptime.Span.compare (age ~now entry) Ptime.Span.zero >= 0 && not (expired ~now entry)
;;

let swept ~now codes = Code_map.filter (fun (_ : string) entry -> not (expired ~now entry)) codes

let issue store ~now ~owner_link ~author ~engine_name =
  let code = prefix ^ Random_id.hex ~bytes:code_bytes in
  let entry = { author; engine_name; owner_link; issued_at = now } in
  Mutex.protect store.mutex (fun () ->
    store.codes <- Code_map.add code entry (swept ~now store.codes);
    code)
;;

let redeem store ~now ~engine_name text =
  Mutex.protect store.mutex (fun () ->
    let codes = swept ~now store.codes in
    match Code_map.find_opt text codes with
    | Some entry when live ~now entry && Engine_name.equal entry.engine_name engine_name ->
      store.codes <- Code_map.remove text codes;
      Some (entry.author, entry.owner_link)
    | Some (_ : entry) | None ->
      store.codes <- codes;
      None)
;;
