
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x



(** val add : int -> int -> int **)

let rec add = (+)

(** val mul : int -> int -> int **)

let rec mul = ( * )

(** val sub : int -> int -> int **)

let rec sub = fun n m -> Stdlib.max 0 (n-m)

module Nat =
 struct
  (** val ltb : int -> int -> bool **)

  let ltb n m =
    (<=) (Stdlib.Int.succ n) m

  (** val div2 : int -> int **)

  let rec div2 = fun n -> n/2
 end

(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

(** val full_speed : int **)

let full_speed =
  mul (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ 0)))))))))) (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ 0))))))))))

type 'lane plan = { time : ('lane -> int -> int); count : ('lane -> int);
                    goal : ('lane -> int);
                    onward : ('lane -> ('lane * int) option); speed : 
                    int }

type 'lane place = { on : 'lane; whole : int; part : int; waiting : bool;
                     next : int }

type 'lane piece = { offset : int; from_lane : 'lane; first : int; last : int }

(** val scan : (int -> int) -> int -> int -> int -> int **)

let rec scan t w left i =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> i)
    (fun left' ->
    if Nat.ltb (t i) w then scan t w left' (Stdlib.Int.succ i) else i)
    left

(** val search : (int -> int) -> int -> int -> int -> int -> int **)

let rec search t w fuel low high =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> low)
    (fun fuel' ->
    if Nat.ltb low high
    then let middle = add low (Nat.div2 (sub high low)) in
         if Nat.ltb (t middle) w
         then search t w fuel' (Stdlib.Int.succ middle) high
         else search t w fuel' low middle
    else low)
    fuel

(** val first_from : 'a1 plan -> 'a1 -> int -> int **)

let first_from p l w =
  search (p.time l) w (p.count l) 0 (p.count l)

(** val due : 'a1 plan -> 'a1 place -> int **)

let due p s =
  if s.waiting
  then scan (p.time s.on) (Stdlib.Int.succ s.whole)
         (sub (p.count s.on) s.next) s.next
  else s.next

