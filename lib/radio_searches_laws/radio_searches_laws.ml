
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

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

(** val firstn : int -> 'a1 list -> 'a1 list **)

let firstn n =
  let rec firstn0 n0 l =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> [])
      (fun n1 -> match l with
                 | [] -> []
                 | a :: l0 -> a :: (firstn0 n1 l0))
      n0
  in firstn0 n

(** val concat : 'a1 list list -> 'a1 list **)

let concat l =
  let rec concat0 = function
  | [] -> []
  | x :: l1 -> app x (concat0 l1)
  in concat0 l

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type 'service known = { kn_from : 'service; kn_typed : bool; kn_rests : bool }

type 'service wanted =
| From_all
| From_one of 'service

(** val by_name : bool -> 'a1 known list -> bool **)

let by_name parted songs =
  (||) parted (existsb (fun song -> song.kn_typed) songs)

(** val offers : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 known -> bool **)

let offers same named place song =
  (&&) (same place song.kn_from)
    ((&&) (negb song.kn_rests) ((||) (negb named) song.kn_typed))

(** val offered :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 known list -> int **)

let offered same named place songs =
  length (filter (fun song -> offers same named place song) songs)

(** val is_asked :
    ('a1 -> 'a1 -> bool) -> bool -> int -> 'a1 known list -> 'a1 wanted ->
    'a1 -> bool **)

let is_asked same parted most songs want place =
  match want with
  | From_all ->
    (<) (offered same (by_name parted songs) place songs) (Stdlib.Int.succ 0)
  | From_one one ->
    (&&) (same one place) ((<) (offered same false place songs) most)

(** val asked :
    ('a1 -> 'a1 -> bool) -> bool -> int -> 'a1 known list -> 'a1 wanted ->
    'a1 list -> 'a1 list **)

let asked same parted most songs want places =
  filter (fun place -> is_asked same parted most songs want place) places

(** val distinct : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list **)

let rec distinct same = function
| [] -> []
| x :: rest -> x :: (filter (fun y -> negb (same x y)) (distinct same rest))

(** val listed :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> 'a1 list -> 'a1 list **)

let listed same most own more =
  firstn most (distinct same (app own more))

type ('recording, 'song) found = { fo_song : 'song;
                                   fo_recording : 'recording option }

(** val together :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found -> bool **)

let together same a b =
  match a.fo_recording with
  | Some x -> (match b.fo_recording with
               | Some y -> same x y
               | None -> false)
  | None -> false

(** val belongs :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list -> bool **)

let belongs same x = function
| [] -> false
| one :: _ -> together same x one

(** val with_it :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
    ('a1, 'a2) found list **)

let with_it same x later =
  concat (filter (fun choice -> belongs same x choice) later)

(** val without_it :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
    ('a1, 'a2) found list list **)

let without_it same x later =
  filter (fun choice -> negb (belongs same x choice)) later

(** val joined :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found -> ('a1, 'a2) found list list ->
    ('a1, 'a2) found list list **)

let joined same x later =
  (x :: (with_it same x later)) :: (without_it same x later)

(** val choices :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) found list -> ('a1, 'a2) found list
    list **)

let rec choices same = function
| [] -> []
| x :: rest -> joined same x (choices same rest)

(** val first_known : ('a1 -> 'a2 option) -> 'a1 list -> 'a2 option **)

let rec first_known read = function
| [] -> None
| x :: rest ->
  (match read x with
   | Some b -> Some b
   | None -> first_known read rest)

(** val chart_page : bool -> bool -> int -> int -> bool **)

let chart_page same_store dated size bound =
  (&&) ((&&) ((&&) same_store dated) ((<) 0 size)) ((<=) size bound)

(** val chart_song : bool -> bool -> bool **)

let chart_song =
  (&&)

(** val numbered : int -> 'a1 list -> (int * 'a1) list **)

let rec numbered place = function
| [] -> []
| item :: tail -> (place, item) :: (numbered (Stdlib.Int.succ place) tail)

(** val candidates : bool -> 'a1 list -> 'a1 list **)

let candidates pair songs =
  firstn
    (if pair
     then Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
            (Stdlib.Int.succ (Stdlib.Int.succ 0)))))
     else Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
            (Stdlib.Int.succ 0)))))
    songs

(** val alternating : 'a1 list -> 'a1 list -> 'a1 list **)

let rec alternating first second =
  match first with
  | [] -> second
  | x :: xs ->
    (match second with
     | [] -> first
     | y :: ys -> x :: (y :: (alternating xs ys)))

(** val unchanged : bool -> bool -> bool -> bool -> bool -> bool **)

let unchanged identity artist title duration file =
  (&&) ((&&) ((&&) ((&&) identity artist) title) duration) file

(** val same_queue : bool -> bool -> bool **)

let same_queue specified equal =
  (||) (negb specified) equal
