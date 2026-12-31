type t =
  { at : float
  ; endpoint : string
  ; detail : string
  }

let failures : ((string * string) * t) list Atomic.t = Atomic.make []

let rec record ~base_path ~keeper_name ~endpoint result =
  let key = base_path, keeper_name in
  let previous = Atomic.get failures in
  let others = List.remove_assoc key previous in
  let next =
    match result with
    | Ok _ -> others
    | Error detail -> (key, { at = Unix.gettimeofday (); endpoint; detail }) :: others
  in
  if not (Atomic.compare_and_set failures previous next)
  then record ~base_path ~keeper_name ~endpoint result
;;

let find ~base_path ~keeper_name = List.assoc_opt (base_path, keeper_name) (Atomic.get failures)
