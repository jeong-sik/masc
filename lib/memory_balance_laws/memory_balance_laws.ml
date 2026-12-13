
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

let rec collect cap ceiling0 total rows acc =
  match rows with
  | [] -> if (<=) total cap then Some (total, acc) else None
  | row :: older ->
    if (&&) row.placed ((<=) row.revision ceiling0)
    then (match before_count cap total row with
          | Some prior -> collect cap row.revision prior older (total :: acc)
          | None -> None)
    else None

(** val reconstruct : int -> int -> change list -> (int * int list) option **)

let reconstruct cap total rows =
  collect cap cap total rows []

module Window =
 struct
  type entry = { number : int; linked : bool; delta : change }

  (** val number : entry -> int **)

  let number e =
    e.number

  (** val linked : entry -> bool **)

  let linked e =
    e.linked

  (** val delta : entry -> change **)

  let delta e =
    e.delta

  type state = { head : int; ceiling : int; count : int }

  (** val head : state -> int **)

  let head s =
    s.head

  (** val ceiling : state -> int **)

  let ceiling s =
    s.ceiling

  (** val count : state -> int **)

  let count s =
    s.count

  (** val back : int -> state -> entry -> state option **)

  let back cap s item =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ -> None)
      (fun previous ->
      if (&&)
           ((&&) ((&&) item.linked ((=) item.number s.head))
             item.delta.placed) ((<=) item.delta.revision s.ceiling)
      then (match before_count cap s.count item.delta with
            | Some prior ->
              Some { head = previous; ceiling = item.delta.revision; count =
                prior }
            | None -> None)
      else None)
      s.head

  (** val rewind : int -> state -> entry list -> state option **)

  let rec rewind cap s = function
  | [] -> if (<=) s.count cap then Some s else None
  | row :: rest ->
    (match back cap s row with
     | Some prior -> rewind cap prior rest
     | None -> None)

  (** val end_total :
      int -> bool -> bool -> state -> entry list -> entry list -> int option **)

  let end_total cap anchor covered s future selected =
    if (&&) anchor covered
    then (match rewind cap s future with
          | Some at_end ->
            (match rewind cap at_end selected with
             | Some _ -> Some at_end.count
             | None -> None)
          | None -> None)
    else None
 end

module World =
 struct
  type visibility =
  | Absent
  | Private
  | Active
  | Retired

  type operation =
  | Insert
  | Update
  | Retract
  | Hidden
  | Auxiliary
  | Unresolved

  (** val contribution :
      operation -> visibility -> visibility -> (int * int) option **)

  let contribution op old new0 =
    match op with
    | Insert ->
      (match old with
       | Absent ->
         (match new0 with
          | Absent -> None
          | Private -> None
          | Active -> Some ((Stdlib.Int.succ 0), 0)
          | Retired -> None)
       | Private -> None
       | Active -> None
       | Retired -> None)
    | Update ->
      (match old with
       | Absent -> None
       | Private -> None
       | Active ->
         (match new0 with
          | Absent -> None
          | Private -> None
          | Active -> Some (0, 0)
          | Retired -> None)
       | Retired -> None)
    | Retract ->
      (match old with
       | Absent -> None
       | Private -> None
       | Active ->
         (match new0 with
          | Absent -> None
          | Private -> None
          | Active -> None
          | Retired -> Some (0, (Stdlib.Int.succ 0)))
       | Retired -> None)
    | Hidden ->
      (match old with
       | Absent ->
         (match new0 with
          | Absent -> None
          | Private -> Some (0, 0)
          | Active -> None
          | Retired -> None)
       | Private ->
         (match new0 with
          | Absent -> None
          | Private -> Some (0, 0)
          | Active -> None
          | Retired -> None)
       | Active -> None
       | Retired -> None)
    | Auxiliary ->
      (match old with
       | Absent ->
         (match new0 with
          | Absent -> Some (0, 0)
          | Private -> None
          | Active -> None
          | Retired -> None)
       | Private -> None
       | Active -> None
       | Retired -> None)
    | Unresolved -> None
 end
