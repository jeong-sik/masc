
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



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
             item.delta.placed)
           ((<=) item.delta.revision s.ceiling)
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

module Hour =
 struct
  (** val next : int -> int -> bool **)

  let next previous observed =
    (fun z s n -> if n = 0 then z () else s (n - 1))
      (fun _ -> false)
      (fun p -> (=) previous p)
      observed

  type edge = { serial : int; version : int; base_matches : bool;
                unchanged : bool }

  (** val serial : edge -> int **)

  let serial e =
    e.serial

  (** val version : edge -> int **)

  let version e =
    e.version

  (** val base_matches : edge -> bool **)

  let base_matches e =
    e.base_matches

  (** val unchanged : edge -> bool **)

  let unchanged e =
    e.unchanged

  (** val follows : int -> int -> edge -> bool **)

  let follows seq rev e =
    (&&) ((&&) ((&&) (next seq e.serial) (negb ((=) rev 0))) e.base_matches)
      (if e.unchanged then (=) rev e.version else next rev e.version)

  type attachment =
  | Extend
  | Genesis
  | Cut

  (** val attach : (int * int) option -> bool -> edge -> attachment **)

  let attach prior reset e =
    if reset
    then Cut
    else (match prior with
          | Some p -> let (s, r) = p in if follows s r e then Extend else Cut
          | None ->
            if (&&)
                 ((&&) ((=) e.serial (Stdlib.Int.succ 0))
                   ((=) e.version (Stdlib.Int.succ 0)))
                 (negb e.unchanged)
            then Genesis
            else Cut)

  type observation =
  | Exact
  | Preceding
  | Different of int
  | Missing
  | Invalid

  type plan =
  | Snapshot
  | Apply_tail
  | Inspect_successor
  | From_zero
  | Uncertain

  (** val choose : bool -> int -> observation -> plan **)

  let choose empty_opening named = function
  | Exact -> Snapshot
  | Preceding -> Apply_tail
  | Different seen ->
    if (<=) named seen
    then if empty_opening
         then From_zero
         else if next named seen then Inspect_successor else Uncertain
    else Uncertain
  | Missing -> if empty_opening then From_zero else Uncertain
  | Invalid -> Uncertain
 end

module Projection =
 struct
  (** val after_count : int -> int -> change -> int option **)

  let after_count cap before row =
    before_count cap before { revision = row.revision; placed = row.placed;
      added = row.removed; removed = row.added }

  (** val successor :
      (int * int) -> Hour.observation -> bool -> Hour.edge -> bool **)

  let successor prior file reset e =
    match file with
    | Hour.Exact ->
      (match Hour.attach (Some prior) reset e with
       | Hour.Extend -> true
       | Hour.Genesis -> false
       | Hour.Cut -> false)
    | Hour.Preceding -> false
    | Hour.Different _ -> false
    | Hour.Missing -> false
    | Hour.Invalid -> false
 end

module Pending =
 struct
  (** val confirm : int -> int -> change -> int option -> int option **)

  let confirm cap before row = function
  | Some n ->
    (match Projection.after_count cap before row with
     | Some m -> if (=) n m then Some n else None
     | None -> None)
  | None -> None
 end

