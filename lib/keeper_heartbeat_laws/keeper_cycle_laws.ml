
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
                observed_schedule : bool; carried : bool }

(** val requested : inputs -> bool **)

let requested s =
  (||) s.queued_schedule s.observed_schedule

type duty =
| Inspect_backlog
| Serve_schedule
| Serve_carried
| Resume_lane

(** val duties : bool -> bool -> bool -> bool -> duty list **)

let duties backlog due carry resume =
  let tail = if resume then Resume_lane :: [] else [] in
  let tail0 = if carry then Serve_carried :: tail else tail in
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
    s.carried (deferred s.source)

(** val autonomous_work : inputs -> duty list **)

let autonomous_work s =
  duties true (requested s) s.carried false

(** val authorized : inputs -> bool **)

let authorized s =
  (||) ((||) (requested s) (deferred s.source))
    ((&&) (at_boundary s.source) ((||) s.proactive_enabled s.carried))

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

module Cadence =
 struct
  type status =
  | Succeeded
  | Failed
  | Without_turn
  | Blocked
  | Rejected
  | Interrupted
  | Crashed
  | Busy
  | Rested

  type channel =
  | Reactive
  | Scheduled
  | Undecided

  (** val served : status -> bool -> bool -> bool **)

  let served result acked has_schedule =
    match result with
    | Succeeded -> (&&) acked has_schedule
    | Failed -> false
    | Without_turn -> false
    | Blocked -> false
    | Rejected -> false
    | Interrupted -> false
    | Crashed -> false
    | Busy -> false
    | Rested -> false

  (** val ran : status -> bool **)

  let ran = function
  | Succeeded -> true
  | Failed -> true
  | Without_turn -> false
  | Blocked -> false
  | Rejected -> false
  | Interrupted -> true
  | Crashed -> true
  | Busy -> false
  | Rested -> false

  (** val reaction : status -> channel -> bool **)

  let reaction result = function
  | Reactive -> ran result
  | Scheduled -> false
  | Undecided -> false

  (** val retry_at_boundary : status -> channel -> bool **)

  let retry_at_boundary result ch =
    match result with
    | Succeeded -> false
    | Failed -> reaction result ch
    | Without_turn -> false
    | Blocked -> false
    | Rejected -> false
    | Interrupted -> reaction result ch
    | Crashed -> reaction result ch
    | Busy -> false
    | Rested -> false

  type action =
  | Keep
  | Pull_in
  | Reaction_at_boundary
  | Schedule_alone
  | Self_wake
  | Hold_stage

  (** val settle :
      bool -> bool -> wake -> status -> channel -> bool -> action **)

  let settle rollover stall_retry w result ch delivered =
    if (||) rollover stall_retry
    then Keep
    else if reaction result ch
         then if (||) delivered (at_boundary w)
              then Reaction_at_boundary
              else Pull_in
         else if delivered
              then Schedule_alone
              else (match w with
                    | Periodic ->
                      (match ch with
                       | Reactive -> Self_wake
                       | Scheduled -> Self_wake
                       | Undecided -> Hold_stage)
                    | Attention -> Keep
                    | Deferred periodic_due ->
                      if periodic_due then Hold_stage else Keep)

  type route =
  | Resume
  | Waiting
  | Ordinary

  type launch =
  | Immediately
  | Inspect_pending
  | Sleep

  (** val next_cycle : route -> bool -> bool -> launch **)

  let next_cycle path rollover acked =
    match path with
    | Resume -> Immediately
    | Waiting -> if acked then Inspect_pending else Sleep
    | Ordinary ->
      if rollover
      then Immediately
      else if acked then Inspect_pending else Sleep

  type ('stage, 'activity) policy = { initial : 'stage; quiet : 'activity;
                                      reacted : 'activity;
                                      effective : (bool -> 'stage -> 'stage);
                                      next_stage : ('activity -> 'stage ->
                                                   'stage) }

  (** val initial : ('a1, 'a2) policy -> 'a1 **)

  let initial p =
    p.initial

  (** val quiet : ('a1, 'a2) policy -> 'a2 **)

  let quiet p =
    p.quiet

  (** val reacted : ('a1, 'a2) policy -> 'a2 **)

  let reacted p =
    p.reacted

  (** val effective : ('a1, 'a2) policy -> bool -> 'a1 -> 'a1 **)

  let effective p =
    p.effective

  (** val next_stage : ('a1, 'a2) policy -> 'a2 -> 'a1 -> 'a1 **)

  let next_stage p =
    p.next_stage

  type ('b, 't, 's, 'a) idle = { boundary : 'b; boundary_stage : 's;
                                 first_reaction_at : 't option;
                                 since_self_wake : 'a }

  (** val boundary : ('a1, 'a2, 'a3, 'a4) idle -> 'a1 **)

  let boundary i =
    i.boundary

  (** val boundary_stage : ('a1, 'a2, 'a3, 'a4) idle -> 'a3 **)

  let boundary_stage i =
    i.boundary_stage

  (** val first_reaction_at : ('a1, 'a2, 'a3, 'a4) idle -> 'a2 option **)

  let first_reaction_at i =
    i.first_reaction_at

  (** val since_self_wake : ('a1, 'a2, 'a3, 'a4) idle -> 'a4 **)

  let since_self_wake i =
    i.since_self_wake

  (** val reset : 'a1 -> 'a3 -> 'a4 -> ('a1, 'a2, 'a3, 'a4) idle **)

  let reset b s a =
    { boundary = b; boundary_stage = s; first_reaction_at = None;
      since_self_wake = a }

  (** val stage : ('a3, 'a4) policy -> ('a1, 'a2, 'a3, 'a4) idle -> 'a3 **)

  let stage p i =
    p.effective
      (match i.first_reaction_at with
       | Some _ -> true
       | None -> false)
      i.boundary_stage

  (** val advance :
      ('a3, 'a4) policy -> 'a2 -> 'a1 -> action -> ('a1, 'a2, 'a3, 'a4) idle
      -> ('a1, 'a2, 'a3, 'a4) idle **)

  let advance p now completed act i =
    match act with
    | Keep -> i
    | Pull_in ->
      { boundary = i.boundary; boundary_stage = i.boundary_stage;
        first_reaction_at =
        (match i.first_reaction_at with
         | Some t -> Some t
         | None -> Some now);
        since_self_wake = p.reacted }
    | Reaction_at_boundary -> reset completed p.initial p.reacted
    | Schedule_alone -> reset completed p.initial i.since_self_wake
    | Self_wake ->
      reset completed (p.next_stage i.since_self_wake (stage p i)) p.quiet
    | Hold_stage -> reset completed (stage p i) i.since_self_wake
 end

module Receipt =
 struct
  type terminal =
  | Retained
  | Left_for_next
  | Withdrawn
  | Followup_failed
  | Confirmed

  (** val resolved : terminal -> bool **)

  let resolved = function
  | Retained -> false
  | Left_for_next -> true
  | Withdrawn -> true
  | Followup_failed -> true
  | Confirmed -> true

  (** val ended : terminal -> bool **)

  let ended = function
  | Retained -> false
  | Left_for_next -> false
  | Withdrawn -> true
  | Followup_failed -> true
  | Confirmed -> true

  (** val confirmed : terminal -> bool **)

  let confirmed = function
  | Retained -> false
  | Left_for_next -> false
  | Withdrawn -> false
  | Followup_failed -> false
  | Confirmed -> true

  type batch =
  | Incomplete
  | Released
  | Delivered

  (** val summarize : terminal list -> batch **)

  let summarize ts = match ts with
  | [] -> Incomplete
  | _ :: _ ->
    if forallb confirmed ts
    then Delivered
    else if (&&) (forallb resolved ts) (existsb ended ts)
         then Released
         else Incomplete

  (** val settled : batch -> bool **)

  let settled = function
  | Incomplete -> false
  | Released -> true
  | Delivered -> true

  (** val complete : batch -> bool **)

  let complete = function
  | Incomplete -> false
  | Released -> false
  | Delivered -> true
 end

module Checkpoint =
 struct
  type source =
  | Attention_delivered
  | Preserve_and_rotate

  type action =
  | Attempt_ack
  | Keep_pending
  | Release_withdrawn

  (** val may_ack : source -> bool **)

  let may_ack = function
  | Attention_delivered -> true
  | Preserve_and_rotate -> false

  (** val decide : source -> bool -> action **)

  let decide src withdrawn =
    if may_ack src
    then Attempt_ack
    else if withdrawn then Release_withdrawn else Keep_pending
 end

module Exit =
 struct
  type ('meta, 'route) outcome =
  | Completed of 'meta
  | Checkpointed
  | Rolled_over
  | Input_required
  | Failed of 'route
  | Rested
  | Without_turn

  type disposition =
  | Batch_ack_completed
  | Batch_ack_attention_only
  | Batch_no_action

  type 'route settlement =
  | Recorded
  | After_answer of 'route
  | Pending

  type 'meta report =
  | Success of 'meta option
  | Failure
  | Rest
  | Inactive
  | Queue_failure

  (** val records : disposition -> bool **)

  let records = function
  | Batch_ack_completed -> true
  | Batch_ack_attention_only -> true
  | Batch_no_action -> false

  (** val batch : ('a1, 'a2) outcome -> disposition **)

  let batch = function
  | Completed _ -> Batch_ack_completed
  | Checkpointed -> Batch_ack_attention_only
  | Rolled_over -> Batch_no_action
  | Input_required -> Batch_no_action
  | Failed _ -> Batch_no_action
  | Rested -> Batch_no_action
  | Without_turn -> Batch_no_action

  (** val continuation :
      ('a2 -> bool) -> ('a1, 'a2) outcome -> 'a2 settlement **)

  let continuation observed x = match x with
  | Completed _ -> if records (batch x) then Recorded else Pending
  | Checkpointed -> if records (batch x) then Recorded else Pending
  | Rolled_over -> if records (batch x) then Recorded else Pending
  | Input_required -> if records (batch x) then Recorded else Pending
  | Failed r -> if observed r then After_answer r else Pending
  | Rested -> if records (batch x) then Recorded else Pending
  | Without_turn -> if records (batch x) then Recorded else Pending

  (** val finish : ('a1, 'a2) outcome -> bool -> 'a1 report **)

  let finish x = function
  | true -> Queue_failure
  | false ->
    (match x with
     | Completed meta -> Success (Some meta)
     | Checkpointed -> Success None
     | Rolled_over -> Success None
     | Input_required -> Success None
     | Failed _ -> Failure
     | Rested -> Rest
     | Without_turn -> Inactive)
 end
