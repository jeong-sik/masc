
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

type comparison =
| Eq
| Lt
| Gt

(** val compOpp : comparison -> comparison **)

let compOpp = function
| Eq -> Eq
| Lt -> Gt
| Gt -> Lt

(** val pred : int -> int **)

let pred n =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> n)
    (fun u -> u)
    n

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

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

(** val combine : 'a1 list -> 'a2 list -> ('a1 * 'a2) list **)

let combine l =
  let rec combine0 l0 l' =
    match l0 with
    | [] -> []
    | x :: tl ->
      (match l' with
       | [] -> []
       | y :: tl' -> (x, y) :: (combine0 tl tl'))
  in combine0 l

type positive =
| XI of positive
| XO of positive
| XH

type z =
| Z0
| Zpos of positive
| Zneg of positive

module Pos =
 struct
  (** val succ : positive -> positive **)

  let rec succ = function
  | XI p -> XO (succ p)
  | XO p -> XI p
  | XH -> XO XH

  (** val add : positive -> positive -> positive **)

  let rec add x y =
    match x with
    | XI p ->
      (match y with
       | XI q -> XO (add_carry p q)
       | XO q -> XI (add p q)
       | XH -> XO (succ p))
    | XO p ->
      (match y with
       | XI q -> XI (add p q)
       | XO q -> XO (add p q)
       | XH -> XI p)
    | XH -> (match y with
             | XI q -> XO (succ q)
             | XO q -> XI q
             | XH -> XO XH)

  (** val add_carry : positive -> positive -> positive **)

  and add_carry x y =
    match x with
    | XI p ->
      (match y with
       | XI q -> XI (add_carry p q)
       | XO q -> XO (add_carry p q)
       | XH -> XI (succ p))
    | XO p ->
      (match y with
       | XI q -> XO (add_carry p q)
       | XO q -> XI (add p q)
       | XH -> XO (succ p))
    | XH ->
      (match y with
       | XI q -> XI (succ q)
       | XO q -> XO (succ q)
       | XH -> XI XH)

  (** val pred_double : positive -> positive **)

  let rec pred_double = function
  | XI p -> XI (XO p)
  | XO p -> XI (pred_double p)
  | XH -> XH

  (** val mul : positive -> positive -> positive **)

  let rec mul x y =
    match x with
    | XI p -> add y (XO (mul p y))
    | XO p -> XO (mul p y)
    | XH -> y

  (** val compare_cont : comparison -> positive -> positive -> comparison **)

  let rec compare_cont r x y =
    match x with
    | XI p ->
      (match y with
       | XI q -> compare_cont r p q
       | XO q -> compare_cont Gt p q
       | XH -> Gt)
    | XO p ->
      (match y with
       | XI q -> compare_cont Lt p q
       | XO q -> compare_cont r p q
       | XH -> Gt)
    | XH -> (match y with
             | XI _ -> Lt
             | XO _ -> Lt
             | XH -> r)

  (** val compare : positive -> positive -> comparison **)

  let compare =
    compare_cont Eq

  (** val eqb : positive -> positive -> bool **)

  let rec eqb p q =
    match p with
    | XI p0 -> (match q with
                | XI q0 -> eqb p0 q0
                | XO _ -> false
                | XH -> false)
    | XO p0 -> (match q with
                | XI _ -> false
                | XO q0 -> eqb p0 q0
                | XH -> false)
    | XH -> (match q with
             | XI _ -> false
             | XO _ -> false
             | XH -> true)
 end

