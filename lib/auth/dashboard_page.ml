(* See the interface. *)

type t =
  | Home
  | Models
  | Patchbay

let all = [ Home; Models; Patchbay ]

let name = function
  | Home -> "home"
  | Models -> "models"
  | Patchbay -> "patchbay"
;;

let query_key = "page"

let path = function
  | Home -> Dashboard_link.root
  | Models -> Dashboard_link.(path Models)
  | Patchbay -> Dashboard_link.(path Patchbay)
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