(** val push : int -> 'a1 place -> int -> 'a1 piece list -> 'a1 piece list **)

let push o s j pieces =
  if Nat.ltb s.next j
  then { offset = o; from_lane = s.on; first = s.next; last = j } :: pieces
  else pieces

(** val arrive : 'a1 plan -> 'a1 -> int -> 'a1 place option **)

let arrive p l rest =
  match p.onward l with
  | Some p0 ->
    let (l', w) = p0 in
    Some { on = l'; whole = w; part = rest; waiting = true; next =
    (first_from p l' w) }
  | None -> None

(** val divide : int -> int -> int -> int * int **)

let rec divide fuel a b =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> (0, a))
    (fun fuel' ->
    if Nat.ltb a b
    then (0, a)
    else let (q, r) = divide fuel' a (add b b) in
         if Nat.ltb r b
         then ((add q q), r)
         else ((Stdlib.Int.succ (add q q)), (sub r b)))
    fuel

(** val glide : 'a1 plan -> 'a1 place -> int -> int -> 'a1 place **)

let glide p s j n =
  let total = add s.part (mul n p.speed) in
  let (q, r) = divide total total full_speed in
  { on = s.on; whole = (add s.whole q); part = r; waiting =
  (Nat.ltb r p.speed); next = j }

(** val stop : 'a1 plan -> 'a1 -> int -> int **)

let stop p l j =
  if Nat.ltb j (p.count l)
  then let t = p.time l j in if Nat.ltb t (p.goal l) then t else p.goal l
  else p.goal l

(** val frames_to : int -> int -> int -> int **)

let frames_to gap rest pace =
  let a = add (sub (mul gap full_speed) rest) (sub pace (Stdlib.Int.succ 0))
  in
  fst (divide a a pace)

(** val advance :
    'a1 plan -> int -> int -> int -> 'a1 place -> 'a1 piece list -> 'a1 piece
    list * 'a1 place option **)

let rec advance p fuel left o s pieces =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> (pieces, (Some s)))
    (fun fuel' ->
    if (=) left 0
    then (pieces, (Some s))
    else let j = due p s in
         let sounded = push o s j pieces in
         let there = stop p s.on j in
         let gap = sub there s.whole in
         if Nat.ltb left gap
         then (sounded, (Some (glide p s j left)))
         else let k = frames_to gap s.part p.speed in
              if Nat.ltb left k
              then (sounded, (Some (glide p s j left)))
              else let rest =
                     sub (add s.part (mul k p.speed)) (mul gap full_speed)
                   in
                   if Nat.ltb there (p.goal s.on)
                   then advance p fuel' (sub left k) (add o k) { on = s.on;
                          whole = there; part = rest; waiting = true; next =
                          j } sounded
                   else (match arrive p s.on rest with
                         | Some s' ->
                           advance p fuel' (sub left k) (add o k) s' sounded
                         | None -> (sounded, None)))
    fuel

(** val play :
    'a1 plan -> int -> 'a1 place -> 'a1 piece list * 'a1 place option **)

let play p n s =
  let (pieces, s') = advance p n n 0 s [] in ((rev_append pieces []), s')

(** val start_at : 'a1 plan -> 'a1 -> int -> 'a1 place **)

let start_at p l w =
  { on = l; whole = w; part = 0; waiting = true; next = (first_from p l w) }

(** val resume : 'a1 plan -> 'a1 place -> 'a1 place option **)

let resume p s =
  if Nat.ltb s.whole (p.goal s.on)
  then Some { on = s.on; whole = s.whole; part = s.part; waiting = s.waiting;
         next =
         (first_from p s.on
           (if s.waiting then s.whole else Stdlib.Int.succ s.whole)) }
  else arrive p s.on s.part

type lane =
| Count_in
| Song

type line = { line_time : (int -> int); line_count : int; line_end : int }

type request = { song : line; count_in : line; loop : (int * int) option;
                 asked_speed : int }

(** val start_of : request -> int -> int **)

let start_of r w =
  match r.loop with
  | Some p ->
    let (from, upto) = p in
    if (&&) ((<=) from w) (Nat.ltb w upto) then w else from
  | None -> if Nat.ltb w r.song.line_end then w else 0

(** val plan_of : request -> int -> lane plan **)

let plan_of r w =
  { time = (fun l ->
    match l with
    | Count_in -> r.count_in.line_time
    | Song -> r.song.line_time); count = (fun l ->
    match l with
    | Count_in -> r.count_in.line_count
    | Song -> r.song.line_count); goal = (fun l ->
    match l with
    | Count_in -> r.count_in.line_end
    | Song ->
      (match r.loop with
       | Some p -> let (_, upto) = p in upto
       | None -> r.song.line_end));
    onward = (fun l ->
    match l with
    | Count_in -> Some (Song, (start_of r w))
    | Song ->
      (match r.loop with
       | Some p -> let (from, _) = p in Some (Song, from)
       | None -> None));
    speed = r.asked_speed }

(** val in_order : (int -> int) -> int -> int -> bool **)

let rec in_order t left i =
  (fun fO fS n -> if n=0 then fO () else fS (n-1))
    (fun _ -> true)
    (fun left' ->
    if (<=) (t i) (t (Stdlib.Int.succ i))
    then in_order t left' (Stdlib.Int.succ i)
    else false)
    left

(** val line_ok : int -> line -> bool **)

let line_ok most n =
  (&&) ((<=) n.line_end most)
    ((fun fO fS n -> if n=0 then fO () else fS (n-1))
       (fun _ -> true)
       (fun before ->
       (&&) (in_order n.line_time before 0)
         (Nat.ltb (n.line_time before) n.line_end))
       n.line_count)

(** val request_ok : int -> request -> bool **)

let request_ok most r =
  (&&)
    ((&&)
      ((&&)
        ((&&)
          ((&&) (Nat.ltb 0 r.asked_speed) ((<=) r.asked_speed full_speed))
          (Nat.ltb 0 r.song.line_end))
        (line_ok most r.song))
      (line_ok most r.count_in))
    (match r.loop with
     | Some p ->
       let (from, upto) = p in
       (&&) (Nat.ltb from upto) ((<=) upto r.song.line_end)
     | None -> true)

(** val opening : request -> int -> lane place **)

let opening r w =
  let p = plan_of r w in
  if Nat.ltb 0 r.count_in.line_end
  then start_at p Count_in 0
  else start_at p Song (start_of r w)

(** val behind : request -> int -> lane place -> int **)

let behind r w s =
  match s.on with
  | Count_in -> first_from (plan_of r w) Song (start_of r w)
  | Song -> s.next
