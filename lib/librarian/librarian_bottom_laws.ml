
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val option_map : ('a1 -> 'a2) -> 'a1 option -> 'a2 option **)

let option_map f = function
| Some a -> Some (f a)
| None -> None

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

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

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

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

type which =
| With_memory
| Alone

type 'fact vote =
| Measured of 'fact
| Bare
| Quiet

type judgment =
| All_inputs
| Every_size
| Bare_left
| Silent_left

type ('key, 'fact) votes = ('key * 'fact vote) list

(** val matches :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> ('a1 * 'a2) list **)

let matches eq_key key rows =
  filter (fun row -> eq_key key (fst row)) rows

(** val read_vote :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) votes -> 'a2 vote **)

let read_vote eq_key key rows =
  match matches eq_key key rows with
  | [] -> Quiet
  | p :: l -> let (_, v) = p in (match l with
                                 | [] -> v
                                 | _ :: _ -> Quiet)

(** val learned :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) votes -> ('a1 * 'a2) list **)

let learned eq_key rows =
  flat_map (fun row ->
    let key = fst row in
    (match read_vote eq_key key rows with
     | Measured f -> (key, f) :: []
     | Bare -> []
     | Quiet -> []))
    rows

(** val find_fact :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * 'a2) list -> 'a2 option **)

let find_fact eq_key key facts0 =
  option_map snd (find (fun row -> eq_key key (fst row)) facts0)

(** val call_list :
    ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) list -> 'a1 list -> 'a1 list **)

let call_list eq_key facts0 keys =
  filter (fun key ->
    match find_fact eq_key key facts0 with
    | Some _ -> false
    | None -> true) keys

