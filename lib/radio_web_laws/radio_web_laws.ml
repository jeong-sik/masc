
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

(** val only : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let only same ours = function
| [] -> false
| one :: others ->
  (match others with
   | [] -> existsb (same one) ours
   | _ :: _ -> false)

type refusal =
| Another_host
| Packed
| Not_json
| Another_site

(** val at_the_door :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool -> refusal option **)

let at_the_door same ours hosts packed =
  if only same ours hosts
  then if packed then Some Packed else None
  else Some Another_host

(** val to_change :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool -> refusal option **)

let to_change same page sites = function
| true -> if only same (page :: []) sites then None else Some Another_site
| false -> Some Not_json

(** val trusts_address : bool -> bool -> int -> int -> bool **)

let trusts_address local trusted maximum size =
  if local
  then false
  else if trusted then (&&) ((<) 0 size) ((<=) size maximum) else false

(** val recent : int -> int -> int list -> int list **)

let recent window now visits =
  filter (fun visit -> (<) now ((+) visit window)) visits

(** val one_more : int -> int -> int list -> int list option **)

let one_more most now visits =
  if (<) (length visits) most then Some (now :: visits) else None

(** val asks_again : int -> int -> int -> int list -> int list option **)

let asks_again most window now visits =
  one_more most now (recent window now visits)

type seat =
| Welcome
| Enough
| Full

(** val seat_for :
    ('a1 -> 'a1 -> bool) -> int -> int -> 'a1 -> 'a1 list -> seat **)

let seat_for same most most_each who here =
  if (<) (length here) most
  then if (<) (length (filter (same who) here)) most_each
       then Welcome
       else Enough
  else Full

(** val subscribe :
    ('a1 -> 'a1 -> bool) -> bool -> int -> int -> 'a1 -> 'a1 list -> seat **)

let subscribe same closed most most_each who here =
  if closed then Full else seat_for same most most_each who here

(** val room : int -> 'a1 list -> 'a1 list **)

let room most waiting = match waiting with
| [] -> []
| _ :: later -> if (<) (length waiting) most then waiting else later

(** val waits : int -> 'a1 list -> 'a1 -> 'a1 list **)

let waits most waiting news =
  app (room most waiting) (news :: [])

(** val span : int -> int -> (int * int) option **)

let span low high =
  if (<=) low high then Some (low, high) else None

(** val newest : int -> int **)

let newest total =
  (fun a b -> if a <= b then 0 else a - b) total (Stdlib.Int.succ 0)

(** val within : int -> int -> int -> (int * int) option **)

let within total low high =
  if (<) low total
  then span low (Stdlib.Int.min high (newest total))
  else None

(** val part : int -> int option -> int option -> (int * int) option **)

let part total low high =
  match low with
  | Some low0 ->
    (match high with
     | Some high0 -> within total low0 high0
     | None -> within total low0 (newest total))
  | None ->
    (match high with
     | Some count0 ->
       within total ((fun a b -> if a <= b then 0 else a - b) total count0)
         (newest total)
     | None -> None)

(** val piece_end : int -> int -> int -> int **)

let piece_end most low high =
  Stdlib.Int.min high
    ((+) low
      ((fun a b -> if a <= b then 0 else a - b) most (Stdlib.Int.succ 0)))

type count =
| Unspecified
| Malformed
| Negative
| Given of int

type discovery =
| No_search
| Bad_limit
| Search_for of int

(** val page_size : int -> int -> count -> int option **)

let page_size usual most = function
| Unspecified -> Some usual
| Malformed -> None
| Negative -> Some (Stdlib.Int.succ 0)
| Given amount ->
  Some (Stdlib.Int.max (Stdlib.Int.succ 0) (Stdlib.Int.min amount most))

(** val discover : int -> int -> bool -> count -> discovery **)

let discover usual most blank asked =
  if blank
  then No_search
  else (match page_size usual most asked with
        | Some n -> Search_for n
        | None -> Bad_limit)

(** val link_order : bool -> 'a1 option -> 'a1 option -> 'a1 list **)

let link_order video typed selected =
  match typed with
  | Some given ->
    (match selected with
     | Some picked ->
       if video then picked :: (given :: []) else given :: (picked :: [])
     | None -> given :: [])
  | None -> (match selected with
             | Some picked -> picked :: []
             | None -> [])

type ('song, 'link, 'word) wish =
| Our_song of 'song
| Linked of 'link
| Typed of 'word

(** val wished :
    'a1 option -> 'a2 list -> 'a3 option -> ('a1, 'a2, 'a3) wish option **)

let wished known links typed =
  match known with
  | Some picked -> Some (Our_song picked)
  | None ->
    (match links with
     | [] -> (match typed with
              | Some text -> Some (Typed text)
              | None -> None)
     | there :: _ -> Some (Linked there))

(** val is_for_now : int option -> int -> bool **)

let is_for_now asked starts =
  match asked with
  | Some shown -> (=) shown starts
  | None -> true

(** val may_read : bool -> bool -> bool **)

let may_read =
  (||)

(** val next_script : int -> int -> int option **)

let next_script size seen =
  if (<) size seen then Some (newest size) else None

(** val picture_age : int -> int -> int -> int -> int option **)

let picture_age opened completed expiry limit =
  let seen = Stdlib.Int.max opened completed in
  if (<) seen expiry
  then Some
         (Stdlib.Int.min limit
           ((fun a b -> if a <= b then 0 else a - b) expiry seen))
  else None
