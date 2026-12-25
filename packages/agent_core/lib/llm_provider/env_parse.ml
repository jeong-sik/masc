let bool_of_string ?(default = false) raw =
  match String.lowercase_ascii (String.trim raw) with
  | "1" | "true" | "yes" | "on" -> true
  | "0" | "false" | "no" | "off" -> false
  | "" -> default
  | _ -> default
;;

let bool_env ?(default = false) name =
  match Sys.getenv_opt name with
  | None -> default
  | Some raw -> bool_of_string ~default raw
;;
