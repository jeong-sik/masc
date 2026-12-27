module StringMap = Set_util.StringMap

let per_minute = 15

(* When each agent sent, within the last minute. *)
type t = float list StringMap.t Atomic.t

let create () = Atomic.make StringMap.empty

let rec admit t ~agent_name ~now =
  let seen = Atomic.get t in
  let since = now -. Masc_time_constants.minute in
  let recent =
    StringMap.find_opt agent_name seen
    |> Option.value ~default:[]
    |> List.filter (fun sent -> sent > since)
  in
  if List.length recent >= per_minute
  then (
    let oldest = List.fold_left Float.min now recent in
    Error (max 1 (int_of_float (Float.ceil (oldest -. since)))))
  else if Atomic.compare_and_set t seen (StringMap.add agent_name (now :: recent) seen)
  then Ok ()
  else admit t ~agent_name ~now
