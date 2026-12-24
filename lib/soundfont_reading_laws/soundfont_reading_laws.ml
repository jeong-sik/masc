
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

type comparison =
| Eq
| Lt
| Gt

module Coq__1 = struct
 (** val add : int -> int -> int **)

 let rec add = (+)
end
include Coq__1

module Pos =
 struct
  (** val succ : int -> int **)

  let rec succ x =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p -> (fun p->2*p) (succ p))
      (fun p -> (fun p->1+2*p) p)
      (fun _ -> (fun p->2*p) 1)
      x

  (** val add : int -> int -> int **)

  let rec add x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->2*p) (add_carry p q))
        (fun q -> (fun p->1+2*p) (add p q))
        (fun _ -> (fun p->2*p) (succ p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->1+2*p) (add p q))
        (fun q -> (fun p->2*p) (add p q))
        (fun _ -> (fun p->1+2*p) p)
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->2*p) (succ q))
        (fun q -> (fun p->1+2*p) q)
        (fun _ -> (fun p->2*p) 1)
        y)
      x

  (** val add_carry : int -> int -> int **)

  and add_carry x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->1+2*p) (add_carry p q))
        (fun q -> (fun p->2*p) (add_carry p q))
        (fun _ -> (fun p->1+2*p) (succ p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->2*p) (add_carry p q))
        (fun q -> (fun p->1+2*p) (add p q))
        (fun _ -> (fun p->2*p) (succ p))
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->1+2*p) (succ q))
        (fun q -> (fun p->2*p) (succ q))
        (fun _ -> (fun p->1+2*p) 1)
        y)
      x

  (** val pred_double : int -> int **)

  let rec pred_double x =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p -> (fun p->1+2*p) ((fun p->2*p) p))
      (fun p -> (fun p->1+2*p) (pred_double p))
      (fun _ -> 1)
      x

  type mask =
  | IsNul
  | IsPos of int
  | IsNeg

  (** val succ_double_mask : mask -> mask **)

  let succ_double_mask = function
  | IsNul -> IsPos 1
  | IsPos p -> IsPos ((fun p->1+2*p) p)
  | IsNeg -> IsNeg

  (** val double_mask : mask -> mask **)

  let double_mask = function
  | IsNul -> IsNul
  | IsPos p -> IsPos ((fun p->2*p) p)
  | IsNeg -> IsNeg

  (** val double_pred_mask : int -> mask **)

  let double_pred_mask x =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p -> IsPos ((fun p->2*p) ((fun p->2*p) p)))
      (fun p -> IsPos ((fun p->2*p) (pred_double p)))
      (fun _ -> IsNul)
      x

  (** val sub_mask : int -> int -> mask **)

  let rec sub_mask x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> double_mask (sub_mask p q))
        (fun q -> succ_double_mask (sub_mask p q))
        (fun _ -> IsPos ((fun p->2*p) p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> succ_double_mask (sub_mask_carry p q))
        (fun q -> double_mask (sub_mask p q))
        (fun _ -> IsPos (pred_double p))
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun _ -> IsNeg)
        (fun _ -> IsNeg)
        (fun _ -> IsNul)
        y)
      x

  (** val sub_mask_carry : int -> int -> mask **)

  and sub_mask_carry x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> succ_double_mask (sub_mask_carry p q))
        (fun q -> double_mask (sub_mask p q))
        (fun _ -> IsPos (pred_double p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> double_mask (sub_mask_carry p q))
        (fun q -> succ_double_mask (sub_mask_carry p q))
        (fun _ -> double_pred_mask p)
        y)
      (fun _ -> IsNeg)
      x

  (** val mul : int -> int -> int **)

  let rec mul x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p -> add y ((fun p->2*p) (mul p y)))
      (fun p -> (fun p->2*p) (mul p y))
      (fun _ -> y)
      x

  (** val compare_cont : comparison -> int -> int -> comparison **)

  let rec compare_cont r x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> compare_cont r p q)
        (fun q -> compare_cont Gt p q)
        (fun _ -> Gt)
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> compare_cont Lt p q)
        (fun q -> compare_cont r p q)
        (fun _ -> Gt)
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun _ -> Lt)
        (fun _ -> Lt)
        (fun _ -> r)
        y)
      x

  (** val compare : int -> int -> comparison **)

  let compare =
    compare_cont Eq

  (** val eqb : int -> int -> bool **)

  let rec eqb p q =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p0 ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q0 -> eqb p0 q0)
        (fun _ -> false)
        (fun _ -> false)
        q)
      (fun p0 ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun _ -> false)
        (fun q0 -> eqb p0 q0)
        (fun _ -> false)
        q)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun _ -> false)
        (fun _ -> false)
        (fun _ -> true)
        q)
      p

  (** val iter_op : ('a1 -> 'a1 -> 'a1) -> int -> 'a1 -> 'a1 **)

  let iter_op op =
    let rec iter p a =
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun p0 -> op a (iter p0 (op a a)))
        (fun p0 -> iter p0 (op a a))
        (fun _ -> a)
        p
    in iter

  (** val to_nat : int -> int **)

  let to_nat x =
    iter_op Coq__1.add x (Stdlib.Int.succ 0)

  (** val of_succ_nat : int -> int **)

  let rec of_succ_nat n0 =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> 1)
      (fun x -> succ (of_succ_nat x))
      n0
 end