(** val has_size : 'a1 vote -> bool **)

let has_size = function
| Measured _ -> true
| Bare -> false
| Quiet -> false

(** val too_large : ('a1 -> bool) -> 'a1 vote -> bool **)

let too_large input = function
| Measured f -> input f
| Bare -> false
| Quiet -> false

(** val withheld : 'a1 vote -> bool **)

let withheld = function
| Measured _ -> false
| Bare -> false
| Quiet -> true

(** val silent :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 list -> ('a1, 'a2) votes -> bool **)

let silent eq_key unadmitted keys rows =
  (||) unadmitted (existsb (fun k -> withheld (read_vote eq_key k rows)) keys)

(** val judge :
    ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> bool -> 'a1 list -> ('a1, 'a2)
    votes -> judgment **)

let judge eq_key input unadmitted keys rows =
  match keys with
  | [] -> Silent_left
  | _ :: _ ->
    if unadmitted
    then Silent_left
    else if forallb (fun k -> has_size (read_vote eq_key k rows)) keys
         then if forallb (fun k -> too_large input (read_vote eq_key k rows))
                   keys
              then All_inputs
              else Every_size
         else if silent eq_key false keys rows then Silent_left else Bare_left

type ('key, 'fact) facts = ('key * 'fact) list

type ('key, 'fact, 'question) record_of =
  ('question * ('key, 'fact) facts) option

type ('key, 'fact, 'question) memory = { with_memory : ('key, 'fact,
                                                       'question) record_of;
                                         alone : ('key, 'fact, 'question)
                                                 record_of }

(** val empty : ('a1, 'a2, 'a3) memory **)

let empty =
  { with_memory = None; alone = None }

(** val held :
    ('a1, 'a2, 'a3) memory -> which -> ('a1, 'a2, 'a3) record_of **)

let held m = function
| With_memory -> m.with_memory
| Alone -> m.alone

(** val put :
    ('a1, 'a2, 'a3) memory -> which -> ('a1, 'a2, 'a3) record_of -> ('a1,
    'a2, 'a3) memory **)

let put m w record =
  match w with
  | With_memory -> { with_memory = record; alone = m.alone }
  | Alone -> { with_memory = m.with_memory; alone = record }

(** val known :
    ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3) memory -> which -> 'a3 -> ('a1,
    'a2) facts **)

let known same m w q =
  match held m w with
  | Some p -> let (id, fs) = p in if same id q then fs else []
  | None -> []

(** val retain :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) facts -> ('a1 * 'a2) -> bool **)

let retain eq_key fresh row =
  match find_fact eq_key (fst row) fresh with
  | Some _ -> false
  | None -> true

(** val learn :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a1, 'a2, 'a3) memory ->
    which -> 'a3 -> ('a1, 'a2) votes -> ('a1, 'a2, 'a3) memory **)

let learn eq_key same m w q rows =
  let fresh = learned eq_key rows in
  (match fresh with
   | [] -> m
   | _ :: _ ->
     put m w (Some (q,
       (app fresh (filter (retain eq_key fresh) (known same m w q))))))

type action =
| Ask_again
| Start_alone
| Skip_size
| Stop_sized
| Rest_unsized
| Rest_silent

(** val choose : which -> bool -> bool -> judgment -> action **)

let choose w current replaced j =
  if (||) (negb current) replaced
  then Ask_again
  else (match j with
        | All_inputs ->
          (match w with
           | With_memory -> Start_alone
           | Alone -> Skip_size)
        | Every_size -> Stop_sized
        | Bare_left -> Rest_unsized
        | Silent_left -> Rest_silent)

(** val consistent : which -> which -> which -> bool -> bool **)

let consistent outstanding reported shown one =
  match outstanding with
  | With_memory ->
    (match reported with
     | With_memory -> (match shown with
                       | With_memory -> true
                       | Alone -> false)
     | Alone -> false)
  | Alone ->
    (match reported with
     | With_memory -> false
     | Alone -> (match shown with
                 | With_memory -> false
                 | Alone -> one))

(** val select :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1 * 'a2) list -> ('a1 * 'a2) list **)

let select eq_key keys rows =
  filter (fun p -> existsb (eq_key (fst p)) keys) rows

(** val e4 : bool -> bool -> bool -> bool **)

let e4 unread current same_lane =
  (&&) ((&&) unread current) same_lane

(** val decision :
    ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> which -> bool -> bool -> bool ->
    'a1 list -> ('a1, 'a2) votes -> action **)

let decision eq_key input w current replaced unadmitted keys rows =
  choose w current replaced (judge eq_key input unadmitted keys rows)

type request =
| Unbounded
| Unit_limit of int
| Item_limit of int
| Item_alone

(** val request_kind : request -> which **)

let request_kind = function
| Unbounded -> With_memory
| Unit_limit _ -> With_memory
| Item_limit _ -> With_memory
| Item_alone -> Alone

(** val same_request : request -> request -> bool **)

let same_request r s =
  match r with
  | Unbounded ->
    (match s with
     | Unbounded -> true
     | Unit_limit _ -> false
     | Item_limit _ -> false
     | Item_alone -> false)
  | Unit_limit n ->
    (match s with
     | Unbounded -> false
     | Unit_limit m -> (=) n m
     | Item_limit _ -> false
     | Item_alone -> false)
  | Item_limit n ->
    (match s with
     | Unbounded -> false
     | Unit_limit _ -> false
     | Item_limit m -> (=) n m
     | Item_alone -> false)
  | Item_alone ->
    (match s with
     | Unbounded -> false
     | Unit_limit _ -> false
     | Item_limit _ -> false
     | Item_alone -> true)

(** val within : request -> int -> int -> bool **)

let within r u h =
  match r with
  | Unbounded -> true
  | Unit_limit n -> (<=) u n
  | Item_limit n -> (&&) ((=) u (Stdlib.Int.succ 0)) ((<=) h n)
  | Item_alone -> (&&) ((=) u (Stdlib.Int.succ 0)) ((=) h (Stdlib.Int.succ 0))

(** val readable : int -> int -> bool **)

let readable u h =
  (||) ((<) (Stdlib.Int.succ 0) u)
    ((&&) ((=) u (Stdlib.Int.succ 0)) ((<) 0 h))

(** val fits : request -> request -> which -> int -> int -> bool **)

let fits r s shown u h =
  (&&) ((&&) ((&&) (same_request r s) (readable u h)) (within r u h))
    (consistent (request_kind r) (request_kind s) shown
      ((&&) ((=) u (Stdlib.Int.succ 0)) ((=) h (Stdlib.Int.succ 0))))

(** val missing_offer :
    (bool -> bool -> int -> int -> bool -> bool) -> request -> request -> int
    -> int -> bool -> bool **)

let missing_offer accept issued reported units items whole =
  let limit =
    match issued with
    | Unbounded -> issued
    | Unit_limit _ -> issued
    | Item_limit _ -> issued
    | Item_alone -> Item_limit (Stdlib.Int.succ 0)
  in
  accept (same_request issued reported) (within limit units items) units
    items whole

(** val fill :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a3) -> 'a3 -> ('a1, 'a2) facts -> ('a1
    -> 'a3 option) -> 'a1 -> 'a1 * 'a3 **)

let fill eq_key replay not_called cached visit k =
  (k,
    (match find_fact eq_key k cached with
     | Some f -> replay f
     | None -> (match visit k with
                | Some v -> v
                | None -> not_called)))

(** val to_votes :
    ('a3 -> 'a2 vote) -> ('a1 * 'a3) list -> ('a1 * 'a2 vote) list **)

let to_votes classify rows =
  map (fun row -> ((fst row), (classify (snd row)))) rows
