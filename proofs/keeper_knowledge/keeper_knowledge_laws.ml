
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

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

(** val concat : 'a1 list list -> 'a1 list **)

let concat l =
  let rec concat0 = function
  | [] -> []
  | x :: l1 -> app x (concat0 l1)
  in concat0 l

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type kind =
| Constraint
| Preference
| Decision
| Lesson
| Commitment

type scope =
| Keeper_wide
| Actor of int

type binding =
| Standing
| Until_ends of int

type status =
| Active
| Superseded of int * int
| Retracted of int

type source_state =
| Open
| Ended
| Unreadable

type evidence = { row : int; private_to : int option }

type item = { kid : int; kkind : kind; kscope : scope; kbind : binding;
              kbytes : int; kevidence : evidence list; kstatus : status }

type store = { next_id : int; answers : int; read_to : int; items : item list }

(** val scope_eqb : scope -> scope -> bool **)

let scope_eqb a b =
  match a with
  | Keeper_wide -> (match b with
                    | Keeper_wide -> true
                    | Actor _ -> false)
  | Actor x -> (match b with
                | Keeper_wide -> false
                | Actor y -> (=) x y)

(** val is_active : item -> bool **)

let is_active x =
  match x.kstatus with
  | Active -> true
  | Superseded (_, _) -> false
  | Retracted _ -> false

(** val core_kind : kind -> bool **)

let core_kind = function
| Constraint -> true
| Preference -> true
| Decision -> false
| Lesson -> false
| Commitment -> false

(** val standing : binding -> bool **)

let standing = function
| Standing -> true
| Until_ends _ -> false

(** val source_live : (int -> source_state) -> binding -> bool **)

let source_live src = function
| Standing -> true
| Until_ends o ->
  (match src o with
   | Open -> true
   | Ended -> false
   | Unreadable -> true)

(** val in_effect : (int -> source_state) -> item -> bool **)

let in_effect src x =
  (&&) (is_active x) (source_live src x.kbind)

(** val in_core : scope -> item -> bool **)

let in_core s x =
  (&&) ((&&) ((&&) (is_active x) (core_kind x.kkind)) (standing x.kbind))
    (scope_eqb x.kscope s)

(** val bytes : item list -> int **)

let rec bytes = function
| [] -> 0
| x :: r -> (+) x.kbytes (bytes r)

(** val bucket : scope -> item list -> int **)

let bucket s l =
  bytes (Stdlib.List.filter (in_core s) l)

(** val grows_past : (scope -> int) -> item list -> item list -> bool **)

let grows_past cap before after =
  negb
    (Stdlib.List.for_all (fun x ->
      (<=) (bucket x.kscope after)
        (Stdlib.Int.max (cap x.kscope) (bucket x.kscope before)))
      after)

(** val evidence_fits : scope -> evidence list -> bool **)

let evidence_fits s ev =
  Stdlib.List.for_all (fun e ->
    match e.private_to with
    | Some a -> scope_eqb s (Actor a)
    | None -> true) ev

(** val distinct : int list -> bool **)

let rec distinct = function
| [] -> true
| x :: r -> (&&) (negb (Stdlib.List.exists ((=) x) r)) (distinct r)

(** val find_item : int -> item list -> item option **)

let find_item x l =
  find (fun i -> (=) i.kid x) l

type question = { shown : int list; units : evidence list; upto : int }

type guards = { g_shown : bool; g_evidence : bool; g_active : bool;
                g_source : bool; g_privacy : bool; g_capacity : bool }

(** val strict : guards **)

let strict =
  { g_shown = true; g_evidence = true; g_active = true; g_source = true;
    g_privacy = true; g_capacity = true }

type refusal =
| Not_shown of int
| Unknown of int
| Not_active of int
| Source_ended of int
| Source_unreadable of int
| No_evidence
| Evidence_outside_question
| Wider_than_question
| Binding_ended
| Binding_unreadable
| Core_full

type op =
| Create of kind * scope * binding * int * int list
| Confirm of int * int list
| Revise of int * int * int list
| Merge of int list * kind * scope * binding * int * int list
| Retract of int

type outcome =
| Committed of store
| Rejected of refusal

type usable =
| Found of item
| Unusable of refusal

type gathered =
| Gathered of item list
| Stopped of refusal

type cited =
| Cited of evidence list
| Uncited of refusal

type plan =
| Write of bool * item list
| Refuse of refusal

(** val known : question -> int -> bool **)

let known q r =
  Stdlib.List.exists (fun e -> (=) e.row r) q.units

(** val resolve : question -> int -> evidence **)

let resolve q r =
  match find (fun e -> (=) e.row r) q.units with
  | Some e -> e
  | None -> { row = r; private_to = None }

(** val cite : guards -> question -> int list -> cited **)

let cite g q ev = match ev with
| [] -> Uncited No_evidence
| _ :: _ ->
  if (&&) g.g_evidence (negb (Stdlib.List.for_all (known q) ev))
  then Uncited Evidence_outside_question
  else Cited (Stdlib.List.map (resolve q) ev)

(** val domain : question -> item list -> int list **)

