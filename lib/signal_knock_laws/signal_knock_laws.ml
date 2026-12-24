
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val firstn : int -> 'a1 list -> 'a1 list **)

let firstn n =
  let rec firstn0 n0 l =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> [])
      (fun n1 -> match l with
                 | [] -> []
                 | a :: l0 -> a :: (firstn0 n1 l0))
      n0
  in firstn0 n

(** val hd : 'a1 -> 'a1 list -> 'a1 **)

let hd default = function
| [] -> default
| x :: _ -> x

(** val rev : 'a1 list -> 'a1 list **)

let rev l =
  let rec rev0 = function
  | [] -> []
  | x :: l' -> app (rev0 l') (x :: [])
  in rev0 l

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type knock = int * int

type 'peer held = ('peer * knock list) list

(** val knocks_of : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 held -> knock list **)

let knocks_of same_peer =
  let rec knocks_of0 who = function
  | [] -> []
  | p :: rest ->
    let (one, knocks) = p in
    if same_peer who one then knocks else knocks_of0 who rest
  in knocks_of0

(** val others : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 held -> 'a1 held **)

let others same_peer who h =
  filter (fun one -> negb (same_peer who (fst one))) h

(** val same_ports : int list -> int list -> bool **)

let rec same_ports one other =
  match one with
  | [] -> (match other with
           | [] -> true
           | _ :: _ -> false)
  | a :: one0 ->
    (match other with
     | [] -> false
     | b :: other0 -> (&&) ((=) a b) (same_ports one0 other0))

(** val recent : int -> int -> knock list -> knock list **)

let recent window now knocks =
  filter (fun one ->
    (<=) ((fun n m -> Stdlib.max 0 (n-m)) now (snd one)) window) knocks

(** val begun : int -> knock list -> knock list **)

let rec begun first = function
| [] -> []
| one :: older ->
  (match begun first older with
   | [] -> if (=) (fst one) first then one :: [] else []
   | k :: l -> one :: (k :: l))

(** val knocked :
    ('a1 -> 'a1 -> bool) -> int list -> int -> int -> 'a1 held -> 'a1 -> int
    -> int -> bool * 'a1 held **)

let knocked same_peer sequence window most h who port now =
  let knocks =
    firstn (length sequence) ((port,
      now) :: (recent window now (knocks_of same_peer who h)))
  in
  if same_ports (map fst knocks) (rev sequence)
  then (true, (others same_peer who h))
  else (match begun (hd 0 sequence) knocks with
        | [] -> (false, (others same_peer who h))
        | k :: l ->
          (false, (firstn most ((who, (k :: l)) :: (others same_peer who h)))))
