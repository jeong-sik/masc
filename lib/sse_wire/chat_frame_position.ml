type t = { seq : int; index : int }

let first ~seq = { seq; index = 0 }

let compare a b =
  match Int.compare a.seq b.seq with
  | 0 -> Int.compare a.index b.index
  | order -> order
;;

let equal a b = compare a b = 0
let to_sse_id { seq; index } = Printf.sprintf "%d:%d" seq index

(* int_of_string also reads a sign, "0x", "0o", "0b" and "_"; the id has
   none of them, so the digits are checked first and int_of_string_opt only
   catches a part past max_int. *)
let decimal part =
  let digits = String.length part in
  let all_digits = String.for_all (fun c -> c >= '0' && c <= '9') part in
  if digits = 0 || (not all_digits) || (digits > 1 && part.[0] = '0')
  then None
  else int_of_string_opt part
;;

let of_sse_id id =
  match String.split_on_char ':' id with
  | [ seq; index ] ->
    (match decimal seq, decimal index with
     | Some seq, Some index -> Some { seq; index }
     | Some _, None | None, (Some _ | None) -> None)
  | [] | [ _ ] | _ :: _ :: _ :: _ -> None
;;

let to_observer_fields { seq; index } = [ "seq", `Int seq; "frame_index", `Int index ]

let of_observer_fields ~seq ~frame_index =
  match seq, frame_index with
  | None, None -> Ok None
  | Some seq, Some index when seq >= 0 && index >= 0 -> Ok (Some { seq; index })
  | Some _, Some _ -> Error "seq and frame_index must be integers >= 0"
  | Some _, None -> Error "seq without frame_index"
  | None, Some _ -> Error "frame_index without seq"
;;
