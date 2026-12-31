type t = Masc | Ego [@@deriving enumerate]

let lane = function
  | Ego | Masc -> Browser_lane_name.Live
;;

let to_wire = function
  | Ego -> "ego"
  | Masc -> "masc"
;;

let masc_profile = "Default"

let may_have_profile backend id =
  match backend with
  | Masc -> String.equal id masc_profile
  | Ego -> true
;;

let of_wire raw = List.find_opt (fun backend -> String.equal (to_wire backend) raw) all
let expected = String.concat ", " (List.map to_wire all)
