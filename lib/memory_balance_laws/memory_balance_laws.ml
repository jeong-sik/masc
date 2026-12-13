
module Nat =
 struct
 end

type change = { revision : int; placed : bool; added : int; removed : int }

(** val before_count : int -> int -> change -> int option **)

let before_count cap after row =
  if (&&) ((<=) row.added after) ((<=) after cap)
  then let kept = (fun x y -> if x <= y then 0 else x - y) after row.added in
       if (<=) row.removed ((fun x y -> if x <= y then 0 else x - y) cap kept)
       then Some ((+) kept row.removed)
       else None
  else None

(** val collect :
    int -> int -> int -> change list -> int list -> (int * int list) option **)

let rec collect cap ceiling total rows acc =
  match rows with
  | [] -> if (<=) total cap then Some (total, acc) else None
  | row :: older ->
    if (&&) row.placed ((<=) row.revision ceiling)
    then (match before_count cap total row with
          | Some prior -> collect cap row.revision prior older (total :: acc)
          | None -> None)
    else None

(** val reconstruct : int -> int -> change list -> (int * int list) option **)

let reconstruct cap total rows =
  collect cap cap total rows []