module Coq_Pos =
 struct
  (** val succ : int -> int **)

  let rec succ = Stdlib.Int.succ

  (** val add : int -> int -> int **)

  let rec add = (+)

  (** val add_carry : int -> int -> int **)

  and add_carry x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->1+2*p) (add_carry p q))
        (fun q -> (fun p->2*p) (add_carry p q))
        (fun _ -> (fun p->1+2*p) (succ p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->2*p) (add_carry p q))
        (fun q -> (fun p->1+2*p) (add p q))
        (fun _ -> (fun p->2*p) (succ p))
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (fun p->1+2*p) (succ q))
        (fun q -> (fun p->2*p) (succ q))
        (fun _ -> (fun p->1+2*p) 1)
        y)
      x

  (** val mul : int -> int -> int **)

  let rec mul = ( * )
 end

module N =
 struct
  (** val succ_double : int -> int **)

  let succ_double x =
    (fun f0 fp n -> if n=0 then f0 () else fp n)
      (fun _ -> 1)
      (fun p -> ((fun p->1+2*p) p))
      x

  (** val double : int -> int **)

  let double n0 =
    (fun f0 fp n -> if n=0 then f0 () else fp n)
      (fun _ -> 0)
      (fun p -> ((fun p->2*p) p))
      n0

  (** val sub : int -> int -> int **)

  let sub = fun n m -> Stdlib.Int.max 0 (n-m)

  (** val compare : int -> int -> comparison **)

  let compare = fun x y -> if x=y then Eq else if x<y then Lt else Gt

  (** val leb : int -> int -> bool **)

  let leb x y =
    match compare x y with
    | Eq -> true
    | Lt -> true
    | Gt -> false

  (** val pos_div_eucl : int -> int -> int * int **)

  let rec pos_div_eucl a b =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun a' ->
      let (q, r) = pos_div_eucl a' b in
      let r' = succ_double r in
      if leb b r' then ((succ_double q), (sub r' b)) else ((double q), r'))
      (fun a' ->
      let (q, r) = pos_div_eucl a' b in
      let r' = double r in
      if leb b r' then ((succ_double q), (sub r' b)) else ((double q), r'))
      (fun _ ->
      (fun f0 fp n -> if n=0 then f0 () else fp n)
        (fun _ -> (0, 1))
        (fun p ->
        (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
          (fun _ -> (0, 1))
          (fun _ -> (0, 1))
          (fun _ -> (1, 0))
          p)
        b)
      a

  (** val add : int -> int -> int **)

  let add = (+)

  (** val mul : int -> int -> int **)

  let mul = ( * )

  (** val eqb : int -> int -> bool **)

  let eqb n0 m =
    (fun f0 fp n -> if n=0 then f0 () else fp n)
      (fun _ ->
      (fun f0 fp n -> if n=0 then f0 () else fp n)
        (fun _ -> true)
        (fun _ -> false)
        m)
      (fun p ->
      (fun f0 fp n -> if n=0 then f0 () else fp n)
        (fun _ -> false)
        (fun q -> Pos.eqb p q)
        m)
      n0

  (** val ltb : int -> int -> bool **)

  let ltb x y =
    match compare x y with
    | Eq -> false
    | Lt -> true
    | Gt -> false

  (** val min : int -> int -> int **)

  let min = Stdlib.min

  (** val max : int -> int -> int **)

  let max = Stdlib.max

  (** val div_eucl : int -> int -> int * int **)

  let div_eucl a b =
    (fun f0 fp n -> if n=0 then f0 () else fp n)
      (fun _ -> (0, 0))
      (fun na ->
      (fun f0 fp n -> if n=0 then f0 () else fp n)
        (fun _ -> (0, a))
        (fun _ -> pos_div_eucl na b)
        b)
      a

  (** val div : int -> int -> int **)

  let div = fun a b -> if b=0 then 0 else a/b

  (** val modulo : int -> int -> int **)

  let modulo = fun a b -> if b=0 then a else a mod b

  (** val to_nat : int -> int **)

  let to_nat a =
    (fun f0 fp n -> if n=0 then f0 () else fp n)
      (fun _ -> 0)
      (fun p -> Pos.to_nat p)
      a

  (** val of_nat : int -> int **)

  let of_nat n0 =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> 0)
      (fun n' -> (Pos.of_succ_nat n'))
      n0
 end

