type t =
  | Claude_code
  | Codex
  | Acp of Runtime_acp_protocol.driver
  | Http of string

let name = function
  | Claude_code -> "claude-code"
  | Codex -> "codex"
  | Acp driver -> Runtime_acp_protocol.driver_to_string driver
  | Http provider -> provider
;;

let label = function
  | Claude_code -> Some "Claude Code"
  | Codex -> Some "Codex"
  | Acp driver -> Some (Runtime_acp_protocol.driver_label driver)
  | Http _ -> None
;;

let clients =
  Claude_code
  :: Codex
  :: List.map (fun driver -> Acp driver) Runtime_acp_protocol.all_drivers
;;

let of_name raw =
  match List.find_opt (fun client -> String.equal (name client) raw) clients with
  | Some client -> client
  | None -> Http raw
;;

let equal left right =
  match left, right with
  | Claude_code, Claude_code | Codex, Codex -> true
  | Acp left, Acp right -> Runtime_acp_protocol.equal_driver left right
  | Http left, Http right -> String.equal left right
  | (Claude_code | Codex | Acp _ | Http _), _ -> false
;;

let show = name
let pp formatter service = Format.pp_print_string formatter (name service)
