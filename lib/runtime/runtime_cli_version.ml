type t = int * int * int

let of_string text =
  let decimal part =
    if String.equal part "" || not (String.for_all (fun c -> c >= '0' && c <= '9') part)
    then None
    else int_of_string_opt part
  in
  match String.split_on_char '.' text with
  | [ major; minor; patch ] ->
    (match decimal major, decimal minor, decimal patch with
     | Some major, Some minor, Some patch -> Some (major, minor, patch)
     | _, _, _ -> None)
  | _ -> None
;;

let to_string (major, minor, patch) = Printf.sprintf "%d.%d.%d" major minor patch

let compare (major, minor, patch) (major', minor', patch') =
  match Int.compare major major' with
  | 0 ->
    (match Int.compare minor minor' with
     | 0 -> Int.compare patch patch'
     | order -> order)
  | order -> order
;;