module Z =
 struct
  (** val double : int -> int **)

  let double x =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ -> 0)
      (fun p -> ((fun p->2*p) p))
      (fun p -> (~-) ((fun p->2*p) p))
      x

  (** val succ_double : int -> int **)

  let succ_double x =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ -> 1)
      (fun p -> ((fun p->1+2*p) p))
      (fun p -> (~-) (Pos.pred_double p))
      x

  (** val pred_double : int -> int **)

  let pred_double x =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ -> (~-) 1)
      (fun p -> (Pos.pred_double p))
      (fun p -> (~-) ((fun p->1+2*p) p))
      x

  (** val pos_sub : int -> int -> int **)

  let rec pos_sub x y =
    (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> double (pos_sub p q))
        (fun q -> succ_double (pos_sub p q))
        (fun _ -> ((fun p->2*p) p))
        y)
      (fun p ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> pred_double (pos_sub p q))
        (fun q -> double (pos_sub p q))
        (fun _ -> (Pos.pred_double p))
        y)
      (fun _ ->
      (fun f2p1 f2p f1 p ->
  if p<=1 then f1 () else if p mod 2 = 0 then f2p (p/2) else f2p1 (p/2))
        (fun q -> (~-) ((fun p->2*p) q))
        (fun q -> (~-) (Pos.pred_double q))
        (fun _ -> 0)
        y)
      x

  (** val add : int -> int -> int **)

  let add = (+)

  (** val opp : int -> int **)

  let opp = (~-)

  (** val sub : int -> int -> int **)

  let sub = (-)

  (** val mul : int -> int -> int **)

  let mul = ( * )

  (** val compare : int -> int -> comparison **)

  let compare = fun x y -> if x=y then Eq else if x<y then Lt else Gt

  (** val leb : int -> int -> bool **)

  let leb x y =
    match compare x y with
    | Eq -> true
    | Lt -> true
    | Gt -> false

  (** val ltb : int -> int -> bool **)

  let ltb x y =
    match compare x y with
    | Eq -> false
    | Lt -> true
    | Gt -> false

  (** val max : int -> int -> int **)

  let max = Stdlib.max

  (** val min : int -> int -> int **)

  let min = Stdlib.min

  (** val of_N : int -> int **)

  let of_N = fun p -> p

  (** val to_N : int -> int **)

  let to_N z0 =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ -> 0)
      (fun p -> p)
      (fun _ -> 0)
      z0
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val seq : int -> int -> int list **)

let rec seq start len =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> [])
    (fun len0 -> start :: (seq (Stdlib.Int.succ start) len0))
    len

(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val fold_left : ('a1 -> 'a2 -> 'a1) -> 'a2 list -> 'a1 -> 'a1 **)

let fold_left f =
  let rec fold_left0 l a0 =
    match l with
    | [] -> a0
    | b :: l0 -> fold_left0 l0 (f a0 b)
  in fold_left0

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type table =
| Sdta
| Pdta
| Smpl
| Shdr
| Inst
| Ibag
| Igen
| Imod
| Phdr
| Pbag
| Pgen
| Pmod

type refusal =
| Not_a_font
| Too_large
| Cut_short
| Lacks of table
| Breaks of table
| Compressed

type 'a answer =
| Takes of 'a
| Refuses of refusal

(** val and_then : 'a1 answer -> ('a1 -> 'a2 answer) -> 'a2 answer **)

let and_then a f =
  match a with
  | Takes a0 -> f a0
  | Refuses r -> Refuses r

(** val or_refuse : refusal -> 'a1 option -> 'a1 answer **)

let or_refuse r = function
| Some a0 -> Takes a0
| None -> Refuses r

type span = { from : int; till : int }

type header = { begins : int; ends : int; turns_from : int; turns_at : 
                int; speed : int; root : int; tuning : int; kind : int }

type mover = { source : int; target : int; amount : int; scaled_by : 
               int; transform : int }

type zone = { settings : (int * int) list; movers : mover list }

type zones = { for_all : zone list; single : (int * zone) list }

type preset = { bank : int; program : int; parts : zones }

type font = { sound_at : int; sound_size : int; headers : header list;
              instruments : zones list; presets : preset list }

(** val byte_size : int **)

let byte_size =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))))))

(** val word_size : int **)

let word_size =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) 1))))))))))))))))

(** val half_word : int **)

let half_word =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))))))

(** val half_byte : int **)

let half_byte =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))

(** val signed : int -> int **)

let signed v =
  if N.ltb v half_word
  then Z.of_N v
  else Z.sub (Z.of_N v) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) 1))))))))))))))))

(** val signed_byte : int -> int **)

let signed_byte v =
  if N.ltb v half_byte
  then Z.of_N v
  else Z.sub (Z.of_N v) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
         ((fun p->2*p) 1))))))))

(** val too_large : int **)

let too_large =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    1))))))))))))))))))))))))))))))

(** val most_upper : int **)

let most_upper =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))))))))))))

(** val riff : int * int **)

let riff =
  (((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) 1)))))))))))))))

(** val sfbk : int * int **)

let sfbk =
  (((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val list_name : int * int **)

let list_name =
  (((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))))))))))))))

(** val sdta : int * int **)

let sdta =
  (((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val pdta : int * int **)

let pdta =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val smpl : int * int **)

let smpl =
  (((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val shdr : int * int **)

let shdr =
  (((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val inst : int * int **)

let inst =
  (((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val ibag : int * int **)

let ibag =
  (((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))), ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val igen : int * int **)

let igen =
  (((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))))

(** val imod : int * int **)

let imod =
  (((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val phdr : int * int **)

let phdr =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))))))))))))))

(** val pbag : int * int **)

let pbag =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))), ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val pgen : int * int **)

let pgen =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))))

(** val pmod : int * int **)

let pmod =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))))))))))))))

(** val written : table -> int * int **)

let written = function
| Sdta -> sdta
| Pdta -> pdta
| Smpl -> smpl
| Shdr -> shdr
| Inst -> inst
| Ibag -> ibag
| Igen -> igen
| Imod -> imod
| Phdr -> phdr
| Pbag -> pbag
| Pgen -> pgen
| Pmod -> pmod

