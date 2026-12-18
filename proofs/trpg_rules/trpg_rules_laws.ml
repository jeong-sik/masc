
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

  let rec of_succ_nat n =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> 1)
      (fun x -> succ (of_succ_nat x))
      n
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

  (** val eqb : int -> int -> bool **)

  let eqb x y =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ ->
      (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
        (fun _ -> true)
        (fun _ -> false)
        (fun _ -> false)
        y)
      (fun p ->
      (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
        (fun _ -> false)
        (fun q -> Pos.eqb p q)
        (fun _ -> false)
        y)
      (fun p ->
      (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
        (fun _ -> false)
        (fun _ -> false)
        (fun q -> Pos.eqb p q)
        y)
      x

  (** val max : int -> int -> int **)

  let max = Stdlib.max

  (** val min : int -> int -> int **)

  let min = Stdlib.min

  (** val to_nat : int -> int **)

  let to_nat z0 =
    (fun f0 fp fn z -> if z=0 then f0 () else if z>0 then fp z else fn (-z))
      (fun _ -> 0)
      (fun p -> Pos.to_nat p)
      (fun _ -> 0)
      z0

  (** val of_nat : int -> int **)

  let of_nat n =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> 0)
      (fun n0 -> (Pos.of_succ_nat n0))
      n
 end

(** val skipn : int -> 'a1 list -> 'a1 list **)

let skipn n =
  let rec skipn0 n0 l =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> l)
      (fun n1 -> match l with
                 | [] -> []
                 | _ :: l0 -> skipn0 n1 l0)
      n0
  in skipn0 n

(** val nth_error : 'a1 list -> int -> 'a1 option **)

let nth_error l =
  let rec nth_error0 l0 n =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> match l0 with
                | [] -> None
                | x :: _ -> Some x)
      (fun n0 -> match l0 with
                 | [] -> None
                 | _ :: l' -> nth_error0 l' n0)
      n
  in nth_error0 l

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

type range = { low : int; high : int }

(** val holds : range -> int -> bool **)

let holds r v =
  (&&) (Z.leb r.low v) (Z.leb v r.high)

(** val within : range -> range -> bool **)

let within inner outer =
  (&&) (Z.leb outer.low inner.low) (Z.leb inner.high outer.high)

type ruleset = { abilities : int list; score : range; deal_count : int;
                 deal_sides : int; dropped : int; modifiers : int list;
                 dice_count : int; dice_sides : int; hp_base : int;
                 hp_ability : int; hp_floor : int; scene_hp : range }

(** val modifier : ruleset -> int -> int option **)

let modifier rs s =
  if holds rs.score s
  then nth_error rs.modifiers (Z.to_nat (Z.sub s rs.score.low))
  else None

(** val score_of : (int * int) list -> int -> int option **)

let rec score_of scores ability =
  match scores with
  | [] -> None
  | p :: rest ->
    let (a, s) = p in
    if Z.eqb a ability then Some s else score_of rest ability

(** val seated : ruleset -> (int * int) list -> bool **)

let seated rs scores =
  (&&)
    (forallb (fun a -> existsb (fun p -> Z.eqb (fst p) a) scores)
      rs.abilities)
    (forallb (fun p ->
      (&&) (existsb (Z.eqb (fst p)) rs.abilities) (holds rs.score (snd p)))
      scores)

(** val max_hp : ruleset -> (int * int) list -> int option **)

let max_hp rs scores =
  match score_of scores rs.hp_ability with
  | Some s ->
    (match modifier rs s with
     | Some m -> Some (Z.max rs.hp_floor (Z.add rs.hp_base m))
     | None -> None)
  | None -> None

(** val total : int list -> int **)

let rec total = function
| [] -> 0
| d :: rest -> Z.add d (total rest)

(** val check : ruleset -> int list -> int -> int -> (int * bool) option **)

let check rs ds s dc =
  match modifier rs s with
  | Some m -> Some ((Z.add (total ds) m), (Z.leb dc (Z.add (total ds) m)))
  | None -> None

(** val face : int -> int -> bool **)

let face sides d =
  (&&) (Z.leb 1 d) (Z.leb d sides)

(** val dice_fit : ruleset -> int list -> bool **)

let dice_fit rs ds =
  (&&) (Z.eqb (Z.of_nat (length ds)) rs.dice_count)
    (forallb (face rs.dice_sides) ds)

(** val insert : int -> int list -> int list **)

let rec insert x l = match l with
| [] -> x :: []
| y :: rest -> if Z.leb x y then x :: l else y :: (insert x rest)

(** val sort : int list -> int list **)

let rec sort = function
| [] -> []
| x :: rest -> insert x (sort rest)

(** val kept : ruleset -> int list -> int **)

let kept rs ds =
  total (skipn (Z.to_nat rs.dropped) (sort ds))

(** val affected : int -> int -> int -> int **)

