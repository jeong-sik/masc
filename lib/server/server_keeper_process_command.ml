type t =
  { base_path : string
  ; keeper_name : string
  }

let name = "keeper-process"
let to_argv ~executable { base_path; keeper_name } = [ executable; name; base_path; keeper_name ]

let of_argv = function
  | [| _; command; base_path; keeper_name |] when String.equal command name ->
    Some { base_path; keeper_name }
  | _ -> None
;;