(** val start_fine : int **)

let start_fine =
  0

(** val end_fine : int **)

let end_fine =
  1

(** val turn_from_fine : int **)

let turn_from_fine =
  ((fun p->2*p) 1)

(** val turn_at_fine : int **)

let turn_at_fine =
  ((fun p->1+2*p) 1)

(** val start_coarse : int **)

let start_coarse =
  ((fun p->2*p) ((fun p->2*p) 1))

(** val end_coarse : int **)

let end_coarse =
  ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))

(** val names_instrument : int **)

let names_instrument =
  ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))

(** val key_range : int **)

let key_range =
  ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))

(** val velocity_range : int **)

let velocity_range =
  ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))

(** val turn_from_coarse : int **)

let turn_from_coarse =
  ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))

(** val turn_at_coarse : int **)

let turn_at_coarse =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))

(** val names_recording : int **)

let names_recording =
  ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))

(** val turning : int **)

let turning =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))

(** val names_class : int **)

let names_class =
  ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))

(** val fixed_root : int **)

let fixed_root =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))

(** val all_settings : int **)

let all_settings =
  ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))))

(** val setting_numbers : int list **)

let setting_numbers =
  map N.of_nat (seq 0 (N.to_nat all_settings))

(** val unsaid : (int * int) list **)

let unsaid =
  (((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))), ((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))), ((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))), ((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))), ((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))), ((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))), ((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))), ((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))), ((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), ((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))), ((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), ((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))), ((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))), ((~-) 1)) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1))))),
    ((~-) 1)) :: ((((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1))))), ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) 1))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1))))),
    ((~-) 1)) :: []))))))))))))))))

(** val limits : (int * (int * int)) list **)

let limits =
  (((fun p->1+2*p) ((fun p->2*p) 1)), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) 1)), (((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1))))))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) 1)),
    (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1))), (((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    1))))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))),
    (0, ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) 1))),
    (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1))),
    (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))), (((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))))))),
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))), (((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))),
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))))) :: ((((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))))))))))))), ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))),
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))),
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))), (0, ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) 1))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1)))), (((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))), (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))) :: ((((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))), (((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))))))))) :: ((((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))), (((~-)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))))))), ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1)))))))))))))) :: ((((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), (0, ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))))))))) :: ((((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1)))))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))))))) :: ((((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))),
    (((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) 1))))))))))), ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))) :: ((((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) 1))))))))))), ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))))))))) :: ((((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1))))), (((~-) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) 1))))))),
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1)))))))) :: []))))))))))))))))))))))))))))

(** val instrument_only : int list **)

let instrument_only =
  0 :: (1 :: (((fun p->2*p) 1) :: (((fun p->1+2*p) 1) :: (((fun p->2*p)
    ((fun p->2*p) 1)) :: (((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    1))) :: (((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1))))) :: (((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) 1))))) :: (((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1))))) :: (((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1))))) :: (((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1))))) :: (((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1))))) :: (((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1))))) :: (((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    1))))) :: (((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) 1))))) :: []))))))))))))))

(** val always_there : mover list **)

let always_there =
  let moves0 = fun source0 target0 amount0 -> { source = source0; target =
    target0; amount = amount0; scaled_by = 0; transform = 0 }
  in
  (moves0 ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))))))))) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1))))) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))) :: ((moves0 ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      1))))))))))
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p) 1)))))
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      1)))))))))) :: (
  (moves0 ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p)
    ((fun p->2*p) 1)))))))))) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1))))) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))) :: ((moves0 ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      1)))))))))
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->2*p) 1))))
                                                      ((fun p->2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      ((fun p->1+2*p)
                                                      1))))))))) :: (
  (moves0 ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1))) ((fun p->2*p)
    ((fun p->1+2*p) 1)) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->1+2*p) 1)))))) :: ((moves0 ((fun p->1+2*p)
                                                ((fun p->2*p) ((fun p->2*p)
                                                ((fun p->2*p) ((fun p->2*p)
                                                ((fun p->2*p) ((fun p->2*p)
                                                1))))))) ((fun p->2*p)
                                                ((fun p->1+2*p) 1))
                                                ((fun p->2*p) ((fun p->1+2*p)
                                                ((fun p->2*p) ((fun p->2*p)
                                                ((fun p->1+2*p) 1)))))) :: (
  (moves0 ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p)
    ((fun p->1+2*p) ((fun p->2*p) ((fun p->1+2*p) 1))))))) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1)))) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->1+2*p) 1)))))))) :: ((moves0 ((fun p->1+2*p) ((fun p->2*p)
                                    ((fun p->1+2*p) ((fun p->1+2*p)
                                    ((fun p->1+2*p) ((fun p->2*p)
                                    ((fun p->1+2*p) 1))))))) ((fun p->1+2*p)
                                    ((fun p->1+2*p) ((fun p->1+2*p) 1)))
                                    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
                                    ((fun p->1+2*p) ((fun p->2*p)
                                    ((fun p->2*p) ((fun p->1+2*p) 1)))))))) :: [])))))))

(** val entry : 'a1 list -> int -> 'a1 option **)

let rec entry l i =
  match l with
  | [] -> None
  | x :: rest -> if N.eqb i 0 then Some x else entry rest (N.sub i 1)