module Z =
 struct
  (** val double : z -> z **)

  let double = function
  | Z0 -> Z0
  | Zpos p -> Zpos (XO p)
  | Zneg p -> Zneg (XO p)

  (** val succ_double : z -> z **)

  let succ_double = function
  | Z0 -> Zpos XH
  | Zpos p -> Zpos (XI p)
  | Zneg p -> Zneg (Pos.pred_double p)

  (** val pred_double : z -> z **)

  let pred_double = function
  | Z0 -> Zneg XH
  | Zpos p -> Zpos (Pos.pred_double p)
  | Zneg p -> Zneg (XI p)

  (** val pos_sub : positive -> positive -> z **)

  let rec pos_sub x y =
    match x with
    | XI p ->
      (match y with
       | XI q -> double (pos_sub p q)
       | XO q -> succ_double (pos_sub p q)
       | XH -> Zpos (XO p))
    | XO p ->
      (match y with
       | XI q -> pred_double (pos_sub p q)
       | XO q -> double (pos_sub p q)
       | XH -> Zpos (Pos.pred_double p))
    | XH ->
      (match y with
       | XI q -> Zneg (XO q)
       | XO q -> Zneg (Pos.pred_double q)
       | XH -> Z0)

  (** val add : z -> z -> z **)

  let add x y =
    match x with
    | Z0 -> y
    | Zpos x' ->
      (match y with
       | Z0 -> x
       | Zpos y' -> Zpos (Pos.add x' y')
       | Zneg y' -> pos_sub x' y')
    | Zneg x' ->
      (match y with
       | Z0 -> x
       | Zpos y' -> pos_sub y' x'
       | Zneg y' -> Zneg (Pos.add x' y'))

  (** val opp : z -> z **)

  let opp = function
  | Z0 -> Z0
  | Zpos x0 -> Zneg x0
  | Zneg x0 -> Zpos x0

  (** val sub : z -> z -> z **)

  let sub m n =
    add m (opp n)

  (** val mul : z -> z -> z **)

  let mul x y =
    match x with
    | Z0 -> Z0
    | Zpos x' ->
      (match y with
       | Z0 -> Z0
       | Zpos y' -> Zpos (Pos.mul x' y')
       | Zneg y' -> Zneg (Pos.mul x' y'))
    | Zneg x' ->
      (match y with
       | Z0 -> Z0
       | Zpos y' -> Zneg (Pos.mul x' y')
       | Zneg y' -> Zpos (Pos.mul x' y'))

  (** val compare : z -> z -> comparison **)

  let compare x y =
    match x with
    | Z0 -> (match y with
             | Z0 -> Eq
             | Zpos _ -> Lt
             | Zneg _ -> Gt)
    | Zpos x' ->
      (match y with
       | Z0 -> Gt
       | Zpos y' -> Pos.compare x' y'
       | Zneg _ -> Gt)
    | Zneg x' ->
      (match y with
       | Z0 -> Lt
       | Zpos _ -> Lt
       | Zneg y' -> compOpp (Pos.compare x' y'))

  (** val leb : z -> z -> bool **)

  let leb x y =
    match compare x y with
    | Eq -> true
    | Lt -> true
    | Gt -> false

  (** val ltb : z -> z -> bool **)

  let ltb x y =
    match compare x y with
    | Eq -> false
    | Lt -> true
    | Gt -> false

  (** val eqb : z -> z -> bool **)

  let eqb x y =
    match x with
    | Z0 -> (match y with
             | Z0 -> true
             | Zpos _ -> false
             | Zneg _ -> false)
    | Zpos p ->
      (match y with
       | Z0 -> false
       | Zpos q -> Pos.eqb p q
       | Zneg _ -> false)
    | Zneg p ->
      (match y with
       | Z0 -> false
       | Zpos _ -> false
       | Zneg q -> Pos.eqb p q)

  (** val max : z -> z -> z **)

  let max n m =
    match compare n m with
    | Eq -> n
    | Lt -> m
    | Gt -> n

  (** val pos_div_eucl : positive -> z -> z * z **)

  let rec pos_div_eucl a b =
    match a with
    | XI a' ->
      let (q, r) = pos_div_eucl a' b in
      let r' = add (mul (Zpos (XO XH)) r) (Zpos XH) in
      if ltb r' b
      then ((mul (Zpos (XO XH)) q), r')
      else ((add (mul (Zpos (XO XH)) q) (Zpos XH)), (sub r' b))
    | XO a' ->
      let (q, r) = pos_div_eucl a' b in
      let r' = mul (Zpos (XO XH)) r in
      if ltb r' b
      then ((mul (Zpos (XO XH)) q), r')
      else ((add (mul (Zpos (XO XH)) q) (Zpos XH)), (sub r' b))
    | XH -> if leb (Zpos (XO XH)) b then (Z0, (Zpos XH)) else ((Zpos XH), Z0)

  (** val div_eucl : z -> z -> z * z **)

  let div_eucl a b =
    match a with
    | Z0 -> (Z0, Z0)
    | Zpos a' ->
      (match b with
       | Z0 -> (Z0, a)
       | Zpos _ -> pos_div_eucl a' b
       | Zneg b' ->
         let (q, r) = pos_div_eucl a' (Zpos b') in
         (match r with
          | Z0 -> ((opp q), Z0)
          | Zpos _ -> ((opp (add q (Zpos XH))), (add b r))
          | Zneg _ -> ((opp (add q (Zpos XH))), (add b r))))
    | Zneg a' ->
      (match b with
       | Z0 -> (Z0, a)
       | Zpos _ ->
         let (q, r) = pos_div_eucl a' b in
         (match r with
          | Z0 -> ((opp q), Z0)
          | Zpos _ -> ((opp (add q (Zpos XH))), (sub b r))
          | Zneg _ -> ((opp (add q (Zpos XH))), (sub b r)))
       | Zneg b' -> let (q, r) = pos_div_eucl a' (Zpos b') in (q, (opp r)))

  (** val div : z -> z -> z **)

  let div a b =
    let (q, _) = div_eucl a b in q

  (** val modulo : z -> z -> z **)

  let modulo a b =
    let (_, r) = div_eucl a b in r
 end

(** val named_by : (int -> 'a1) -> 'a1 list -> int -> 'a1 list **)

let named_by numbered captured attempt =
  (fun z s n -> if n <= 0 then z () else s (n - 1))
    (fun _ -> captured)
    (fun _ -> (numbered attempt) :: captured)
    attempt

type ('answer, 'refusal, 'loss, 'delay) kept =
| Answered of 'answer
| Refused of 'refusal
| Lost of 'loss
| Unanswered of 'delay

type slot =
| Refused_it
| Failed_otherwise

(** val without_an_answer :
    slot list -> 'a2 -> 'a3 -> ('a1, 'a2, 'a3, 'a4) kept **)

let without_an_answer slots why how =
  if forallb (fun one ->
       match one with
       | Refused_it -> true
       | Failed_otherwise -> false) slots
  then Refused why
  else Lost how

type wake =
| Event
| Pulse

(** val judge :
    (int -> (('a1, 'a2, 'a3, 'a4) kept -> 'a5) -> 'a5) -> (bool -> ('a1, 'a2,
    'a3, 'a4) kept -> 'a5) -> wake -> int -> 'a5 **)

let judge look learned why asked =
  look (pred asked) (fun stands0 ->
    match stands0 with
    | Answered _ -> learned false stands0
    | Refused _ -> learned false stands0
    | Lost _ ->
      (match why with
       | Event -> look (Stdlib.Int.succ (pred asked)) (learned true)
       | Pulse -> learned false stands0)
    | Unanswered _ -> learned false stands0)

type next_call =
| Call of wake
| Wait_for_an_event

type left_owed =
| Nothing_new
| Asked_again
| Rejected

(** val woken : wake -> next_call -> next_call **)

let woken why next =
  match why with
  | Event -> Call Event
  | Pulse -> next

(** val after_call : wake -> left_owed -> bool -> next_call **)

let after_call why how = function
| true -> Call Event
| false ->
  (match how with
   | Nothing_new -> Call why
   | Asked_again -> Call Pulse
   | Rejected -> Wait_for_an_event)

type ('owed, 'name, 'reason) row =
| Owed of 'owed
| Ended of 'name
| Given_up of 'name * 'reason

type ('owed, 'reason) payout =
| No_obligation
| Waiting of 'owed
| Failed of 'owed * 'reason
| Settled

(** val settled : ('a1, 'a2, 'a3) row list -> bool **)

let settled there =
  let rec settled0 = function
  | [] -> false
  | r :: rest ->
    (match r with
     | Owed _ -> settled0 rest
     | Ended _ -> true
     | Given_up (_, _) -> settled0 rest)
  in settled0 there

(** val last_owed : ('a1, 'a2, 'a3) row list -> 'a1 option **)

let last_owed there =
  let rec last_owed0 = function
  | [] -> None
  | r :: rest ->
    (match r with
     | Owed it ->
       (match last_owed0 rest with
        | Some later -> Some later
        | None -> Some it)
     | Ended _ -> last_owed0 rest
     | Given_up (_, _) -> last_owed0 rest)
  in last_owed0 there

(** val failure :
    ('a2 -> 'a2 -> bool) -> 'a2 -> ('a1, 'a2, 'a3) row list -> 'a3 option **)

let failure same =
  let rec failure0 which = function
  | [] -> None
  | r :: rest ->
    (match r with
     | Owed _ -> failure0 which rest
     | Ended _ -> failure0 which rest
     | Given_up (other, why) ->
       if same other which then Some why else failure0 which rest)
  in failure0

(** val stands :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> ('a1,
    'a3) payout **)

let stands name_of same there =
  if settled there
  then Settled
  else (match last_owed there with
        | Some it ->
          (match failure same (name_of it) there with
           | Some why -> Failed (it, why)
           | None -> Waiting it)
        | None -> No_obligation)

(** val may_owe :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> 'a2
    -> bool **)

let may_owe name_of same there which =
  match stands name_of same there with
  | No_obligation ->
    (match failure same which there with
     | Some _ -> false
     | None -> true)
  | Waiting _ -> false
  | Failed (_, _) ->
    (match failure same which there with
     | Some _ -> false
     | None -> true)
  | Settled -> false

(** val closes :
    ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3) row list -> 'a2
    -> 'a1 option **)

let closes name_of same there which =
  match stands name_of same there with
  | No_obligation -> None
  | Waiting it -> if same (name_of it) which then Some it else None
  | Failed (_, _) -> None
  | Settled -> None

(** val thousand : z **)

let thousand =
  Zpos (XO (XO (XO (XI (XO (XI (XI (XI (XI XH)))))))))

(** val deduction_coefficient : z -> z -> z -> z **)

let deduction_coefficient rate floor hours =
  Z.max floor (Z.sub thousand (Z.mul rate hours))

type rounding =
| Floor
| Ceil

(** val deduct : rounding -> z -> z -> z **)

let deduct how coefficient0 share0 =
  let exact = Z.mul share0 coefficient0 in
  (match how with
   | Floor -> Z.div exact thousand
   | Ceil ->
     if Z.eqb (Z.modulo exact thousand) Z0
     then Z.div exact thousand
     else Z.add (Z.div exact thousand) (Zpos XH))

type share_rounding =
| Largest_remainder
| Down

(** val sum : z list -> z **)

let rec sum = function
| [] -> Z0
| value :: rest -> Z.add value (sum rest)

(** val total_of : ('a1 * z) list -> z **)

let total_of there =
  sum (map snd there)

(** val each : (z -> z) -> ('a1 * z) list -> ('a1 * z) list **)

let each change there =
  map (fun pat -> let (who, value) = pat in (who, (change value))) there

(** val served_first :
    ('a1 -> 'a1 -> bool) -> ('a1 * z) -> ('a1 * z) -> bool **)

let served_first ahead one other =
  match Z.compare (snd one) (snd other) with
  | Eq -> ahead (fst one) (fst other)
  | Lt -> false
  | Gt -> true

(** val enter :
    ('a1 -> 'a1 -> bool) -> ('a1 * z) -> ('a1 * z) list -> ('a1 * z) list **)

let enter ahead =
  let rec enter0 one line = match line with
  | [] -> one :: []
  | other :: rest ->
    if served_first ahead other one
    then other :: (enter0 one rest)
    else one :: line
  in enter0

(** val line_up : ('a1 -> 'a1 -> bool) -> ('a1 * z) list -> ('a1 * z) list **)

let line_up ahead =
  let rec line_up0 = function
  | [] -> []
  | one :: rest -> enter ahead one (line_up0 rest)
  in line_up0

(** val serve : z -> ('a1 * z) list -> 'a1 list **)

let serve left =
  let rec serve0 left0 = function
  | [] -> []
  | p :: rest ->
    let (who, _) = p in
    if Z.ltb Z0 left0
    then who :: (serve0 (Z.sub left0 (Zpos XH)) rest)
    else []
  in serve0 left

(** val one_more :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * z) list -> ('a1 * z) list **)

let one_more same served shares =
  map (fun pat ->
    let (who, share0) = pat in
    (who,
    (if existsb (same who) served then Z.add share0 (Zpos XH) else share0)))
    shares

(** val split :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> share_rounding -> z ->
    ('a1 * z) list -> ('a1 * z) list **)

let split same ahead rule total0 weights =
  let all = total_of weights in
  let rounded_down =
    each (fun weight0 -> Z.div (Z.mul total0 weight0) all) weights
  in
  (match rule with
   | Largest_remainder ->
     let line =
       line_up ahead
         (each (fun weight0 -> Z.modulo (Z.mul total0 weight0) all) weights)
     in
     one_more same (serve (Z.sub total0 (total_of rounded_down)) line)
       rounded_down
   | Down -> rounded_down)

type 'name allocation = { keeper : 'name; weight : z; share : z; amount : z }

type 'name receipt = { share_rule : share_rounding; deduction_floor : 
                       z; coefficient : z; total : z; unallocated : z;
                       allocations : 'name allocation list }

type flaw =
| Coefficient_outside_its_range
| Unallocated_outside_the_total
| Unallocated_after_a_full_split
| Share_below_zero
| Amount_outside_its_share
| Share_without_a_weight
| Shares_do_not_add_up

(** val within : z -> z -> z -> bool **)

let within low high value =
  (&&) (Z.leb low value) (Z.leb value high)

(** val allocation_flaw : 'a1 allocation -> flaw option **)

let allocation_flaw one =
  if Z.ltb one.share Z0
  then Some Share_below_zero
  else if within Z0 one.share one.amount
       then if (&&) (Z.eqb one.weight Z0) (negb (Z.eqb one.share Z0))
            then Some Share_without_a_weight
            else None
       else Some Amount_outside_its_share

(** val first_flaw : 'a1 allocation list -> flaw option **)

let first_flaw there =
  let rec first_flaw0 = function
  | [] -> None
  | one :: rest ->
    (match allocation_flaw one with
     | Some found -> Some found
     | None -> first_flaw0 rest)
  in first_flaw0 there

(** val receipt_flaw : 'a1 receipt -> flaw option **)

let receipt_flaw paper =
  if within paper.deduction_floor thousand paper.coefficient
  then if within Z0 paper.total paper.unallocated
       then if match paper.share_rule with
               | Largest_remainder -> Z.eqb paper.unallocated Z0
               | Down -> true
            then (match first_flaw paper.allocations with
                  | Some found -> Some found
                  | None ->
                    if Z.eqb (sum (map (fun a -> a.share) paper.allocations))
                         (Z.sub paper.total paper.unallocated)
                    then None
                    else Some Shares_do_not_add_up)
            else Some Unallocated_after_a_full_split
       else Some Unallocated_outside_the_total
  else Some Coefficient_outside_its_range

(** val worked_out :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 -> bool) -> share_rounding ->
    rounding -> z -> z -> z -> z -> ('a1 * z) list -> 'a1 receipt **)

let worked_out same ahead rule how rate floor hours total0 weights =
  let coefficient0 = deduction_coefficient rate floor hours in
  let shares = split same ahead rule total0 weights in
  { share_rule = rule; deduction_floor = floor; coefficient = coefficient0;
  total = total0; unallocated = (Z.sub total0 (total_of shares));
  allocations =
  (map (fun pat ->
    let (y, y0) = pat in
    let (who, weight0) = y in
    let (_, share0) = y0 in
    { keeper = who; weight = weight0; share = share0; amount =
    (deduct how coefficient0 share0) }) (combine weights shares)) }
