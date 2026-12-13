
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
 end

(** val twice : int -> int -> int **)

let twice limit n =
  if (<) ((fun x y -> if x <= y then 0 else x - y) limit n) n
  then limit
  else (+) n n

(** val hard_limit : int -> int -> int **)

let hard_limit limit soft =
  twice limit (twice limit soft)

type 'reason verdict =
| Quiet
| Wake
| Refuse of int * 'reason

(** val growing : int -> int -> int -> bool **)

let growing soft before total =
  (&&) ((<) soft total) ((<) before total)

(** val classify :
    int -> int -> int -> int -> (unit -> 'a1 option) -> 'a1 verdict **)

let classify limit soft before total unavailable =
  if growing soft before total
  then (match unavailable () with
        | Some reason ->
          let bound = hard_limit limit soft in
          if (<) bound total then Refuse (bound, reason) else Wake
        | None -> Wake)
  else Quiet

module Routing =
 struct
  type ('workspace, 'dir, 'table) registry =
    'workspace -> ('dir * 'table) option

  (** val select :
      ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a4) registry -> ('a4 -> 'a3 ->
      bool) -> 'a1 -> 'a2 -> 'a3 -> 'a4 option **)

  let select same lookup member workspace directory name =
    match lookup workspace with
    | Some p ->
      let (found, t) = p in
      if same found directory
      then if member t name then Some t else None
      else None
    | None -> None
 end

module Publication =
 struct
  type ('a, 'e) completion =
  | Returned of 'a
  | Threw of 'e

  (** val finish :
      ('a2 -> 'a2 -> 'a2) -> ('a1, 'a2) completion -> (unit, 'a2) completion
      -> ('a1, 'a2) completion **)

  let finish combine primary cleanup =
    match primary with
    | Returned a ->
      (match cleanup with
       | Returned _ -> Returned a
       | Threw e -> Threw e)
    | Threw a ->
      (match cleanup with
       | Returned _ -> Threw a
       | Threw b -> Threw (combine a b))

  type 'receipt boundary =
  | Not_written
  | Saved of 'receipt
  | Dispatched

  (** val publish : 'a1 boundary -> 'a1 boundary * 'a1 option **)

  let publish = function
  | Not_written -> (Dispatched, None)
  | Saved row -> (Dispatched, (Some row))
  | Dispatched -> (Dispatched, None)
 end

module Notices =
 struct
  type 'failure decision =
  | Log
  | Defer of 'failure list

  (** val remember : ('a1 -> bool) -> 'a1 list -> 'a1 -> 'a1 decision **)

  let remember reserved pending failure =
    if reserved failure then Defer (failure :: pending) else Log

  type 'failure delivery =
  | Complete
  | Single of 'failure
  | Multiple of 'failure list

  (** val deliver : 'a1 list -> 'a1 delivery **)

  let deliver pending =
    match Stdlib.List.rev pending with
    | [] -> Complete
    | x :: l ->
      (match l with
       | [] -> Single x
       | y :: more -> Multiple (x :: (y :: more)))
 end

module Binding =
 struct
  (** val pick : ('a1 * 'a2) option -> (unit -> 'a1) -> 'a1 * 'a2 option **)

  let pick entry offline =
    match entry with
    | Some p -> let (directory, owner) = p in (directory, (Some owner))
    | None -> ((offline ()), None)

  (** val stable :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2 option) ->
      ('a1 * 'a2 option) -> bool **)

  let stable same_dir same_owner first last =
    (&&) (same_dir (fst first) (fst last))
      (match snd first with
       | Some a ->
         (match snd last with
          | Some b -> same_owner a b
          | None -> false)
       | None -> (match snd last with
                  | Some _ -> false
                  | None -> true))
 end

module Revision =
 struct
  type 'a edit =
  | Preserve of 'a
  | Replace of (int -> 'a)

  type 'a action =
  | Unchanged of 'a
  | Save of 'a
  | Exhausted

  (** val plan : int -> int -> 'a1 edit -> 'a1 action **)

  let plan limit prior = function
  | Preserve row -> Unchanged row
  | Replace make ->
    if (<) prior limit then Save (make (Stdlib.Int.succ prior)) else Exhausted
 end

module Payload =
 struct
  (** val plus : int -> int -> int -> int **)

  let plus limit a b =
    if (<=) ((fun x y -> if x <= y then 0 else x - y) limit a) b
    then limit
    else (+) a b

  (** val join : int -> int option -> int option -> int option **)

  let join limit left right =
    match left with
    | Some n ->
      (match right with
       | Some m -> Some (plus limit (plus limit n (Stdlib.Int.succ 0)) m)
       | None -> left)
    | None -> right

  (** val bytes : int option -> int **)

  let bytes = function
  | Some n -> n
  | None -> 0

  (** val retained : int -> int option -> bool **)

  let retained soft = function
  | Some n -> (<) soft n
  | None -> true
 end

module Crossing =
 struct
  (** val revisit : int -> int -> int -> bool **)

  let revisit soft before proposal =
    (&&) ((<) before proposal) ((<=) proposal soft)

  (** val confirm :
      int -> int -> int -> (unit -> (int * 'a1) option) -> 'a1 option **)

  let confirm soft before proposal read =
    if revisit soft before proposal
    then (match read () with
          | Some p ->
            let (total, result) = p in
            if (<) soft total then Some result else None
          | None -> None)
    else None
 end

module Replacement =
 struct
  type stage =
  | Preparing
  | Replacing
  | Refused
  | Installed of int

  type observation =
  | Enter
  | Before_rename
  | Renamed of int

  (** val step : stage -> observation -> stage **)

  let step s event =
    match s with
    | Preparing ->
      (match event with
       | Enter -> Replacing
       | Before_rename -> s
       | Renamed _ -> s)
    | Replacing ->
      (match event with
       | Enter -> s
       | Before_rename -> Refused
       | Renamed n -> Installed n)
    | Refused -> s
    | Installed _ -> s

  type evidence =
  | Pre
  | Unknown
  | Post of int

  (** val classify : stage -> evidence **)

  let classify = function
  | Preparing -> Pre
  | Replacing -> Unknown
  | Refused -> Pre
  | Installed n -> Post n

  (** val publication : stage -> int Publication.boundary **)

  let publication s =
    match classify s with
    | Pre -> Publication.Not_written
    | Unknown -> Publication.Not_written
    | Post n -> Publication.Saved n
 end