(** val look : int -> (int * 'a1) list -> 'a1 option **)

let rec look i = function
| [] -> None
| p :: rest -> let (k, v) = p in if N.eqb i k then Some v else look i rest

(** val collect :
    (int -> 'a1 option) -> int -> int -> 'a1 list -> 'a1 list option **)

let rec collect f steps i got =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> Some (rev_append got []))
    (fun steps0 ->
    match f i with
    | Some a -> collect f steps0 (N.add i 1) (a :: got)
    | None -> None)
    steps

(** val each : (int -> 'a1 option) -> int -> int -> 'a1 list option **)

let each f first0 last0 =
  collect f (N.to_nat (N.sub last0 first0)) first0 []

(** val said : int -> (int * int) list -> int option **)

let rec said g = function
| [] -> None
| p :: rest ->
  let (k, v) = p in
  (match said g rest with
   | Some later -> Some later
   | None -> if N.eqb g k then Some v else None)

(** val word : (int -> int option) -> int -> int option **)

let word byte i =
  match byte i with
  | Some a ->
    (match byte (N.add i 1) with
     | Some b -> Some (N.add a (N.mul byte_size b))
     | None -> None)
  | None -> None

(** val number : (int -> int option) -> int -> int option **)

let number byte i =
  match word byte i with
  | Some a ->
    (match word byte (N.add i ((fun p->2*p) 1)) with
     | Some b ->
       if N.ltb b most_upper then Some (N.add a (N.mul word_size b)) else None
     | None -> None)
  | None -> None

(** val is_named : (int -> int option) -> (int * int) -> int -> bool **)

let is_named byte name i =
  match word byte i with
  | Some a ->
    (match word byte (N.add i ((fun p->2*p) 1)) with
     | Some b -> (&&) (N.eqb a (fst name)) (N.eqb b (snd name))
     | None -> false)
  | None -> false

(** val find_chunk :
    (int -> int option) -> int -> (int -> bool) -> int -> int -> span option **)

let find_chunk byte =
  let rec find_chunk0 steps wanted i last0 =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> None)
      (fun steps0 ->
      match number byte (N.add i ((fun p->2*p) ((fun p->2*p) 1))) with
      | Some length0 ->
        let body = N.add i ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))) in
        let past = N.add body length0 in
        if N.ltb last0 past
        then None
        else if wanted i
             then Some { from = body; till = past }
             else find_chunk0 steps0 wanted
                    (N.add past (N.modulo length0 ((fun p->2*p) 1))) last0
      | None -> None)
      steps
  in find_chunk0

(** val find_in :
    (int -> int option) -> (int -> bool) -> span -> span option **)

let find_in byte wanted s =
  find_chunk byte
    (N.to_nat
      (N.div (N.sub s.till s.from) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
        1)))))
    wanted s.from s.till

(** val chunk : (int -> int option) -> table -> span -> span answer **)

let chunk byte t s =
  or_refuse (Lacks t) (find_in byte (is_named byte (written t)) s)

(** val chapter : (int -> int option) -> table -> span -> span answer **)

let chapter byte t s =
  and_then
    (or_refuse (Lacks t)
      (find_in byte (fun i ->
        (&&) (is_named byte list_name i)
          (is_named byte (written t)
            (N.add i ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1))))))
        s))
    (fun c ->
    if N.leb (N.add c.from ((fun p->2*p) ((fun p->2*p) 1))) c.till
    then Takes { from = (N.add c.from ((fun p->2*p) ((fun p->2*p) 1)));
           till = c.till }
    else Refuses (Breaks t))

(** val record_at : int -> span -> int -> int option **)

let record_at length0 s i =
  if N.leb (N.add (N.add s.from (N.mul length0 i)) length0) s.till
  then Some (N.add s.from (N.mul length0 i))
  else None

(** val count : int -> span -> int **)

let count length0 s =
  N.div (N.sub s.till s.from) length0

(** val header_length : int **)

let header_length =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p)
    1)))))

(** val instrument_length : int **)

let instrument_length =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) 1))))

(** val preset_length : int **)

let preset_length =
  ((fun p->2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->2*p) ((fun p->2*p)
    1)))))

(** val name_length : int **)

let name_length =
  ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) 1))))

(** val header_at : (int -> int option) -> span -> int -> header option **)

let header_at byte s i =
  match record_at header_length s i with
  | Some start ->
    let i0 = N.add start name_length in
    (match number byte i0 with
     | Some a ->
       (match number byte (N.add i0 ((fun p->2*p) ((fun p->2*p) 1))) with
        | Some b ->
          (match number byte
                   (N.add i0 ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1)))) with
           | Some c ->
             (match number byte
                      (N.add i0 ((fun p->2*p) ((fun p->2*p) ((fun p->1+2*p)
                        1)))) with
              | Some d ->
                (match number byte
                         (N.add i0 ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
                           ((fun p->2*p) 1))))) with
                 | Some e ->
                   (match byte
                            (N.add i0 ((fun p->2*p) ((fun p->2*p)
                              ((fun p->1+2*p) ((fun p->2*p) 1))))) with
                    | Some f ->
                      (match byte
                               (N.add i0 ((fun p->1+2*p) ((fun p->2*p)
                                 ((fun p->1+2*p) ((fun p->2*p) 1))))) with
                       | Some g ->
                         (match word byte
                                  (N.add i0 ((fun p->2*p) ((fun p->2*p)
                                    ((fun p->2*p) ((fun p->1+2*p) 1))))) with
                          | Some h ->
                            Some { begins = a; ends = b; turns_from = c;
                              turns_at = d; speed = e; root = f; tuning =
                              (signed_byte g); kind = h }
                          | None -> None)
                       | None -> None)
                    | None -> None)
                 | None -> None)
              | None -> None)
           | None -> None)
        | None -> None)
     | None -> None)
  | None -> None

