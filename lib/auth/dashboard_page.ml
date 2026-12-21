(* See the interface. *)

type t =
  | Home
  | Patchbay

let all = [ Home; Patchbay ]

let name = function
  | Home -> "home"
  | Patchbay -> "patchbay"
;;

let query_key = "page"
let dashboard_path = "/dashboard"

let path = function
  | Home -> dashboard_path
  | Patchbay -> dashboard_path ^ "#/lanes?view=patchbay"
;;

let link_path page ~code =
  Printf.sprintf "%s?%s=%s#%s" Login_routes.local_link_page_path query_key (name page) code
;;

let of_name value = List.find_opt (fun page -> String.equal (name page) value) all

let of_query = function
  | [] -> Some Home
  | [ value ] -> of_name value
  | _ :: _ :: _ -> None
;;
