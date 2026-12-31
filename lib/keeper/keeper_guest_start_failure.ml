type t =
  { at : float
  ; endpoint : string
  ; detail : string
  }

let failures : ((string * string) * t) list Atomic.t = Atomic.make []

let rec set key failure =
  let previous = Atomic.get failures in
  let others = List.remove_assoc key previous in
  let next =
    match failure with
    | Some failure -> (key, failure) :: others
    | None -> others
  in
  if not (Atomic.compare_and_set failures previous next) then set key failure
;;

let keep ~base_path ~keeper_name ~endpoint ~detail =
  set (base_path, keeper_name) (Some { at = Unix.gettimeofday (); endpoint; detail })
;;

let clear ~base_path ~keeper_name = set (base_path, keeper_name) None
let find ~base_path ~keeper_name = List.assoc_opt (base_path, keeper_name) (Atomic.get failures)
