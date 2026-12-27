type t =
  | Prov_default
  | Prov_global
  | Prov_project
  | Prov_keeper
  | Prov_env_override
[@@deriving enumerate]

let to_string = function
  | Prov_default -> "default"
  | Prov_global -> "global"
  | Prov_project -> "project"
  | Prov_keeper -> "keeper"
  | Prov_env_override -> "env_override"
;;

let of_string word = List.find_opt (fun provenance -> String.equal (to_string provenance) word) all