(** val setting_at :
    (int -> int option) -> span -> int -> (int * int) option **)

let setting_at byte s i =
  match record_at ((fun p->2*p) ((fun p->2*p) 1)) s i with
  | Some i0 ->
    (match word byte i0 with
     | Some g ->
       (match word byte (N.add i0 ((fun p->2*p) 1)) with
        | Some v -> Some (g, v)
        | None -> None)
     | None -> None)
  | None -> None

(** val mover_at : (int -> int option) -> span -> int -> mover option **)

let mover_at byte s i =
  match record_at ((fun p->2*p) ((fun p->1+2*p) ((fun p->2*p) 1))) s i with
  | Some i0 ->
    (match word byte i0 with
     | Some a ->
       (match word byte (N.add i0 ((fun p->2*p) 1)) with
        | Some b ->
          (match word byte (N.add i0 ((fun p->2*p) ((fun p->2*p) 1))) with
           | Some c ->
             (match word byte (N.add i0 ((fun p->2*p) ((fun p->1+2*p) 1))) with
              | Some d ->
                (match word byte
                         (N.add i0 ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
                           1)))) with
                 | Some e ->
                   Some { source = a; target = b; amount = (signed c);
                     scaled_by = d; transform = e }
                 | None -> None)
              | None -> None)
           | None -> None)
        | None -> None)
     | None -> None)
  | None -> None

(** val zone_at :
    (int -> int option) -> span -> span -> span -> int -> zone option **)

let zone_at byte bags gens mods i =
  match setting_at byte bags i with
  | Some p ->
    let (g, m) = p in
    (match setting_at byte bags (N.add i 1) with
     | Some p0 ->
       let (g', m') = p0 in
       (match each (setting_at byte gens) g g' with
        | Some s ->
          (match each (mover_at byte mods) m m' with
           | Some l -> Some { settings = s; movers = l }
           | None -> None)
        | None -> None)
     | None -> None)
  | None -> None

(** val zones_of : int -> zone list -> zones **)

let zones_of names l =
  { for_all =
    (match l with
     | [] -> []
     | z0 :: _ ->
       (match said names z0.settings with
        | Some _ -> []
        | None -> z0 :: []));
    single =
    (flat_map (fun z0 ->
      match said names z0.settings with
      | Some i -> (i, z0) :: []
      | None -> []) l) }

(** val zones_at :
    (int -> int option) -> span -> span -> span -> int -> int -> int -> int
    -> zones option **)

let zones_at byte bags gens mods names things first0 last0 =
  match each (zone_at byte bags gens mods) first0 last0 with
  | Some l ->
    let z0 = zones_of names l in
    if forallb (fun p -> N.ltb (fst p) things) z0.single
    then Some z0
    else None
  | None -> None

(** val instrument_at :
    (int -> int option) -> span -> span -> span -> span -> int -> int ->
    zones option **)

let instrument_at byte s bags gens mods recordings0 i =
  match record_at instrument_length s i with
  | Some a ->
    (match record_at instrument_length s (N.add i 1) with
     | Some b ->
       (match word byte (N.add a name_length) with
        | Some first0 ->
          (match word byte (N.add b name_length) with
           | Some last0 ->
             zones_at byte bags gens mods names_recording recordings0 first0
               last0
           | None -> None)
        | None -> None)
     | None -> None)
  | None -> None

(** val preset_at :
    (int -> int option) -> span -> span -> span -> span -> int -> int ->
    preset option **)

let preset_at byte s bags gens mods instruments0 i =
  match record_at preset_length s i with
  | Some a ->
    (match record_at preset_length s (N.add i 1) with
     | Some b ->
       (match word byte (N.add a name_length) with
        | Some p ->
          (match word byte (N.add (N.add a name_length) ((fun p->2*p) 1)) with
           | Some k ->
             (match word byte
                      (N.add (N.add a name_length) ((fun p->2*p)
                        ((fun p->2*p) 1))) with
              | Some first0 ->
                (match word byte
                         (N.add (N.add b name_length) ((fun p->2*p)
                           ((fun p->2*p) 1))) with
                 | Some last0 ->
                   (match zones_at byte bags gens mods names_instrument
                            instruments0 first0 last0 with
                    | Some z0 -> Some { bank = k; program = p; parts = z0 }
                    | None -> None)
                 | None -> None)
              | None -> None)
           | None -> None)
        | None -> None)
     | None -> None)
  | None -> None

(** val is_compressed : header -> bool **)

let is_compressed h =
  N.eqb
    (N.modulo
      (N.div h.kind ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
        1)))))
      ((fun p->2*p) 1))
    1

