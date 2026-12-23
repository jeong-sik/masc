
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val hd_error : 'a1 list -> 'a1 option **)

let hd_error = function
| [] -> None
| x :: _ -> Some x

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0



type issuer =
| Operator
| Scheduled
| Turn

type action =
| Cancel
| Transfer
| Acknowledge
| Complete

(** val accepts : issuer -> action -> bool -> bool **)

let accepts who what address =
  match who with
  | Operator ->
    (match what with
     | Cancel -> true
     | Transfer -> true
     | Acknowledge -> true
     | Complete -> false)
  | Scheduled ->
    (match what with
     | Cancel -> address
     | Transfer -> false
     | Acknowledge -> false
     | Complete -> false)
  | Turn ->
    (match what with
     | Cancel -> false
     | Transfer -> false
     | Acknowledge -> false
     | Complete -> address)

(** val keep : issuer -> bool **)

let keep = function
| Operator -> true
| Scheduled -> false
| Turn -> false

(** val available : issuer -> bool -> bool **)

let available owner evicted =
  match owner with
  | Operator -> negb evicted
  | Scheduled -> false
  | Turn -> false

(** val retired : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let retired eqb key entries =
  existsb (eqb key) entries

module PausedAck =
 struct
  type ('r, 'e) delivery =
  | Fresh of 'r
  | Replayed of 'r
  | Incomplete of 'e

  (** val reconcile :
      ('a1 -> bool) -> ('a1 -> bool) -> 'a2 -> (unit -> ('a1, 'a2) delivery)
      -> ('a1 -> 'a2 option) -> 'a1 option -> ('a1, 'a2) delivery **)

  let reconcile same_time waiting mismatch start publish = function
  | Some r ->
    if same_time r
    then if waiting r
         then (match publish r with
               | Some e -> Incomplete e
               | None -> Replayed r)
         else Replayed r
    else Incomplete mismatch
  | None -> start ()
 end

module Snapshot =
 struct
  (** val same_clocks :
      ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

  let same_clocks same =
    let rec same_clocks0 left right =
      match left with
      | [] -> (match right with
               | [] -> true
               | _ :: _ -> false)
      | x :: xs ->
        (match right with
         | [] -> false
         | y :: ys -> (&&) (same x y) (same_clocks0 xs ys))
    in same_clocks0

  (** val retained :
      ('a1 -> 'a1 -> bool) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 -> bool) ->
      'a1 -> 'a1 -> bool **)

  let retained equal_fields clocks same left right =
    (&&) (equal_fields left right)
      (same_clocks same (clocks left) (clocks right))

  (** val exact :
      ('a1 -> 'a1 -> bool) -> ('a1 -> 'a2 list) -> ('a2 -> 'a2 -> bool) ->
      ('a1 -> bool) -> 'a1 -> 'a1 -> bool **)

  let exact equal_fields clocks same finite left right =
    (&&) ((&&) (finite left) (finite right))
      (retained equal_fields clocks same left right)
 end

module Fifo =
 struct
  type 'a t = { front : 'a list; back_rev : 'a list; size : int }

  (** val front : 'a1 t -> 'a1 list **)

  let front t0 =
    t0.front

  (** val back_rev : 'a1 t -> 'a1 list **)

  let back_rev t0 =
    t0.back_rev

  (** val size : 'a1 t -> int **)

  let size t0 =
    t0.size

  (** val of_list : 'a1 list -> 'a1 t **)

  let of_list items =
    { front = items; back_rev = []; size = (Stdlib.List.length items) }

  (** val view : 'a1 t -> 'a1 list **)

  let view q =
    match q.back_rev with
    | [] -> q.front
    | _ :: _ ->
      Stdlib.List.append q.front (Stdlib.List.rev_append q.back_rev [])

  (** val normalize : 'a1 list -> 'a1 list -> int -> 'a1 t **)

  let normalize xs back n =
    match xs with
    | [] ->
      { front = (Stdlib.List.rev_append back []); back_rev = []; size = n }
    | _ :: _ -> { front = xs; back_rev = back; size = n }

  (** val enqueue : 'a1 t -> 'a1 -> 'a1 t **)

  let enqueue q item =
    match q.front with
    | [] ->
      { front = (item :: []); back_rev = []; size = (Stdlib.Int.succ 0) }
    | _ :: _ ->
      { front = q.front; back_rev = (item :: q.back_rev); size =
        (Stdlib.Int.succ q.size) }

  (** val peek : 'a1 t -> 'a1 option **)

  let peek q =
    hd_error q.front

  (** val find_back :
      ('a1 -> bool) -> 'a1 list -> 'a1 option -> 'a1 option **)

  let find_back accept =
    let rec find_back0 accept0 xs found =
      match xs with
      | [] -> found
      | x :: rest ->
        find_back0 accept0 rest (if accept0 x then Some x else found)
    in find_back0 accept

  (** val find_first : ('a1 -> bool) -> 'a1 t -> 'a1 option **)

  let find_first accept q =
    match Stdlib.List.find_opt accept q.front with
    | Some x -> Some x
    | None -> find_back accept q.back_rev None

  (** val dequeue : 'a1 t -> ('a1 * 'a1 t) option **)

  let dequeue q =
    match q.front with
    | [] -> None
    | x :: xs ->
      Some (x,
        (match xs with
         | [] ->
           { front = (Stdlib.List.rev_append q.back_rev []); back_rev = [];
             size = ((fun n -> if n = 0 then 0 else n - 1) q.size) }
         | _ :: _ ->
           { front = xs; back_rev = q.back_rev; size =
             ((fun n -> if n = 0 then 0 else n - 1) q.size) }))
 end