let affected hp delta most =
  Z.max 0 (Z.min most (Z.add hp delta))

(** val covers : ruleset -> bool **)

let covers rs =
  Z.eqb (Z.of_nat (length rs.modifiers))
    (Z.add (Z.sub rs.score.high rs.score.low) 1)

(** val rising : int list -> bool **)

let rec rising = function
| [] -> true
| x :: rest ->
  (match rest with
   | [] -> true
   | y :: _ -> (&&) (Z.leb x y) (rising rest))

(** val steady : ruleset -> bool **)

let steady rs =
  rising rs.modifiers

(** val hp_named : ruleset -> bool **)

let hp_named rs =
  existsb (Z.eqb rs.hp_ability) rs.abilities

(** val floor_stands : ruleset -> bool **)

let floor_stands rs =
  Z.leb 1 rs.hp_floor

(** val scene_wounds : ruleset -> bool **)

let scene_wounds rs =
  Z.leb rs.scene_hp.high 0

(** val deal_reaches : ruleset -> bool **)

let deal_reaches rs =
  (&&) ((&&) (Z.leb 0 rs.dropped) (Z.ltb rs.dropped rs.deal_count))
    (within { low = (Z.sub rs.deal_count rs.dropped); high =
      (Z.mul (Z.sub rs.deal_count rs.dropped) rs.deal_sides) } rs.score)

(** val kept_assumptions : ruleset -> bool list **)

let kept_assumptions rs =
  (covers rs) :: ((steady rs) :: ((hp_named rs) :: ((floor_stands rs) :: (
    (scene_wounds rs) :: ((deal_reaches rs) :: [])))))

(** val sound : ruleset **)

let sound =
  { abilities = (0 :: []); score = { low = 1; high = ((fun p->1+2*p) 1) };
    deal_count = 1; deal_sides = ((fun p->1+2*p) 1); dropped = 0; modifiers =
    (((~-) 1) :: (0 :: (1 :: []))); dice_count = 1; dice_sides =
    ((fun p->2*p) ((fun p->2*p) 1)); hp_base = ((fun p->2*p) 1); hp_ability =
    0; hp_floor = 1; scene_hp = { low = ((~-) ((fun p->2*p) 1)); high = 0 } }

(** val short_table : ruleset **)

let short_table =
  { abilities = sound.abilities; score = sound.score; deal_count =
    sound.deal_count; deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = (((~-) 1) :: (0 :: [])); dice_count = sound.dice_count;
    dice_sides = sound.dice_sides; hp_base = sound.hp_base; hp_ability =
    sound.hp_ability; hp_floor = sound.hp_floor; scene_hp = sound.scene_hp }

(** val falling_table : ruleset **)

let falling_table =
  { abilities = sound.abilities; score = sound.score; deal_count =
    sound.deal_count; deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = (1 :: (0 :: (1 :: []))); dice_count = sound.dice_count;
    dice_sides = sound.dice_sides; hp_base = sound.hp_base; hp_ability =
    sound.hp_ability; hp_floor = sound.hp_floor; scene_hp = sound.scene_hp }

(** val unnamed_hp : ruleset **)

let unnamed_hp =
  { abilities = sound.abilities; score = sound.score; deal_count =
    sound.deal_count; deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = sound.modifiers; dice_count = sound.dice_count; dice_sides =
    sound.dice_sides; hp_base = sound.hp_base; hp_ability = ((fun p->1+2*p)
    ((fun p->1+2*p) 1)); hp_floor = sound.hp_floor; scene_hp =
    sound.scene_hp }

(** val low_floor : ruleset **)

let low_floor =
  { abilities = sound.abilities; score = sound.score; deal_count =
    sound.deal_count; deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = sound.modifiers; dice_count = sound.dice_count; dice_sides =
    sound.dice_sides; hp_base = 1; hp_ability = sound.hp_ability; hp_floor =
    0; scene_hp = sound.scene_hp }

(** val healing_scene : ruleset **)

let healing_scene =
  { abilities = sound.abilities; score = sound.score; deal_count =
    sound.deal_count; deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = sound.modifiers; dice_count = sound.dice_count; dice_sides =
    sound.dice_sides; hp_base = sound.hp_base; hp_ability = sound.hp_ability;
    hp_floor = sound.hp_floor; scene_hp = { low = ((~-) ((fun p->2*p) 1));
    high = ((fun p->2*p) 1) } }

(** val wide_deal : ruleset **)

let wide_deal =
  { abilities = sound.abilities; score = sound.score; deal_count =
    ((fun p->2*p) 1); deal_sides = sound.deal_sides; dropped = sound.dropped;
    modifiers = sound.modifiers; dice_count = sound.dice_count; dice_sides =
    sound.dice_sides; hp_base = sound.hp_base; hp_ability = sound.hp_ability;
    hp_floor = sound.hp_floor; scene_hp = sound.scene_hp }