(** val all_of : table -> (int -> 'a1 option) -> int -> 'a1 list answer **)

let all_of t f records =
  or_refuse (Breaks t) (each f 0 (N.sub records 1))

(** val read : (int -> int option) -> int -> font answer **)

let read byte size =
  if negb
       ((&&) (is_named byte riff 0)
         (is_named byte sfbk ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) 1)))))
  then Refuses Not_a_font
  else if N.leb too_large size
       then Refuses Too_large
       else and_then
              (or_refuse Cut_short
                (number byte ((fun p->2*p) ((fun p->2*p) 1))))
              (fun length0 ->
              if N.ltb size
                   (N.add length0 ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
                     1))))
              then Refuses Cut_short
              else let file = { from = ((fun p->2*p) ((fun p->2*p)
                     ((fun p->1+2*p) 1))); till =
                     (N.add length0 ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
                       1)))) }
                   in
                   and_then (chapter byte Sdta file) (fun sound ->
                     and_then (chunk byte Smpl sound) (fun samples ->
                       and_then (chapter byte Pdta file) (fun tables ->
                         and_then (chunk byte Shdr tables) (fun recorded ->
                           and_then
                             (all_of Shdr (header_at byte recorded)
                               (count header_length recorded))
                             (fun headers0 ->
                             if existsb is_compressed headers0
                             then Refuses Compressed
                             else and_then (chunk byte Inst tables)
                                    (fun named ->
                                    and_then (chunk byte Ibag tables)
                                      (fun bags ->
                                      and_then (chunk byte Igen tables)
                                        (fun gens ->
                                        and_then (chunk byte Imod tables)
                                          (fun mods ->
                                          and_then
                                            (all_of Inst
                                              (instrument_at byte named bags
                                                gens mods
                                                (N.of_nat (length headers0)))
                                              (count instrument_length named))
                                            (fun instruments0 ->
                                            and_then (chunk byte Phdr tables)
                                              (fun named0 ->
                                              and_then
                                                (chunk byte Pbag tables)
                                                (fun bags0 ->
                                                and_then
                                                  (chunk byte Pgen tables)
                                                  (fun gens0 ->
                                                  and_then
                                                    (chunk byte Pmod tables)
                                                    (fun mods0 ->
                                                    and_then
                                                      (all_of Phdr
                                                        (preset_at byte
                                                          named0 bags0 gens0
                                                          mods0
                                                          (N.of_nat
                                                            (length
                                                              instruments0)))
                                                        (count preset_length
                                                          named0))
                                                      (fun presets0 -> Takes
                                                      { sound_at =
                                                      samples.from;
                                                      sound_size =
                                                      (N.div
                                                        (N.sub samples.till
                                                          samples.from)
                                                        ((fun p->2*p) 1));
                                                      headers = headers0;
                                                      instruments =
                                                      instruments0; presets =
                                                      presets0 }))))))))))))))))

type turns =
| Never
| Always of int * int
| While_held of int * int

type recording = { first : int; last : int; around : turns; rate : int;
                   root_key : int; root_tuning : int; ending : int;
                   values : int list; moves : mover list; keys : (int * int);
                   velocities : (int * int) }

(** val within : int -> int -> int **)

let within g v =
  match look g limits with
  | Some p -> let (least, most) = p in Z.max least (Z.min v most)
  | None -> v

(** val unsaid_is : int -> int **)

let unsaid_is g =
  match look g unsaid with
  | Some v -> v
  | None -> 0

(** val value : (int * int) list -> (int * int) list -> int -> int **)

let value inner outer g =
  let own = match said g inner with
            | Some v -> signed v
            | None -> unsaid_is g
  in
  let more =
    if existsb (N.eqb g) instrument_only
    then 0
    else (match said g outer with
          | Some v -> signed v
          | None -> 0)
  in
  within g (Z.add own more)

(** val same_place : mover -> mover -> bool **)

let same_place a b =
  (&&)
    ((&&) ((&&) (N.eqb a.source b.source) (N.eqb a.target b.target))
      (N.eqb a.scaled_by b.scaled_by))
    (N.eqb a.transform b.transform)

(** val put : (int -> int -> int) -> mover -> mover list -> mover list **)

let rec put join m = function
| [] -> m :: []
| o :: rest ->
  if same_place m o
  then { source = o.source; target = o.target; amount =
         (join o.amount m.amount); scaled_by = o.scaled_by; transform =
         o.transform } :: rest
  else o :: (put join m rest)

(** val replaced : int -> int -> int **)

let replaced _ later =
  later

(** val added : int -> int -> int **)

let added a b =
  Z.max ((~-) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) 1))))))))))))))))
    (Z.min ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
      ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
      ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
      ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))))))))) (Z.add a b))

(** val put_all :
    (int -> int -> int) -> mover list -> mover list -> mover list **)

let put_all join later l =
  fold_left (fun l0 m -> put join m l0) later l

(** val all_movers : mover list -> mover list -> mover list **)

let all_movers inner outer =
  filter (fun m -> N.ltb m.target all_settings)
    (put_all added (put_all replaced outer [])
      (put_all replaced (put_all replaced inner []) always_there))

(** val with_all : zone list -> zone -> zone **)

let with_all all z0 =
  { settings = (app (flat_map (fun z1 -> z1.settings) all) z0.settings);
    movers = (app (flat_map (fun z1 -> z1.movers) all) z0.movers) }

(** val offset : zone -> int -> int **)

let offset z0 g =
  match said g z0.settings with
  | Some v -> signed v
  | None -> 0