module Stock =
 struct
  type 'k movement = { at_revision : int; dated : bool; losses : 'k list;
                       touches : 'k list; gains : 'k list }

  (** val at_revision : 'a1 movement -> int **)

  let at_revision m =
    m.at_revision

  (** val dated : 'a1 movement -> bool **)

  let dated m =
    m.dated

  (** val losses : 'a1 movement -> 'a1 list **)

  let losses m =
    m.losses

  (** val touches : 'a1 movement -> 'a1 list **)

  let touches m =
    m.touches

  (** val gains : 'a1 movement -> 'a1 list **)

  let gains m =
    m.gains

  (** val counts : 'a1 movement -> change **)

  let counts m =
    { revision = m.at_revision; placed = m.dated; added =
      (Stdlib.List.length m.gains); removed = (Stdlib.List.length m.losses) }

  (** val reverse : 'a1 movement -> 'a1 movement **)

  let reverse m =
    { at_revision = m.at_revision; dated = m.dated; losses = m.gains;
      touches = m.touches; gains = m.losses }

  (** val edit :
      ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> 'a2 -> 'a1 list -> 'a2
      option **)

  let edit guard =
    let rec edit0 guard0 op s = function
    | [] -> Some s
    | k :: tail -> if guard0 k s then edit0 guard0 op (op k s) tail else None
    in edit0 guard

  (** val absent : ('a1 -> 'a2 -> bool) -> 'a1 -> 'a2 -> bool **)

  let absent has k s =
    negb (has k s)

  (** val update :
      ('a1 -> 'a2 -> bool) -> ('a1 -> 'a2 -> 'a2) -> ('a1 -> 'a2 -> 'a2) ->
      int -> ('a2 * int) -> 'a1 movement -> ('a2 * int) option **)

  let update has erase put cap stock m =
    let (s, n) = stock in
    (match Projection.after_count cap n (counts m) with
     | Some next0 ->
       (match edit has erase s m.losses with
        | Some kept ->
          if Stdlib.List.for_all (fun k -> has k kept) m.touches
          then (match edit (absent has) put kept m.gains with
                | Some t -> Some (t, next0)
                | None -> None)
          else None
        | None -> None)
     | None -> None)
 end

module Series =
 struct
  type link =
  | Stable
  | Image of bool
  | Indirect

  (** val extends : link -> bool **)

  let extends = function
  | Stable -> true
  | Image _ -> true
  | Indirect -> false

  type 'a stream = { supported : bool; all_points : 'a list;
                     witnessed : 'a list }

  (** val supported : 'a1 stream -> bool **)

  let supported s =
    s.supported

  (** val all_points : 'a1 stream -> 'a1 list **)

  let all_points s =
    s.all_points

  (** val witnessed : 'a1 stream -> 'a1 list **)

  let witnessed s =
    s.witnessed

  (** val start : 'a1 stream **)

  let start =
    { supported = true; all_points = []; witnessed = [] }

  (** val dated : link -> 'a1 option -> 'a1 option **)

  let dated evidence point =
    match evidence with
    | Stable -> point
    | Image same_time -> if same_time then point else None
    | Indirect -> point

  (** val keep : 'a1 option -> 'a1 list -> 'a1 list **)

  let keep point acc =
    match point with
    | Some x -> x :: acc
    | None -> acc

  (** val push : 'a1 stream -> link -> 'a1 option -> 'a1 stream **)

  let push state0 evidence point =
    let item = dated evidence point in
    { supported = ((&&) state0.supported (extends evidence)); all_points =
    (keep item state0.all_points); witnessed =
    (if state0.supported then keep item state0.witnessed else state0.witnessed) }

  (** val finish : bool -> 'a1 stream -> 'a1 list **)

  let finish consistent0 state0 =
    if consistent0 then state0.all_points else state0.witnessed
 end

module Direct =
 struct
  type 'k request =
  | Remember of 'k
  | Supersede of 'k * 'k
  | Retract of 'k

  type 'k reason =
  | Replacement of 'k
  | Retraction of bool
  | Support_lost
  | Other

  (** val names :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list -> bool **)

  let names same id gains0 touches0 =
    match gains0 with
    | [] ->
      (match touches0 with
       | [] -> false
       | actual :: l -> (match l with
                         | [] -> same id actual
                         | _ :: _ -> false))
    | actual :: l ->
      (match l with
       | [] -> (match touches0 with
                | [] -> same id actual
                | _ :: _ -> false)
       | _ :: _ -> false)

  (** val support : ('a1 * 'a1 reason) -> bool **)

  let support item =
    match snd item with
    | Replacement _ -> false
    | Retraction _ -> false
    | Support_lost -> true
    | Other -> false

  (** val removes :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> ('a1 * 'a1 reason) list ->
      bool **)

  let removes same old target = function
  | [] -> false
  | p :: more ->
    let (id, why) = p in
    (&&)
      ((&&) (same old id)
        (match target with
         | Some fresh ->
           (match why with
            | Replacement actual -> same fresh actual
            | Retraction _ -> false
            | Support_lost -> false
            | Other -> false)
         | None ->
           (match why with
            | Replacement _ -> false
            | Retraction ok -> ok
            | Support_lost -> false
            | Other -> false)))
      (Stdlib.List.for_all support more)

  (** val consistent :
      ('a1 -> 'a1 -> bool) -> 'a1 request -> 'a1 list -> 'a1 list ->
      ('a1 * 'a1 reason) list -> bool **)

  let consistent same write gains0 touches0 losses0 =
    match write with
    | Remember id ->
      (&&) (names same id gains0 touches0)
        (match losses0 with
         | [] -> true
         | _ :: _ -> false)
    | Supersede (old, fresh) ->
      (&&) ((&&) (negb (same old fresh)) (names same fresh gains0 touches0))
        (removes same old (Some fresh) losses0)
    | Retract old ->
      (match gains0 with
       | [] ->
         (match touches0 with
          | [] -> removes same old None losses0
          | _ :: _ -> false)
       | _ :: _ -> false)
 end

module Support =
 struct
  (** val available : ('a1 -> bool) -> 'a1 list list -> bool **)

  let available held rules =
    Stdlib.List.exists (Stdlib.List.for_all held) rules

  (** val justified :
      ('a1 list -> 'a1 list -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1
      -> 'a1 list list -> 'a1 list -> 'a1 list -> bool **)

  let justified same prior current id rules expected reported =
    (&&)
      ((&&)
        ((&&) ((&&) (prior id) (negb (current id))) (available prior rules))
        (negb (available current rules)))
      (match reported with
       | [] -> false
       | _ :: _ -> same expected reported)
 end

module Detail =
 struct
  type kind =
  | Write
  | Withdrawal

  (** val infer :
      kind -> 'a1 list -> 'a1 list -> ('a1 * 'a1 Direct.reason) list -> 'a1
      Direct.request option **)

  let infer source g t l =
    match source with
    | Write ->
      (match l with
       | [] ->
         (match g with
          | [] ->
            (match t with
             | [] -> None
             | k :: l0 ->
               (match l0 with
                | [] -> Some (Direct.Remember k)
                | _ :: _ -> None))
          | k :: l0 ->
            (match l0 with
             | [] ->
               (match t with
                | [] -> Some (Direct.Remember k)
                | _ :: _ -> None)
             | _ :: _ -> None))
       | p :: _ ->
         let (x, r) = p in
         (match r with
          | Direct.Replacement y -> Some (Direct.Supersede (x, y))
          | Direct.Retraction _ -> None
          | Direct.Support_lost -> None
          | Direct.Other -> None))
    | Withdrawal ->
      (match l with
       | [] -> None
       | p :: _ ->
         let (x, r) = p in
         (match r with
          | Direct.Replacement _ -> None
          | Direct.Retraction _ -> Some (Direct.Retract x)
          | Direct.Support_lost -> None
          | Direct.Other -> None))

  (** val possible :
      ('a1 -> 'a1 -> bool) -> kind -> 'a1 list -> 'a1 list -> ('a1 * 'a1
      Direct.reason) list -> bool **)

  let possible same source g t l =
    match g with
    | [] ->
      (match t with
       | [] ->
         (match l with
          | [] -> true
          | _ :: _ ->
            (match infer source g t l with
             | Some r -> Direct.consistent same r g t l
             | None -> false))
       | _ :: _ ->
         (match infer source g t l with
          | Some r -> Direct.consistent same r g t l
          | None -> false))
    | _ :: _ ->
      (match infer source g t l with
       | Some r -> Direct.consistent same r g t l
       | None -> false)

  (** val prefix : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

  let prefix same =
    let rec prefix0 wanted observed =
      match wanted with
      | [] -> true
      | x :: xs ->
        (match observed with
         | [] -> false
         | y :: ys -> (&&) (same x y) (prefix0 xs ys))
    in prefix0

  (** val appended : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

  let appended same gains0 final =
    prefix same (Stdlib.List.rev gains0) (Stdlib.List.rev final)
 end
