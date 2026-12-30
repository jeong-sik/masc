type t = Ego | Masc [@@deriving enumerate]

let lane = function
  | Ego | Masc -> Browser_lane_name.Live
;;

let to_wire = function
  | Ego -> "ego"
  | Masc -> "masc"
;;

let of_wire raw = List.find_opt (fun backend -> String.equal (to_wire backend) raw) all
let expected = String.concat ", " (List.map to_wire all)
