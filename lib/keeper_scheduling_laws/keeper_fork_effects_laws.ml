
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



type receipt =
| Confirmed
| Not_applied
| Unknown_receipt

type 'e journal = ('e * receipt) list

type ('d, 'p, 'e) outcome =
| Answered of 'd * 'e journal
| Handed_back of 'e journal
| Failed of 'p * 'e journal
| Cancelled of 'e journal
| Interrupted of 'p * 'e journal

type ('d, 'p, 'e) phase =
| Awaiting_snapshot
| Waiting
| Running of 'e journal
| Acting of 'e journal * 'e
| Draining of 'e journal * 'e
| Stopping of 'e journal
| Ready of ('d, 'p, 'e) outcome
| Joined of ('d, 'p, 'e) outcome

type ('d, 'p, 'e) event =
| Seal_accepted
| Seal_refused of 'p
| Start
| Intend_granted of 'e
| Intend_refused of 'e
| Settle of receipt
| Return of 'd
| Hand_back
| Fail of 'p
| Stop
| Stopped
| Recover of 'p
| Join_accepted
| Join_failed of 'p

(** val branch_step :
    ('a1, 'a2, 'a3) phase -> ('a1, 'a2, 'a3) event -> ('a1, 'a2, 'a3) phase
    option **)

let branch_step s a =
  match s with
  | Awaiting_snapshot ->
    (match a with
     | Seal_accepted -> Some Waiting
     | Seal_refused p -> Some (Ready (Failed (p, [])))
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready (Cancelled []))
     | Stopped -> None
     | Recover _ -> Some Awaiting_snapshot
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Waiting ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> Some (Running [])
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready (Cancelled []))
     | Stopped -> None
     | Recover _ -> Some Waiting
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Running j ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted e -> Some (Acting (j, e))
     | Intend_refused _ -> Some (Running j)
     | Settle _ -> None
     | Return d -> Some (Ready (Answered (d, j)))
     | Hand_back -> Some (Ready (Handed_back j))
     | Fail p -> Some (Ready (Failed (p, j)))
     | Stop -> Some (Stopping j)
     | Stopped -> None
     | Recover p ->
       (match j with
        | [] -> Some Waiting
        | _ :: _ -> Some (Ready (Interrupted (p, j))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Acting (j, e) ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle r -> Some (Running (Stdlib.List.append j ((e, r) :: [])))
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Draining (j, e))
     | Stopped -> None
     | Recover p ->
       Some (Ready (Interrupted (p,
         (Stdlib.List.append j ((e, Unknown_receipt) :: [])))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Draining (j, e) ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle r ->
       Some (Ready (Cancelled (Stdlib.List.append j ((e, r) :: []))))
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Draining (j, e))
     | Stopped -> None
     | Recover _ ->
       Some (Ready (Cancelled
         (Stdlib.List.append j ((e, Unknown_receipt) :: []))))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Stopping j ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Stopping j)
     | Stopped -> Some (Ready (Cancelled j))
     | Recover _ -> Some (Ready (Cancelled j))
     | Join_accepted -> None
     | Join_failed _ -> None)
  | Ready o ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Ready o)
     | Stopped -> None
     | Recover _ -> Some (Ready o)
     | Join_accepted -> Some (Joined o)
     | Join_failed _ -> Some (Ready o))
  | Joined o ->
    (match a with
     | Seal_accepted -> None
     | Seal_refused _ -> None
     | Start -> None
     | Intend_granted _ -> None
     | Intend_refused _ -> None
     | Settle _ -> None
     | Return _ -> None
     | Hand_back -> None
     | Fail _ -> None
     | Stop -> Some (Joined o)
     | Stopped -> None
     | Recover _ -> Some (Joined o)
     | Join_accepted -> None
     | Join_failed _ -> None)

(** val outcome_journal : ('a1, 'a2, 'a3) outcome -> 'a3 journal **)

let outcome_journal = function
| Answered (_, j) -> j
| Handed_back j -> j
| Failed (_, j) -> j
| Cancelled j -> j
| Interrupted (_, j) -> j

type 's claim =
| Whole
| Scoped of 's * 's list
| Ordered

(** val scopes_meet : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> bool **)

let scopes_meet scope_conflicts xs ys =
  Stdlib.List.exists (fun x -> Stdlib.List.exists (scope_conflicts x) ys) xs

(** val conflict : ('a1 -> 'a1 -> bool) -> 'a1 claim -> 'a1 claim -> bool **)

let conflict scope_conflicts c d =
  match c with
  | Whole ->
    (match d with
     | Whole -> true
     | Scoped (_, _) -> true
     | Ordered -> false)
  | Scoped (x, xs) ->
    (match d with
     | Whole -> true
     | Scoped (y, ys) -> scopes_meet scope_conflicts (x :: xs) (y :: ys)
     | Ordered -> false)
  | Ordered ->
    (match d with
     | Whole -> false
     | Scoped (_, _) -> false
     | Ordered -> false)

type ('l, 't, 'b) holder =
| Branch_holder of 'b * 'l
| Main_holder of 'l * 't

type ('s, 'l, 't) main_slot_state =
| Main_free
| Main_waiting of 'l * 't * 's claim

type ('s, 'l, 't, 'b) arbiter = { held : (('l, 't, 'b) holder * 's claim) list;
                                  cur : 'l option;
                                  main_slot : ('s, 'l, 't) main_slot_state }

type ('s, 'l, 't, 'b) arbiter_event =
| Branch_asks of 'b * 'l * 's claim
| Main_asks of 'l * 't * 's claim
| Branch_done of 'b * 'l
| Main_done of 'l * 't
| Main_withdraws of 'l * 't
| Lifetime_begins of 'l
| Server_start

type reason =
| Held_elsewhere
| Unknown_scope
| Not_authorized
| Already_waiting

type answer =
| Granted
| Queued
| Refused of reason
| Released
| Main_granted
| Wait_ended
| Recorded

(** val same_holder :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    ('a1, 'a2, 'a3) holder -> ('a1, 'a2, 'a3) holder -> bool **)

let same_holder l_eq_dec t_eq_dec b_eq_dec h h' =
  match h with
  | Branch_holder (b, l) ->
    (match h' with
     | Branch_holder (b', l') ->
       if b_eq_dec b b' then if l_eq_dec l l' then true else false else false
     | Main_holder (_, _) -> false)
  | Main_holder (l, t) ->
    (match h' with
     | Branch_holder (_, _) -> false
     | Main_holder (l', t') ->
       if l_eq_dec l l' then if t_eq_dec t t' then true else false else false)

(** val without :
    ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) -> ('a4 -> 'a4 -> bool) ->
    ('a2, 'a3, 'a4) holder -> (('a2, 'a3, 'a4) holder * 'a1 claim) list ->
    (('a2, 'a3, 'a4) holder * 'a1 claim) list **)

let without l_eq_dec t_eq_dec b_eq_dec h hs =
  Stdlib.List.filter (fun hc ->
    negb (same_holder l_eq_dec t_eq_dec b_eq_dec (fst hc) h)) hs

(** val clashes :
    ('a1 -> 'a1 -> bool) -> 'a1 claim -> (('a2, 'a3, 'a4) holder * 'a1 claim)
    list -> bool **)

let clashes scope_conflicts c hs =
  Stdlib.List.exists (fun hc -> conflict scope_conflicts c (snd hc)) hs

(** val current : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool **)

let current l_eq_dec cr l =
  match cr with
  | Some l' -> if l_eq_dec l l' then true else false
  | None -> false

(** val grant :
    ('a2, 'a3, 'a4) holder -> 'a1 claim -> ('a1, 'a2, 'a3, 'a4) arbiter ->
    ('a1, 'a2, 'a3, 'a4) arbiter **)

let grant h c s =
  { held = ((h, c) :: s.held); cur = s.cur; main_slot = s.main_slot }

(** val empty_arbiter : ('a1, 'a2, 'a3, 'a4) arbiter **)

let empty_arbiter =
  { held = []; cur = None; main_slot = Main_free }

(** val wake :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    ('a4 -> 'a4 -> bool) -> (('a2, 'a3, 'a4) holder * 'a1 claim) list -> 'a2
    option -> 'a2 -> 'a3 -> 'a1 claim -> ('a1, 'a2, 'a3, 'a4) arbiter * answer **)

let wake scope_conflicts l_eq_dec t_eq_dec b_eq_dec hs cr lw tw cw =
  if clashes scope_conflicts cw
       (without l_eq_dec t_eq_dec b_eq_dec (Main_holder (lw, tw)) hs)
  then ({ held = hs; cur = cr; main_slot = (Main_waiting (lw, tw, cw)) },
         Released)
  else ({ held = (((Main_holder (lw, tw)), cw) :: hs); cur = cr; main_slot =
         Main_free }, Main_granted)

(** val arbiter_step :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a3 -> bool) ->
    ('a4 -> 'a4 -> bool) -> ('a1, 'a2, 'a3, 'a4) arbiter -> ('a1, 'a2, 'a3,
    'a4) arbiter_event -> ('a1, 'a2, 'a3, 'a4) arbiter * answer **)

let arbiter_step scope_conflicts l_eq_dec t_eq_dec b_eq_dec s = function
| Branch_asks (b, l, c) ->
  if current l_eq_dec s.cur l
  then (match c with
        | Whole -> (s, (Refused Unknown_scope))
        | Scoped (_, _) ->
          if clashes scope_conflicts c
               (without l_eq_dec t_eq_dec b_eq_dec (Branch_holder (b, l))
                 s.held)
          then (s, (Refused Held_elsewhere))
          else (match s.main_slot with
                | Main_free -> ((grant (Branch_holder (b, l)) c s), Granted)
                | Main_waiting (_, _, cw) ->
                  if conflict scope_conflicts c cw
                  then (s, (Refused Held_elsewhere))
                  else ((grant (Branch_holder (b, l)) c s), Granted))
        | Ordered -> ((grant (Branch_holder (b, l)) c s), Granted))
  else (s, (Refused Not_authorized))
| Main_asks (l, t, c) ->
  if current l_eq_dec s.cur l
  then (match s.main_slot with
        | Main_free ->
          if clashes scope_conflicts c
               (without l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t))
                 s.held)
          then ({ held = s.held; cur = s.cur; main_slot = (Main_waiting (l,
                 t, c)) }, Queued)
          else ((grant (Main_holder (l, t)) c s), Granted)
        | Main_waiting (_, _, _) -> (s, (Refused Already_waiting)))
  else (s, (Refused Not_authorized))
| Branch_done (b, l) ->
  (match s.main_slot with
   | Main_free ->
     ({ held =
       (without l_eq_dec t_eq_dec b_eq_dec (Branch_holder (b, l)) s.held);
       cur = s.cur; main_slot = Main_free }, Released)
   | Main_waiting (lw, tw, cw) ->
     wake scope_conflicts l_eq_dec t_eq_dec b_eq_dec
       (without l_eq_dec t_eq_dec b_eq_dec (Branch_holder (b, l)) s.held)
       s.cur lw tw cw)
| Main_done (l, t) ->
  (match s.main_slot with
   | Main_free ->
     ({ held =
       (without l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t)) s.held);
       cur = s.cur; main_slot = Main_free }, Released)
   | Main_waiting (lw, tw, cw) ->
     if same_holder l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t))
          (Main_holder (lw, tw))
     then ({ held =
            (without l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t)) s.held);
            cur = s.cur; main_slot = Main_free }, Wait_ended)
     else wake scope_conflicts l_eq_dec t_eq_dec b_eq_dec
            (without l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t)) s.held)
            s.cur lw tw cw)
| Main_withdraws (l, t) ->
  (match s.main_slot with
   | Main_free -> (s, Recorded)
   | Main_waiting (lw, tw, _) ->
     if same_holder l_eq_dec t_eq_dec b_eq_dec (Main_holder (l, t))
          (Main_holder (lw, tw))
     then ({ held = s.held; cur = s.cur; main_slot = Main_free }, Wait_ended)
     else (s, Recorded))
| Lifetime_begins l ->
  if current l_eq_dec s.cur l
  then (s, Recorded)
  else (match s.main_slot with
        | Main_free ->
          ({ held = s.held; cur = (Some l); main_slot = Main_free }, Recorded)
        | Main_waiting (_, _, _) ->
          ({ held = s.held; cur = (Some l); main_slot = Main_free },
            Wait_ended))
| Server_start ->
  (match s.main_slot with
   | Main_free -> (empty_arbiter, Recorded)
   | Main_waiting (_, _, _) -> (empty_arbiter, Wait_ended))

type origin =
| Channel
| Not_channel

type target =
| Answer_confirmed
| Answer_unknown
| Hand_to_turn
| Parent_queue

type reply_seen =
| Seen_none
| Seen_unknown
| Seen_confirmed

(** val stronger : reply_seen -> reply_seen -> reply_seen **)

let stronger x y =
  match x with
  | Seen_none ->
    (match y with
     | Seen_none -> Seen_none
     | Seen_unknown -> Seen_unknown
     | Seen_confirmed -> Seen_confirmed)
  | Seen_unknown ->
    (match y with
     | Seen_none -> Seen_unknown
     | Seen_unknown -> Seen_unknown
     | Seen_confirmed -> Seen_confirmed)
  | Seen_confirmed ->
    (match y with
     | Seen_none -> Seen_confirmed
     | Seen_unknown -> Seen_confirmed
     | Seen_confirmed -> Seen_confirmed)

(** val receipt_seen : receipt -> reply_seen **)

let receipt_seen = function
| Confirmed -> Seen_confirmed
| Not_applied -> Seen_none
| Unknown_receipt -> Seen_unknown

(** val replies_seen : ('a1 -> bool) -> ('a1 * receipt) list -> reply_seen **)

let replies_seen is_reply =
  let rec replies_seen0 = function
  | [] -> Seen_none
  | p :: rest ->
    let (e, r) = p in
    if is_reply e
    then stronger (receipt_seen r) (replies_seen0 rest)
    else replies_seen0 rest
  in replies_seen0

(** val after_join :
    ('a3 -> bool) -> origin -> ('a1, 'a2, 'a3) outcome -> target **)

let after_join is_reply g o =
  match g with
  | Channel ->
    (match replies_seen is_reply (outcome_journal o) with
     | Seen_none -> Hand_to_turn
     | Seen_unknown -> Answer_unknown
     | Seen_confirmed -> Answer_confirmed)
  | Not_channel -> Parent_queue
