
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



module Nat =
 struct
 end

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val agreed : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 option **)

let agreed same = function
| [] -> None
| one :: rest -> if forallb (same one) rest then Some one else None

(** val recording :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> ('a1 * 'a1 option) option **)

let recording same artists works =
  match agreed same artists with
  | Some artist -> Some (artist, (agreed same works))
  | None -> None

(** val single : 'a1 list -> 'a1 option **)

let single = function
| [] -> None
| one :: l -> (match l with
               | [] -> Some one
               | _ :: _ -> None)

type page =
| Continue
| Publish
| Omit

(** val releases : bool -> int -> int -> int -> int -> page **)

let releases consistent count total size left =
  if (||) (negb consistent) ((<) total count)
  then Omit
  else if (=) count total
       then Publish
       else if (&&) ((<) 0 size) ((<) 0 left) then Continue else Omit

(** val studio : bool -> bool -> bool -> bool **)

let studio album secondary dated =
  (&&) ((&&) album (negb secondary)) dated
