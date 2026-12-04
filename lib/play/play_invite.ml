(* Invites to the shared machine. *)

let max_name_length = 32

module Name = struct
  type t = string

  let is_lower c = c >= 'a' && c <= 'z'
  let is_digit c = c >= '0' && c <= '9'

  let of_string raw =
    let length = String.length raw in
    if length = 0 then Error "an invite name is empty"
    else if length > max_name_length then
      Error (Printf.sprintf "an invite name is at most %d characters" max_name_length)
    else if not (is_lower raw.[0]) then
      Error "an invite name starts with a lowercase letter (a-z)"
    else if not (String.for_all (fun c -> is_lower c || is_digit c) raw) then
      Error "an invite name holds only lowercase letters and digits (a-z, 0-9)"
    else Ok raw

  let to_string name = name
end

type readiness_gap =
  | No_public_base_url
  | Public_base_url_not_http

let readiness_gap_to_string = function
  | No_public_base_url -> "no_public_base_url"
  | Public_base_url_not_http -> "public_base_url_not_http"

let play_path = "/play"
let agent_guide_path = play_path ^ "/agent.md"

let is_http_public_base_url = Public_base_url.is_http_origin

(* A keeper's credential lives at its name through [Common.safe_filename],
   which lowercases, and keeper names may hold capitals. "Minsu" and "minsu"
   share agents/minsu.json, so the keeper booting later would overwrite the
   invite's credential. Compared as file names, not as strings. *)
let is_keeper_name_string ~keepers name =
  List.exists (fun keeper -> String.equal (Common.safe_filename keeper) name) keepers

let is_keeper_name ~keepers (name : Name.t) = is_keeper_name_string ~keepers name

(* A gift target is a wallet key, not a credential file name, so it must
   match a roster name exactly apart from case: the balance fold opens a
   wallet for a spelling no keeper holds, and the gift would sit in it
   forever. A Keeper name is lowercase ([Keeper_id.Keeper_name]), so the
   target is lowered and compared with the roster as it is. Returns the
   roster's name, which is the wallet key the fold reads, or [None] when no
   name matches. *)
let resolve_keeper_name ~keepers name =
  let folded = String.lowercase_ascii name in
  List.find_opt (String.equal folded) keepers
