
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x



(** val add : int -> int -> int **)

let rec add = (+)

(** val mul : int -> int -> int **)

let rec mul = ( * )



module Nat =
 struct
  (** val max : int -> int -> int **)

  let rec max n m =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> m)
      (fun n' ->
      (fun fO fS n -> if n=0 then fO () else fS (n-1))
        (fun _ -> n)
        (fun m' -> Stdlib.Int.succ (max n' m'))
        m)
      n

  (** val min : int -> int -> int **)

  let rec min n m =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> 0)
      (fun n' ->
      (fun fO fS n -> if n=0 then fO () else fS (n-1))
        (fun _ -> 0)
        (fun m' -> Stdlib.Int.succ (min n' m'))
        m)
      n

  (** val divmod : int -> int -> int -> int -> int * int **)

  let rec divmod x y q u =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> (q, u))
      (fun x' ->
      (fun fO fS n -> if n=0 then fO () else fS (n-1))
        (fun _ -> divmod x' y (Stdlib.Int.succ q) y)
        (fun u' -> divmod x' y q u')
        u)
      x

  (** val div : int -> int -> int **)

  let div x y =
    (fun fO fS n -> if n=0 then fO () else fS (n-1))
      (fun _ -> y)
      (fun y' -> fst (divmod x y' 0 y'))
      y
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type schedule = { minutes : int list; hours : int list;
                  days_of_month : int list; months : int list;
                  days_of_week : int list; every_day_of_month : bool;
                  every_day_of_week : bool }

type clock = { minute : int; hour : int; day_of_month : int; month : 
               int; day_of_week : int }

(** val holds : int list -> int -> bool **)

let holds field value =
  existsb ((=) value) field

(** val matches : schedule -> clock -> bool **)

let matches s c =
  (&&)
    ((&&) ((&&) (holds s.minutes c.minute) (holds s.hours c.hour))
      (holds s.months c.month))
    (if (||) s.every_day_of_month s.every_day_of_week
     then (&&) (holds s.days_of_month c.day_of_month)
            (holds s.days_of_week c.day_of_week)
     else (||) (holds s.days_of_month c.day_of_month)
            (holds s.days_of_week c.day_of_week))

(** val cron_step : int option -> int -> bool -> bool * int option **)

let cron_step last now = function
| true ->
  (match last with
   | Some rung -> if (=) now rung then (false, last) else (true, (Some now))
   | None -> (true, (Some now)))
| false -> (false, last)

(** val interval_due : int -> int -> bool **)

let interval_due =
  (<=)

(** val next_due : int -> int -> int -> int **)

let next_due every due now =
  add due
    (mul every
      (add (Nat.div ((fun n m -> Stdlib.max 0 (n-m)) now due) every)
        (Stdlib.Int.succ 0)))

(** val wait_for : int -> int -> int option -> int -> int **)

let wait_for shortest longest due now =
  match due with
  | Some due0 ->
    Nat.max shortest
      (Nat.min longest ((fun n m -> Stdlib.max 0 (n-m)) due0 now))
  | None -> longest
