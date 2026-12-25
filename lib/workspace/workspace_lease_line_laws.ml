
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

type ('k, 'p) waiter = { who : int; wants : 'k; has : int list; wake : 'p }

type ('k, 'p) lines = { holders : ('k * int) list;
                        standing : ('k, 'p) waiter list }

(** val nobody : ('a1, 'a2) lines **)

let nobody =
  { holders = []; standing = [] }

(** val holder_of :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> int option **)

let holder_of same =
  let rec holder_of0 key = function
  | [] -> None
  | p :: rest ->
    let (k, t) = p in if same key k then Some t else holder_of0 key rest
  in holder_of0

(** val without_file :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 * int) list -> ('a1 * int) list **)

let without_file same =
  let rec without_file0 key = function
  | [] -> []
  | p :: rest ->
    let (k, t) = p in
    if same key k
    then without_file0 key rest
    else (k, t) :: (without_file0 key rest)
  in without_file0

(** val first_wanting :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) waiter list -> (('a1, 'a2)
    waiter * ('a1, 'a2) waiter list) option **)

let first_wanting same =
  let rec first_wanting0 key = function
  | [] -> None
  | w :: rest ->
    if same key w.wants
    then Some (w, rest)
    else (match first_wanting0 key rest with
          | Some p -> let (oldest, others) = p in Some (oldest, (w :: others))
          | None -> None)
  in first_wanting0

(** val without_turn :
    int -> ('a1, 'a2) waiter list -> ('a1, 'a2) waiter list **)

let without_turn me =
  let rec without_turn0 me0 = function
  | [] -> []
  | w :: rest ->
    if (=) w.who me0
    then without_turn0 me0 rest
    else w :: (without_turn0 me0 rest)
  in without_turn0 me

(** val shares : int list -> int list -> bool **)

let shares xs ys =
  existsb (fun x -> existsb ((=) x) ys) xs

(** val first_having :
    int list -> ('a1, 'a2) waiter list -> (('a1, 'a2) waiter * ('a1, 'a2)
    waiter list) option **)

let first_having turns =
  let rec first_having0 turns0 = function
  | [] -> None
  | w :: rest ->
    if shares w.has turns0
    then Some (w, rest)
    else (match first_having0 turns0 rest with
          | Some p -> let (found, others) = p in Some (found, (w :: others))
          | None -> None)
  in first_having0 turns

(** val waited_for :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) waiter list -> ('a1 * int) list -> int
    list -> ('a1, 'a2) waiter list -> int list **)

let waited_for same =
  let rec waited_for0 tries hs turns ws =
    match tries with
    | [] -> turns
    | _ :: more ->
      (match first_having turns ws with
       | Some p ->
         let (w, others) = p in
         (match holder_of same w.wants hs with
          | Some t -> waited_for0 more hs (t :: turns) others
          | None -> waited_for0 more hs turns others)
       | None -> turns)
  in waited_for0

(** val closes_a_circle :
    ('a1 -> 'a1 -> bool) -> int list -> int -> ('a1, 'a2) lines -> bool **)

let closes_a_circle same mine holder s =
  match mine with
  | [] -> false
  | _ :: _ ->
    shares mine
      (waited_for same s.standing s.holders (holder :: []) s.standing)

type answer =
| Taken
| Stands
| Refused

(** val ask :
    ('a1 -> 'a1 -> bool) -> int -> int list -> 'a1 -> 'a2 -> ('a1, 'a2) lines
    -> answer * ('a1, 'a2) lines **)

let ask same me mine key call s =
  match holder_of same key s.holders with
  | Some holder ->
    if closes_a_circle same mine holder s
    then (Refused, s)
    else (Stands, { holders = s.holders; standing =
           (app s.standing ({ who = me; wants = key; has = mine; wake =
             call } :: [])) })
  | None ->
    (Taken, { holders = ((key, me) :: s.holders); standing = s.standing })

(** val ask_without_waiting :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 -> ('a1, 'a2) lines -> ('a1, 'a2)
    lines option **)

let ask_without_waiting same me key s =
  match holder_of same key s.holders with
  | Some _ -> None
  | None -> Some { holders = ((key, me) :: s.holders); standing = s.standing }

(** val leave :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 -> ('a1, 'a2) lines -> ('a1, 'a2)
    waiter option * ('a1, 'a2) lines **)

let leave same me key s =
  match holder_of same key s.holders with
  | Some holder ->
    if (=) holder me
    then (match first_wanting same key s.standing with
          | Some p ->
            let (next, others) = p in
            ((Some next), { holders = ((key,
            next.who) :: (without_file same key s.holders)); standing =
            others })
          | None ->
            (None, { holders = (without_file same key s.holders); standing =
              s.standing }))
    else (None, { holders = s.holders; standing =
           (without_turn me s.standing) })
  | None ->
    (None, { holders = s.holders; standing = (without_turn me s.standing) })
