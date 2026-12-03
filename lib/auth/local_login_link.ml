(* See the interface. *)

module Digests = Map.Make (String)

type t = int Digests.t Atomic.t

let create () = Atomic.make Digests.empty
let lifetime_ms = 2 * 60 * 1000
let digest code = Agent_core_sha256.to_hex (Agent_core_sha256.digest_string code)

let rec issue t ~now_ms code =
  let before = Atomic.get t in
  let expires_at_ms = now_ms + lifetime_ms in
  let after =
    Digests.filter (fun (_ : string) expires -> expires > now_ms) before
    |> Digests.add (digest code) expires_at_ms
  in
  if Atomic.compare_and_set t before after then expires_at_ms else issue t ~now_ms code
;;

type redeemed =
  | Redeemed
  | Expired
  | Unknown

let rec redeem t ~now_ms code =
  let before = Atomic.get t in
  let key = digest code in
  match Digests.find_opt key before with
  | None -> Unknown
  | Some expires_at_ms ->
    if Atomic.compare_and_set t before (Digests.remove key before)
    then if expires_at_ms > now_ms then Redeemed else Expired
    else redeem t ~now_ms code
;;