let domain q l =
  app
    (flat_map (fun e ->
      match e.private_to with
      | Some a -> a :: []
      | None -> []) q.units)
    (flat_map (fun x ->
      match find_item x l with
      | Some i -> (match i.kscope with
                   | Keeper_wide -> []
                   | Actor a -> a :: [])
      | None -> []) q.shown)

(** val within : int list -> scope -> bool **)

let within dom s =
  Stdlib.List.for_all (fun a -> scope_eqb s (Actor a)) dom

(** val target :
    guards -> bool -> (int -> source_state) -> question -> item list -> int
    -> usable **)

let target g needs_open src q l x =
  if (&&) g.g_shown (negb (Stdlib.List.exists ((=) x) q.shown))
  then Unusable (Not_shown x)
  else (match find_item x l with
        | Some i ->
          if (&&) g.g_active (negb (is_active i))
          then Unusable (Not_active x)
          else if (&&) g.g_privacy (negb (within (domain q l) i.kscope))
               then Unusable Wider_than_question
               else if negb needs_open
                    then Found i
                    else (match i.kbind with
                          | Standing -> Found i
                          | Until_ends o ->
                            (match src o with
                             | Open -> Found i
                             | Ended ->
                               if g.g_source
                               then Unusable (Source_ended x)
                               else Found i
                             | Unreadable ->
                               if g.g_source
                               then Unusable (Source_unreadable x)
                               else Found i))
        | None -> Unusable (Unknown x))

(** val gather :
    guards -> (int -> source_state) -> question -> item list -> int list ->
    gathered **)

let rec gather g src q l = function
| [] -> Gathered []
| x :: r ->
  (match target g false src q l x with
   | Found i ->
     (match gather g src q l r with
      | Gathered found -> Gathered (i :: found)
      | Stopped why -> Stopped why)
   | Unusable why -> Stopped why)

(** val update_ids : int list -> (item -> item) -> item list -> item list **)

let update_ids xs f l =
  Stdlib.List.map (fun i ->
    if Stdlib.List.exists ((=) i.kid) xs then f i else i) l

(** val with_status : status -> item -> item **)

let with_status t i =
  { kid = i.kid; kkind = i.kkind; kscope = i.kscope; kbind = i.kbind;
    kbytes = i.kbytes; kevidence = i.kevidence; kstatus = t }

(** val with_evidence : evidence list -> item -> item **)

let with_evidence es i =
  { kid = i.kid; kkind = i.kkind; kscope = i.kscope; kbind = i.kbind;
    kbytes = i.kbytes; kevidence = (app i.kevidence es); kstatus = i.kstatus }

(** val with_text : int -> evidence list -> item -> item **)

let with_text n es i =
  { kid = i.kid; kkind = i.kkind; kscope = i.kscope; kbind = i.kbind;
    kbytes = n; kevidence = (app i.kevidence es); kstatus = i.kstatus }

(** val binding_closed :
    (int -> source_state) -> binding -> refusal option **)

let binding_closed src = function
| Standing -> None
| Until_ends o ->
  (match src o with
   | Open -> None
   | Ended -> Some Binding_ended
   | Unreadable -> Some Binding_unreadable)

(** val plan_op :
    guards -> (int -> source_state) -> question -> store -> op -> plan **)

let plan_op g src q s = function
| Create (k, sc, b, n, ev) ->
  (match cite g q ev with
   | Cited es ->
     if (&&) g.g_privacy (negb (within (domain q s.items) sc))
     then Refuse Wider_than_question
     else (match if g.g_source then binding_closed src b else None with
           | Some r -> Refuse r
           | None ->
             Write (true,
               (app s.items ({ kid = s.next_id; kkind = k; kscope = sc;
                 kbind = b; kbytes = n; kevidence = es; kstatus =
                 Active } :: []))))
   | Uncited r -> Refuse r)
| Confirm (x, ev) ->
  (match target g true src q s.items x with
   | Found _ ->
     (match cite g q ev with
      | Cited es ->
        Write (false, (update_ids (x :: []) (with_evidence es) s.items))
      | Uncited r -> Refuse r)
   | Unusable r -> Refuse r)
| Revise (x, n, ev) ->
  (match target g true src q s.items x with
   | Found _ ->
     (match cite g q ev with
      | Cited es ->
        Write (false, (update_ids (x :: []) (with_text n es) s.items))
      | Uncited r -> Refuse r)
   | Unusable r -> Refuse r)
| Merge (xs, k, sc, b, n, ev) ->
  (match gather g src q s.items xs with
   | Gathered found ->
     (match cite g q ev with
      | Cited es ->
        if (&&) g.g_privacy (negb (within (domain q s.items) sc))
        then Refuse Wider_than_question
        else (match if g.g_source then binding_closed src b else None with
              | Some r -> Refuse r
              | None ->
                Write (true,
                  (app
                    (update_ids xs
                      (with_status (Superseded (s.next_id, s.answers)))
                      s.items)
                    ({ kid = s.next_id; kkind = k; kscope = sc; kbind = b;
                    kbytes = n; kevidence =
                    (app
                      (concat (Stdlib.List.map (fun i -> i.kevidence) found))
                      es);
                    kstatus = Active } :: []))))
      | Uncited r -> Refuse r)
   | Stopped r -> Refuse r)
