type entry = {
  at : float;
  who : string;
  action : string;
}

(* Twenty rows fills more than the spectator column has room for at any
   terminal height this renders in, and a lane call is frequent enough
   (hotseat presses, a step every few seconds) that more would only ever
   scroll off before anyone reads it. *)
let cap = 20

;;

let push e existing = e :: List.take (cap - 1) existing

let to_json e : Yojson.Safe.t =
  `Assoc [ ("at", `Float e.at); ("who", `String e.who); ("action", `String e.action) ]
;;

let to_json_list entries : Yojson.Safe.t = `List (List.map to_json entries)
