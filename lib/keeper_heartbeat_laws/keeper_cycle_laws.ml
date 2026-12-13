
(** val collect :
    ('a1 -> bool) -> 'a1 list -> bool -> 'a1 list -> bool * 'a1 list **)

let collect scheduled =
  let rec collect0 rows seen rev =
    match rows with
    | [] -> (seen, (Stdlib.List.rev_append rev []))
    | h :: t ->
      if scheduled h then collect0 t true rev else collect0 t seen (h :: rev)
  in collect0

(** val separate : ('a1 -> bool) -> 'a1 list -> bool * 'a1 list **)

let separate scheduled rows =
  collect scheduled rows false []

type wake =
| Periodic
| Attention
| Deferred of bool

(** val at_boundary : wake -> bool **)

let at_boundary = function
| Periodic -> true
| Attention -> false
| Deferred due -> due

(** val deferred : wake -> bool **)

let deferred = function
| Periodic -> false
| Attention -> false
| Deferred _ -> true

type inputs = { source : wake; paused : bool; reactive_enabled : bool;
                proactive_enabled : bool; queued_schedule : bool;
                observed_schedule : bool; approval_carried : bool }

(** val requested : inputs -> bool **)

let requested s =
  (||) s.queued_schedule s.observed_schedule

type duty =
| Inspect_backlog
| Serve_schedule
| Carry_approval
| Resume_lane

(** val duties : bool -> bool -> bool -> bool -> duty list **)

let duties backlog due approval resume =
  let tail = if resume then Resume_lane :: [] else [] in
  let tail0 = if approval then Carry_approval :: tail else tail in
  let tail1 = if due then Serve_schedule :: tail0 else tail0 in
  if backlog then Inspect_backlog :: tail1 else tail1

type refusal =
| Reactions_disabled
| Autonomy_disabled
| No_boundary

type 'a choice =
| Paused of bool
| React of 'a * 'a list * duty list
| Autonomous of bool * duty list
| Skip of refusal

(** val reactive_work : inputs -> duty list **)

let reactive_work s =
  duties ((&&) (at_boundary s.source) s.proactive_enabled) (requested s)
    s.approval_carried (deferred s.source)

(** val autonomous_work : inputs -> duty list **)

let autonomous_work s =
  duties true (requested s) s.approval_carried false

(** val authorized : inputs -> bool **)

let authorized s =
  (||) ((||) (requested s) (deferred s.source))
    ((&&) (at_boundary s.source)
      ((||) s.proactive_enabled s.approval_carried))

(** val fallback : inputs -> bool -> 'a1 choice **)

let fallback s suppressed =
  if authorized s
  then Autonomous ((deferred s.source), (autonomous_work s))
  else if suppressed
       then Skip Reactions_disabled
       else if s.proactive_enabled
            then Skip No_boundary
            else Skip Autonomy_disabled

(** val pending : 'a1 list -> bool **)

let pending = function
| [] -> false
| _ :: _ -> true

(** val decide : inputs -> 'a1 list -> 'a1 choice **)

let decide s reactions =
  if s.paused
  then Paused (pending reactions)
  else (match reactions with
        | [] -> fallback s false
        | h :: t ->
          if s.reactive_enabled
          then React (h, t, (reactive_work s))
          else fallback s true)