| Retract x ->
  (match target g false src q s.items x with
   | Found _ ->
     Write (false,
       (update_ids (x :: []) (with_status (Retracted s.answers)) s.items))
   | Unusable r -> Refuse r)

(** val settle :
    guards -> (scope -> int) -> store -> bool -> item list -> outcome **)

let settle g cap s fresh l =
  if (&&) g.g_capacity (grows_past cap s.items l)
  then Rejected Core_full
  else Committed { next_id =
         (if fresh then Stdlib.Int.succ s.next_id else s.next_id); answers =
         s.answers; read_to = s.read_to; items = l }

(** val apply_op :
    guards -> (scope -> int) -> (int -> source_state) -> question -> store ->
    op -> outcome **)

let apply_op g cap src q s o =
  match plan_op g src q s o with
  | Write (fresh, l) -> settle g cap s fresh l
  | Refuse r -> Rejected r

(** val run :
    guards -> (scope -> int) -> (int -> source_state) -> question -> int ->
    store -> op list -> store * (int * refusal) list **)

let rec run g cap src q n s = function
| [] -> (s, [])
| o :: rest ->
  (match apply_op g cap src q s o with
   | Committed s1 -> run g cap src q (Stdlib.Int.succ n) s1 rest
   | Rejected why ->
     let (s2, whys) = run g cap src q (Stdlib.Int.succ n) s rest in
     (s2, ((n, why) :: whys)))

(** val commit_answer :
    (scope -> int) -> (int -> source_state) -> question -> store -> op list
    -> store * (int * refusal) list **)

let commit_answer cap src q s ops =
  let (s', whys) = run strict cap src q 0 s ops in
  (match whys with
   | [] ->
     ({ next_id = s'.next_id; answers = (Stdlib.Int.succ s.answers);
       read_to = (Stdlib.Int.max s.read_to q.upto); items = s'.items }, [])
   | _ :: _ -> (s, whys))

type audience =
| Shared
| Alone_with of int

type context = { heard_by : audience; works : int list }

(** val admits : context -> scope -> bool **)

let admits c = function
| Keeper_wide -> true
| Actor a -> (match c.heard_by with
              | Shared -> false
              | Alone_with b -> (=) a b)

(** val core_item : (int -> source_state) -> context -> item -> bool **)

let core_item src c x =
  (&&) ((&&) ((&&) (in_effect src x) (core_kind x.kkind)) (standing x.kbind))
    (admits c x.kscope)

(** val other_item : (int -> source_state) -> context -> item -> bool **)

let other_item src c x =
  (&&) ((&&) (in_effect src x) (admits c x.kscope))
    (negb ((&&) (core_kind x.kkind) (standing x.kbind)))

(** val bound_here : context -> item -> bool **)

let bound_here c x =
  match x.kbind with
  | Standing -> false
  | Until_ends o -> Stdlib.List.exists ((=) o) c.works

(** val first_seen : int list -> int list -> int list **)

let rec first_seen seen = function
| [] -> []
| x :: r ->
  if Stdlib.List.exists ((=) x) seen
  then first_seen seen r
  else x :: (first_seen (x :: seen) r)

(** val lookup : int list -> item list -> item list **)

let lookup ranked l =
  flat_map (fun x -> match find_item x l with
                     | Some i -> i :: []
                     | None -> [])
    (first_seen [] ranked)

(** val take_bytes : int -> item list -> item list **)

let rec take_bytes room = function
| [] -> []
| x :: r ->
  if (<=) x.kbytes room
  then x :: (take_bytes
              ((fun x y -> if x <= y then 0 else x - y) room x.kbytes) r)
  else take_bytes room r

(** val recall :
    (int -> source_state) -> context -> store -> int list -> int -> item list **)

let recall src c s ranked room =
  app (Stdlib.List.filter (core_item src c) s.items)
    (take_bytes room
      (app
        (Stdlib.List.filter (fun x ->
          (&&) (other_item src c x) (bound_here c x)) s.items)
        (Stdlib.List.filter (fun x ->
          (&&) (other_item src c x) (negb (bound_here c x)))
          (lookup ranked s.items))))

(** val valid : store -> bool **)

let valid s =
  (&&)
    ((&&)
      ((&&) (Stdlib.List.for_all (fun i -> (<) i.kid s.next_id) s.items)
        (distinct (Stdlib.List.map (fun i -> i.kid) s.items)))
      (Stdlib.List.for_all (fun i ->
        match i.kstatus with
        | Active -> true
        | Superseded (y, _) ->
          (&&) ((<) i.kid y)
            (Stdlib.List.exists (fun j -> (=) j.kid y) s.items)
        | Retracted _ -> true) s.items))
    (Stdlib.List.for_all (fun i ->
      (||) (negb (is_active i))
        ((&&) (negb ((=) (Stdlib.List.length i.kevidence) 0))
          (evidence_fits i.kscope i.kevidence)))
      s.items)