(** val moved : int -> zone -> int -> int -> int **)

let moved place z0 fine coarse =
  Z.add
    (Z.add (Z.of_N place)
      (Z.mul (offset z0 coarse) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
        ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
        ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
        ((fun p->2*p) ((fun p->2*p) 1)))))))))))))))))
    (offset z0 fine)

(** val range : int -> zone -> int * int **)

let range g z0 =
  match said g z0.settings with
  | Some v -> ((N.modulo v byte_size), (N.div v byte_size))
  | None ->
    (0, ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p) ((fun p->1+2*p)
      ((fun p->1+2*p) ((fun p->1+2*p) 1)))))))

(** val both : (int * int) -> (int * int) -> int * int **)

let both a b =
  ((N.max (fst a) (fst b)), (N.min (snd a) (snd b)))

(** val holds : (int * int) -> int -> bool **)

let holds r k =
  (&&) (N.leb (fst r) k) (N.leb k (snd r))

(** val is_some : (int * int) -> bool **)

let is_some r =
  N.leb (fst r) (snd r)

(** val shortest_turn : int **)

let shortest_turn =
  ((fun p->2*p) 1)

(** val named_place : int -> header -> int -> int -> int **)

let named_place samples h place own =
  if (||) (N.ltb place h.begins) (N.ltb samples place) then own else place

(** val kept_inside : int -> header -> int -> int **)

let kept_inside samples h place =
  Z.max (Z.of_N h.begins) (Z.min place (Z.of_N (N.min h.ends samples)))

(** val turns_of : int -> header -> zone -> turns **)

let turns_of samples h inner =
  let c =
    kept_inside samples h
      (moved (named_place samples h (N.min h.turns_from h.turns_at) h.begins)
        inner turn_from_fine turn_from_coarse)
  in
  let d =
    kept_inside samples h
      (moved (named_place samples h (N.max h.turns_from h.turns_at) h.ends)
        inner turn_at_fine turn_at_coarse)
  in
  let low = Z.min c d in
  let high = Z.max c d in
  let way =
    match said turning inner.settings with
    | Some v -> N.modulo v ((fun p->2*p) ((fun p->2*p) 1))
    | None -> 0
  in
  if Z.leb (Z.add low shortest_turn) high
  then if N.eqb way 1
       then Always ((Z.to_N low), (Z.to_N high))
       else if N.eqb way ((fun p->1+2*p) 1)
            then While_held ((Z.to_N low), (Z.to_N high))
            else Never
  else Never

(** val first_of : int -> turns -> int **)

let first_of place = function
| Never -> place
| Always (c, d) -> if N.leb d place then c else place
| While_held (c, d) -> if N.leb d place then c else place

(** val recording_of : int -> header -> zone -> zone -> recording list **)

let recording_of samples h inner outer =
  let a = moved h.begins inner start_fine start_coarse in
  let b = Z.min (moved h.ends inner end_fine end_coarse) (Z.of_N samples) in
  let part = turns_of samples h inner in
  let ks = both (range key_range inner) (range key_range outer) in
  let vs = both (range velocity_range inner) (range velocity_range outer) in
  let fixed = value inner.settings [] fixed_root in
  if (&&)
       ((&&) ((&&) ((&&) (Z.leb 0 a) (Z.ltb a b)) (N.ltb 0 h.speed))
         (is_some ks))
       (is_some vs)
  then { first = (first_of (Z.to_N a) part); last = (Z.to_N b); around =
         part; rate = h.speed; root_key =
         (if Z.ltb fixed 0 then h.root else Z.to_N fixed); root_tuning =
         h.tuning; ending =
         (match said names_class inner.settings with
          | Some v -> v
          | None -> 0);
         values =
         (map (value inner.settings outer.settings) setting_numbers); moves =
         (all_movers inner.movers outer.movers); keys = ks; velocities =
         vs } :: []
  else []

(** val recordings : font -> preset -> recording list **)

let recordings f p =
  flat_map (fun o ->
    match entry f.instruments (fst o) with
    | Some i ->
      flat_map (fun n0 ->
        match entry f.headers (fst n0) with
        | Some h ->
          recording_of f.sound_size h (with_all i.for_all (snd n0))
            (with_all p.parts.for_all (snd o))
        | None -> []) i.single
    | None -> []) p.parts.single

(** val gets : int -> int -> recording -> bool **)

let gets key velocity r =
  (&&) (holds r.keys key) (holds r.velocities velocity)

(** val numbered : int -> recording list -> (int * recording) list **)

let rec numbered n0 = function
| [] -> []
| r :: rest -> (n0, r) :: (numbered (N.add n0 1) rest)

(** val struck :
    (int * recording) list -> int -> int -> (int * recording) list **)

let struck l key velocity =
  filter (fun r -> gets key velocity (snd r)) l

(** val drums : int **)

let drums =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) 1)))))))

(** val is_called : int -> int -> preset -> bool **)

let is_called b p x =
  (&&) (N.eqb x.bank b) (N.eqb x.program p)

(** val preset_for : font -> int -> int -> preset option **)

let preset_for f b p =
  match find (is_called b p) f.presets with
  | Some x -> Some x
  | None ->
    find (if N.eqb b drums then is_called drums 0 else is_called 0 p)
      f.presets
