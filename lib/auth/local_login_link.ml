(* See the interface. *)

module Digests = Map.Make (String)

type link =
  { expires_at_ms : int
  ; key : string  (* The digest of the key that the code was asked with. *)
  }

type t = link Digests.t Atomic.t

let create () = Atomic.make Digests.empty
let lifetime_ms = 2 * 60 * 1000

let rec issue t ~now_ms ~key code =
  let before = Atomic.get t in
  let expires_at_ms = now_ms + lifetime_ms in
  let after =
    Digests.filter (fun (_ : string) link -> link.expires_at_ms > now_ms) before
    |> Digests.add
         (Agent_core_sha256.hex code)
         { expires_at_ms; key = Agent_core_sha256.hex key }
  in
  if Atomic.compare_and_set t before after then expires_at_ms else issue t ~now_ms ~key code
;;

type redeemed =
  | Redeemed
  | Expired
  | Key_replaced
  | Unknown

let rec redeem t ~now_ms ~key code =
  let before = Atomic.get t in
  let at = Agent_core_sha256.hex code in
  match Digests.find_opt at before with
  | None -> Unknown
  | Some link ->
    if not (Atomic.compare_and_set t before (Digests.remove at before))
    then redeem t ~now_ms ~key code
    else if link.expires_at_ms <= now_ms
    then Expired
    else if String.equal link.key (Agent_core_sha256.hex key)
    then Redeemed
    else Key_replaced
;;
