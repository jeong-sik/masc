type t = Classic | Gothic | Gore

let to_string = function
  | Classic -> "classic"
  | Gothic -> "gothic"
  | Gore -> "gore"

let styles = [| Classic; Gothic; Gore |]
let of_string raw = Array.find_opt (fun style -> String.equal (to_string style) raw) styles

let of_name name =
  let seed = Agent_core_sha256.(digest_string ("masc.keeper-portrait.style\000" ^ name) |> to_raw_string) in
  styles.(String.get_uint16_be seed 0 mod Array.length styles)
