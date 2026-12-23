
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

(** val firstn : int -> 'a1 list -> 'a1 list **)

let firstn n =
  let rec firstn0 n0 l =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> [])
      (fun n1 -> match l with
                 | [] -> []
                 | a :: l0 -> a :: (firstn0 n1 l0))
      n0
  in firstn0 n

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

type owner_kind =
| OK_Keeper
| OK_Group
| OK_Addon
| OK_Fusion
| OK_Walk
| OK_Other

type out_kind =
| OP_All
| OP_Turn_closed
| OP_All_idle
| OP_Action_completed
| OP_Addon_output
| OP_Fusion_settled
| OP_Fusion_degraded
| OP_Walk_end
| OP_Other

type filter_kind =
| FL_None
| FL_Addon_output_ref
| FL_Fusion_run_ref
| FL_Walk_result_ref
| FL_Other

type heard =
| H_Nothing
| H_Turn_end
| H_All_idle
| H_Turn_end_and_all_idle
| H_Action_end
| H_Addon_work_end
| H_Fusion_end
| H_Walk_end

(** val hears : owner_kind -> out_kind -> filter_kind -> heard **)

let hears o p f =
  match o with
  | OK_Keeper ->
    (match f with
     | FL_None ->
       (match p with
        | OP_All -> H_Turn_end
        | OP_Turn_closed -> H_Turn_end
        | OP_All_idle -> H_Nothing
        | OP_Action_completed -> H_Nothing
        | OP_Addon_output -> H_Nothing
        | OP_Fusion_settled -> H_Nothing
        | OP_Fusion_degraded -> H_Nothing
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Addon_output_ref -> H_Nothing
     | FL_Fusion_run_ref -> H_Nothing
     | FL_Walk_result_ref -> H_Nothing
     | FL_Other -> H_Nothing)
  | OK_Group ->
    (match f with
     | FL_None ->
       (match p with
        | OP_All -> H_Turn_end_and_all_idle
        | OP_Turn_closed -> H_Turn_end
        | OP_All_idle -> H_All_idle
        | OP_Action_completed -> H_Nothing
        | OP_Addon_output -> H_Nothing
        | OP_Fusion_settled -> H_Nothing
        | OP_Fusion_degraded -> H_Nothing
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Addon_output_ref -> H_Nothing
     | FL_Fusion_run_ref -> H_Nothing
     | FL_Walk_result_ref -> H_Nothing
     | FL_Other -> H_Nothing)
  | OK_Addon ->
    (match f with
     | FL_None ->
       (match p with
        | OP_All -> H_Addon_work_end
        | OP_Turn_closed -> H_Nothing
        | OP_All_idle -> H_Nothing
        | OP_Action_completed -> H_Action_end
        | OP_Addon_output -> H_Addon_work_end
        | OP_Fusion_settled -> H_Nothing
        | OP_Fusion_degraded -> H_Nothing
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Addon_output_ref ->
       (match p with
        | OP_All -> H_Addon_work_end
        | OP_Turn_closed -> H_Nothing
        | OP_All_idle -> H_Nothing
        | OP_Action_completed -> H_Action_end
        | OP_Addon_output -> H_Addon_work_end
        | OP_Fusion_settled -> H_Nothing
        | OP_Fusion_degraded -> H_Nothing
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Fusion_run_ref -> H_Nothing
     | FL_Walk_result_ref -> H_Nothing
     | FL_Other -> H_Nothing)
  | OK_Fusion ->
    (match f with
     | FL_None ->
       (match p with
        | OP_All -> H_Fusion_end
        | OP_Turn_closed -> H_Nothing
        | OP_All_idle -> H_Nothing
        | OP_Action_completed -> H_Nothing
        | OP_Addon_output -> H_Nothing
        | OP_Fusion_settled -> H_Fusion_end
        | OP_Fusion_degraded -> H_Fusion_end
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Addon_output_ref -> H_Nothing
     | FL_Fusion_run_ref ->
       (match p with
        | OP_All -> H_Fusion_end
        | OP_Turn_closed -> H_Nothing
        | OP_All_idle -> H_Nothing
        | OP_Action_completed -> H_Nothing
        | OP_Addon_output -> H_Nothing
        | OP_Fusion_settled -> H_Fusion_end
        | OP_Fusion_degraded -> H_Fusion_end
        | OP_Walk_end -> H_Nothing
        | OP_Other -> H_Nothing)
     | FL_Walk_result_ref -> H_Nothing
     | FL_Other -> H_Nothing)
  | OK_Walk ->
    (match p with
     | OP_All -> H_Nothing
     | OP_Turn_closed -> H_Nothing
     | OP_All_idle -> H_Nothing
     | OP_Action_completed -> H_Nothing
     | OP_Addon_output -> H_Nothing
     | OP_Fusion_settled -> H_Nothing
     | OP_Fusion_degraded -> H_Nothing
     | OP_Walk_end ->
       (match f with
        | FL_None -> H_Walk_end
        | FL_Addon_output_ref -> H_Nothing
        | FL_Fusion_run_ref -> H_Nothing
        | FL_Walk_result_ref -> H_Walk_end
        | FL_Other -> H_Nothing)
     | OP_Other -> H_Nothing)
  | OK_Other -> H_Nothing

type in_kind =
| IP_Keeper_inbox
| IP_Group
| IP_Addon_act
| IP_Addon_refresh
| IP_Fusion_deliberate
| IP_Walk_run

type wake_kind =
| WK_Now
| WK_At_tick
| WK_Carry

type started =
| S_Nothing
| S_Turn
| S_Action
| S_Refresh
| S_Deliberation
| S_Walk

(** val starts : in_kind -> wake_kind -> started **)

let starts i w =
  match i with
  | IP_Keeper_inbox ->
    (match w with
     | WK_Now -> S_Turn
     | WK_At_tick -> S_Turn
     | WK_Carry -> S_Nothing)
  | IP_Group ->
    (match w with
     | WK_Now -> S_Turn
     | WK_At_tick -> S_Turn
     | WK_Carry -> S_Nothing)
  | IP_Addon_act -> S_Action
  | IP_Addon_refresh -> S_Refresh
  | IP_Fusion_deliberate -> S_Deliberation
  | IP_Walk_run -> S_Walk

type work =
| W_Turn
| W_Action
| W_Refresh
| W_Deliberation
| W_Walk

(** val follows : work -> heard -> bool -> bool **)

let follows w h same_action =
  match w with
  | W_Turn ->
    (match h with
     | H_Nothing -> false
     | H_Turn_end -> true
     | H_All_idle -> true
     | H_Turn_end_and_all_idle -> true
     | H_Action_end -> false
     | H_Addon_work_end -> false
     | H_Fusion_end -> false
     | H_Walk_end -> false)
  | W_Action ->
    (match h with
     | H_Nothing -> false
     | H_Turn_end -> false
     | H_All_idle -> false
     | H_Turn_end_and_all_idle -> false
     | H_Action_end -> same_action
     | H_Addon_work_end -> true
     | H_Fusion_end -> false
     | H_Walk_end -> false)
  | W_Refresh ->
    (match h with
     | H_Nothing -> false
     | H_Turn_end -> false
     | H_All_idle -> false
     | H_Turn_end_and_all_idle -> false
     | H_Action_end -> false
     | H_Addon_work_end -> true
     | H_Fusion_end -> false
     | H_Walk_end -> false)
  | W_Deliberation ->
    (match h with
     | H_Nothing -> false
     | H_Turn_end -> false
     | H_All_idle -> false
     | H_Turn_end_and_all_idle -> false
     | H_Action_end -> false
     | H_Addon_work_end -> false
     | H_Fusion_end -> true
     | H_Walk_end -> false)
  | W_Walk ->
    (match h with
     | H_Nothing -> false
     | H_Turn_end -> false
     | H_All_idle -> false
     | H_Turn_end_and_all_idle -> false
     | H_Action_end -> false
     | H_Addon_work_end -> false
     | H_Fusion_end -> false
     | H_Walk_end -> true)

(** val asks : work -> started -> bool **)

let asks w = function
| S_Nothing -> false
| S_Turn -> true
| S_Action -> true
| S_Refresh -> true
| S_Deliberation ->
  (match w with
   | W_Turn -> false
   | W_Action -> true
   | W_Refresh -> true
   | W_Deliberation -> true
   | W_Walk -> true)
| S_Walk ->
  (match w with
   | W_Turn -> false
   | W_Action -> true
   | W_Refresh -> true
   | W_Deliberation -> true
   | W_Walk -> true)

(** val leaves_out : heard -> bool -> bool -> bool **)

let leaves_out h exclude_actor receiver_is_actor =
  match h with
  | H_Nothing -> false
  | H_Turn_end -> (&&) exclude_actor receiver_is_actor
  | H_All_idle -> false
  | H_Turn_end_and_all_idle -> false
  | H_Action_end -> false
  | H_Addon_work_end -> false
  | H_Fusion_end -> false
  | H_Walk_end -> false

(** val continues :
    work -> heard -> bool -> started -> bool -> bool -> bool **)

let continues w h same_action s exclude_actor receiver_is_actor =
  (&&) ((&&) (follows w h same_action) (asks w s))
    (negb (leaves_out h exclude_actor receiver_is_actor))

(** val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let mem eqb =
  let rec mem0 x = function
  | [] -> false
  | y :: l' -> if eqb x y then true else mem0 x l'
  in mem0

(** val add_new :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list * 'a1 list **)

let add_new eqb =
  let rec add_new0 xs seen =
    match xs with
    | [] -> ([], seen)
    | x :: xs' ->
      if mem eqb x seen
      then add_new0 xs' seen
      else let (fresh, seen') = add_new0 xs' (x :: seen) in
           ((x :: fresh), seen')
  in add_new0

(** val closure :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 list) -> 'a1 list -> 'a1 list -> 'a1
    list -> 'a1 list **)

let closure eqb succ =
  let rec closure0 fuel frontier seen =
    match fuel with
    | [] -> seen
    | _ :: fuel' ->
      let (l, seen') = add_new eqb (flat_map succ frontier) seen in
      (match l with
       | [] -> seen
       | x :: fresh -> closure0 fuel' (x :: fresh) seen')
  in closure0

(** val reached_from :
    ('a1 -> 'a1 -> bool) -> ('a1 -> 'a1 list) -> 'a1 list -> 'a1 -> 'a1 list **)

let reached_from eqb succ nodes start =
  closure eqb succ nodes (start :: []) (start :: [])

(** val hold :
    ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> (unit -> 'a1 list) -> bool **)

let hold eqb edge turn walk =
  if edge then mem eqb turn (walk ()) else false

module Recipients =
 struct
  type 'u authority =
  | Operator
  | Owned of 'u
  | Shared

  type standing =
  | Active
  | Inactive
  | Unread_owner

  type 'u receiver =
  | Open
  | Person of 'u
  | Disabled
  | Unread

  type withhold =
  | Operator_patch_required
  | Owner_mismatch
  | Patch_owner_inactive

  type verdict =
  | Allow of bool
  | Await
  | Withhold of withhold

  (** val admission :
      ('a1 -> 'a1 -> bool) -> ('a1 -> standing) -> 'a1 authority -> (unit ->
      'a1 receiver) -> verdict **)

  let admission same standing_of a r =
    match a with
    | Operator -> Allow true
    | Owned u ->
      (match standing_of u with
       | Active ->
         (match r () with
          | Open -> Allow false
          | Person v ->
            if same u v then Allow true else Withhold Owner_mismatch
          | Disabled -> Withhold Operator_patch_required
          | Unread -> Await)
       | Inactive -> Withhold Patch_owner_inactive
       | Unread_owner -> Await)
    | Shared ->
      (match r () with
       | Open -> Allow false
       | Person _ -> Withhold Operator_patch_required
       | Disabled -> Withhold Operator_patch_required
       | Unread -> Await)

  (** val admitted : verdict -> bool **)

  let admitted = function
  | Allow _ -> true
  | Await -> false
  | Withhold _ -> false

  (** val awaits : verdict -> bool **)

  let awaits = function
  | Allow _ -> false
  | Await -> true
  | Withhold _ -> false

  (** val eligible :
      ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> 'a1 list **)

  let eligible can_receive continues0 xs =
    filter (fun x -> (&&) (can_receive x) (continues0 x)) xs

  (** val targets :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 list -> bool) -> 'a1 list -> 'a1
      list **)

  let targets can_receive continues0 enough0 xs =
    let ys = eligible can_receive continues0 xs in
    if enough0 ys then ys else []

  type receipt =
  | Receipt_found
  | Receipt_absent
  | Receipt_unread

  (** val survey : ('a1 -> receipt) -> 'a1 list -> 'a1 list * bool **)

  let survey lookup =
    let rec survey0 = function
    | [] -> ([], false)
    | x :: rest ->
      let fact = lookup x in
      let (owners, gap0) = survey0 rest in
      (match fact with
       | Receipt_found -> ((x :: owners), gap0)
       | Receipt_absent -> (owners, gap0)
       | Receipt_unread -> (owners, true))
    in survey0

  (** val remaining :
      ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

  let remaining equal owners ranked =
    filter (fun k -> negb (mem equal k owners)) ranked

  (** val assign :
      ('a1 -> 'a1 -> bool) -> ('a1 -> receipt) -> int -> 'a1 list -> (unit ->
      'a1 list) -> 'a1 list option **)

  let assign equal lookup required names rank =
    let (owners, gap0) = survey lookup names in
    if (<=) required (Stdlib.List.length owners)
    then Some (firstn required owners)
    else if gap0
         then None
         else Some
                (app owners
                  (firstn
                    ((fun a b -> if a <= b then 0 else a - b) required
                      (Stdlib.List.length owners))
                    (remaining equal owners (rank ()))))

  (** val enough : int -> int -> int -> bool **)

  let enough required present possible0 =
    (<=) ((fun a b -> if a <= b then 0 else a - b) required present) possible0

  type gap =
  | Delivery_history
  | Membership
  | Sending_group

  type 'a allocation =
  | Assigned of 'a list
  | Insufficient
  | Wait of gap

  (** val absent : ('a1 -> receipt) -> 'a1 -> bool **)

  let absent lookup x =
    match lookup x with
    | Receipt_found -> false
    | Receipt_absent -> true
    | Receipt_unread -> false

  (** val replaces : ('a1 -> receipt) -> 'a1 list -> 'a1 list -> bool **)

  let replaces lookup possible0 chosen =
    match possible0 with
    | [] -> false
    | _ :: _ ->
      (&&) (existsb (absent lookup) chosen)
        (existsb (fun x -> negb (absent lookup x)) possible0)

  (** val allocate :
      ('a1 -> 'a1 -> bool) -> ('a1 -> receipt) -> int -> 'a1 list -> 'a1 list
      -> 'a1 list -> (unit -> 'a1 list) -> 'a1 allocation **)

  let allocate equal lookup required names possible0 aliases rank =
    if (<=) required (Stdlib.List.length names)
    then (match assign equal lookup required names rank with
          | Some chosen ->
            if replaces lookup (app aliases possible0) chosen
            then Wait Delivery_history
            else Assigned chosen
          | None -> Wait Delivery_history)
    else if enough required (Stdlib.List.length names)
              (Stdlib.List.length possible0)
         then Wait Membership
         else Insufficient
 end

module Tick =
 struct
  type row =
  | First_start
  | Cable_row of bool
  | Other_row

  (** val opens_on_a_persons_runtime : row -> bool **)

  let opens_on_a_persons_runtime = function
  | First_start -> true
  | Cable_row vouched -> vouched
  | Other_row -> false

  type 'w writer =
  | Scheduler_writes of 'w
  | Cable_writes
  | Owner_not_read
  | Reply_needs_a_waking_cable
  | Reply_has_no_row

  (** val writer_of :
      'a2 option -> bool -> 'a1 Recipients.receiver -> 'a2 writer **)

  let writer_of waking needs_reply = function
  | Recipients.Open ->
    (match waking with
     | Some wake -> Scheduler_writes wake
     | None ->
       if needs_reply then Reply_needs_a_waking_cable else Cable_writes)
  | Recipients.Person _ ->
    if needs_reply then Reply_has_no_row else Cable_writes
  | Recipients.Disabled ->
    if needs_reply then Reply_has_no_row else Cable_writes
  | Recipients.Unread ->
    (match waking with
     | Some _ -> Owner_not_read
     | None -> if needs_reply then Owner_not_read else Cable_writes)

  type 'e origin =
  | Scheduled of bool
  | Carried of 'e
  | Unrelated

  (** val of_schedule :
      ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 origin -> bool **)

  let of_schedule same ticks = function
  | Scheduled own -> own
  | Carried event -> existsb (same event) ticks
  | Unrelated -> false
 end

module Source =
 struct
  type policy =
  | Keep_every_refusal
  | Keep_retryable

  type 'a report =
  | Clear
  | Retry of 'a
  | Final of 'a

  type 'a decision =
  | Advance
  | Keep of 'a
  | Stopping of 'a

  (** val combine : 'a1 report -> 'a1 report -> 'a1 report **)

  let combine prior next =
    match prior with
    | Clear -> next
    | Retry _ -> prior
    | Final _ ->
      (match next with
       | Clear -> prior
       | Retry _ -> next
       | Final _ -> prior)

  (** val after : policy -> (unit -> bool) -> 'a1 report -> 'a1 decision **)

  let after rule stopping = function
  | Clear -> Advance
  | Retry why -> if stopping () then Stopping why else Keep why
  | Final why ->
    if stopping ()
    then Stopping why
    else (match rule with
          | Keep_every_refusal -> Keep why
          | Keep_retryable -> Advance)
 end

module Cable =
 struct
  type origin =
  | Heard
  | Possible
  | Silent

  type gate =
  | Gate_opens
  | Gate_shuts
  | Gate_unread

  type condition =
  | Matches
  | Needs_links
  | Filtered

  type decision =
  | Pass
  | Skip
  | Shut
  | Check_source
  | Check_gate
  | Check_links

  (** val hearing : bool -> (unit -> bool) -> origin **)

  let hearing known possible0 =
    if known then Heard else if possible0 () then Possible else Silent

  (** val route : origin -> condition -> (unit -> gate) -> decision **)

  let route from condition0 read =
    match from with
    | Heard ->
      (match condition0 with
       | Matches ->
         (match read () with
          | Gate_opens -> Pass
          | Gate_shuts -> Shut
          | Gate_unread -> Check_gate)
       | Needs_links ->
         (match read () with
          | Gate_opens -> Check_links
          | Gate_shuts -> Shut
          | Gate_unread -> Check_links)
       | Filtered -> Skip)
    | Possible ->
      (match condition0 with
       | Matches ->
         (match read () with
          | Gate_opens -> Check_source
          | Gate_shuts -> Skip
          | Gate_unread -> Check_source)
       | Needs_links ->
         (match read () with
          | Gate_opens -> Check_source
          | Gate_shuts -> Skip
          | Gate_unread -> Check_source)
       | Filtered -> Skip)
    | Silent -> Skip

  (** val restrict : decision -> (unit -> bool) -> decision **)

  let restrict action could_receive =
    match action with
    | Pass -> action
    | Skip -> action
    | Shut -> action
    | Check_source -> if could_receive () then action else Skip
    | Check_gate -> if could_receive () then action else Skip
    | Check_links -> if could_receive () then action else Skip

  (** val both : gate -> gate -> gate **)

  let both left right =
    match left with
    | Gate_opens ->
      (match right with
       | Gate_opens -> Gate_opens
       | Gate_shuts -> Gate_shuts
       | Gate_unread -> Gate_unread)
    | Gate_shuts -> Gate_shuts
    | Gate_unread ->
      (match right with
       | Gate_opens -> Gate_unread
       | Gate_shuts -> Gate_shuts
       | Gate_unread -> Gate_unread)

  (** val invert : gate -> gate **)

  let invert = function
  | Gate_opens -> Gate_shuts
  | Gate_shuts -> Gate_opens
  | Gate_unread -> Gate_unread

  (** val direct : bool -> (unit -> bool) -> (unit -> bool) -> bool **)

  let direct allowed uncertain absent0 =
    if (||) allowed (uncertain ()) then negb (absent0 ()) else false
 end

module Roles =
 struct
  (** val free : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool **)

  let free same reserved k =
    match reserved with
    | Some sender -> negb (same k sender)
    | None -> true

  (** val capacity :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> int -> int -> 'a1 list -> bool **)

  let capacity same reserved required present possible0 =
    Recipients.enough required present
      (Stdlib.List.length (filter (free same reserved) possible0))

  type 'k roster =
  | Absent
  | Listed
  | Pending of 'k list
  | Unlisted

  (** val hidden : 'a1 roster -> 'a1 list -> 'a1 list **)

  let hidden scan unread =
    match scan with
    | Absent -> []
    | Listed -> unread
    | Pending declared -> app declared unread
    | Unlisted -> []

  (** val possible : 'a1 roster -> (unit -> bool) -> bool **)

  let possible scan test0 =
    match scan with
    | Absent -> false
    | Listed -> test0 ()
    | Pending _ -> test0 ()
    | Unlisted -> true

  (** val reserve :
      ('a2 -> 'a2 -> bool) -> 'a2 -> ('a2 * 'a1) option -> 'a1 option **)

  let reserve equal gid = function
  | Some p ->
    let (origin0, sender) = p in
    if equal origin0 gid then None else Some sender
  | None -> None

  (** val idle :
      ('a1 -> 'a1 -> bool) -> bool -> 'a1 option -> 'a1 roster -> 'a1 list ->
      Cable.gate **)

  let idle same visible reserved scan unread =
    if visible
    then Cable.Gate_opens
    else if possible scan (fun _ ->
              capacity same reserved (Stdlib.Int.succ 0) 0
                (hidden scan unread))
         then Cable.Gate_unread
         else Cable.Gate_shuts

  type member_status =
  | Member_idle
  | Member_busy
  | Member_stopped

  (** val resting : member_status -> bool **)

  let resting = function
  | Member_idle -> true
  | Member_busy -> false
  | Member_stopped -> false

  (** val working : member_status -> bool **)

  let working = function
  | Member_idle -> false
  | Member_busy -> true
  | Member_stopped -> false

  (** val all_idle :
      'a1 roster -> member_status list -> member_status list -> Cable.gate **)

  let all_idle scan members unplaced =
    match scan with
    | Absent -> Cable.Gate_shuts
    | Listed ->
      if existsb working members
      then Cable.Gate_shuts
      else if existsb resting members
           then if existsb working unplaced
                then Cable.Gate_unread
                else Cable.Gate_opens
           else if existsb resting unplaced
                then Cable.Gate_unread
                else Cable.Gate_shuts
    | Pending _ -> Cable.Gate_unread
    | Unlisted -> Cable.Gate_unread

  (** val end_asks :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool -> bool **)

  let end_asks same k members held =
    (||) (mem same k members) held

  type 'k target =
  | Named of 'k
  | Restricted of 'k
  | Unresolved
  | By_rank

  (** val owner :
      'a1 option -> ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> bool
      -> 'a1 target **)

  let owner subject eligible0 denied missing seat =
    match subject with
    | Some k ->
      if eligible0 k
      then Named k
      else if denied k
           then Restricted k
           else if (&&) (missing k) seat then Unresolved else By_rank
    | None -> By_rank

  (** val viable : ('a1 -> bool) -> bool -> 'a1 target -> bool **)

  let viable unknown seat = function
  | Named _ -> true
  | Restricted k -> unknown k
  | Unresolved -> seat
  | By_rank -> seat
 end

module Declaration =
 struct
  type 'd file =
  | Found
  | Missing
  | Unread of 'd

  type 'd decision =
  | Enqueue of 'd option
  | Absent
  | Retry of 'd

  (** val classify : 'a1 file -> (unit -> 'a1 option) -> 'a1 decision **)

  let classify leaf parent_error =
    let when_listed = fun answer ->
      match parent_error () with
      | Some reason -> Retry reason
      | None -> answer
    in
    (match leaf with
     | Found -> Enqueue None
     | Missing -> when_listed Absent
     | Unread warning -> when_listed (Enqueue (Some warning)))

  (** val absent : 'a1 decision -> bool **)

  let absent = function
  | Enqueue _ -> false
  | Absent -> true
  | Retry _ -> false
 end

module Joint =
 struct
  type 'g test =
  | Fixed of bool
  | Atom of 'g
  | Invert of 'g test
  | Both of 'g test * 'g test

  type 'g claims = { yes : 'g list; no : 'g list }

  (** val yes : 'a1 claims -> 'a1 list **)

  let yes c =
    c.yes

  (** val no : 'a1 claims -> 'a1 list **)

  let no c =
    c.no

  (** val empty : 'a1 claims **)

  let empty =
    { yes = []; no = [] }

  (** val add : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list **)

  let add same g xs =
    if mem same g xs then xs else g :: xs

  (** val require :
      ('a1 -> 'a1 -> bool) -> 'a1 test -> bool -> 'a1 claims -> 'a1 claims **)

  let require same =
    let rec require0 t truth prior =
      match t with
      | Fixed _ -> prior
      | Atom g ->
        if truth
        then { yes = (add same g prior.yes); no = prior.no }
        else { yes = prior.yes; no = (add same g prior.no) }
      | Invert part -> require0 part (negb truth) prior
      | Both (a, b) ->
        if truth then require0 b true (require0 a true prior) else prior
    in require0

  (** val separate : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool **)

  let separate same target0 g =
    match target0 with
    | Some k -> negb (same g k)
    | None -> true

  (** val fits :
      ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 claims -> int -> 'a1
      option -> int -> bool **)

  let fits same needs_file d slots target0 missing =
    let groups = filter needs_file d.yes in
    (&&)
      ((&&) (negb (existsb (fun g -> mem same g d.no) d.yes))
        ((<=) (Stdlib.List.length groups) slots))
      ((<=) missing
        ((fun a b -> if a <= b then 0 else a - b) slots
          (Stdlib.List.length (filter (separate same target0) groups))))

  (** val coherent : ('a1 -> 'a1 -> bool) -> 'a1 claims -> bool **)

  let coherent together d =
    forallb (fun x -> forallb (together x) d.yes) d.yes

  (** val explore :
      ('a1 -> 'a1 -> bool) -> ('a1 claims -> bool) -> 'a1 test -> 'a1 claims
      -> (bool -> 'a1 claims -> bool) -> bool **)

  let explore same accepts =
    let rec explore0 part d finish =
      match part with
      | Fixed b -> finish b d
      | Atom g ->
        if mem same g d.yes
        then finish true d
        else if mem same g d.no
             then finish false d
             else let branch = fun answer ->
                    let next = require same (Atom g) answer d in
                    if accepts next then finish answer next else false
                  in
                  if branch false then true else branch true
      | Invert t ->
        explore0 t d (fun result more -> finish (negb result) more)
      | Both (a, b) ->
        explore0 a d (fun result more ->
          if result then explore0 b more finish else finish false more)
    in explore0

  (** val permits :
      ('a1 -> 'a1 -> bool) -> ('a1 claims -> bool) -> 'a1 test -> bool **)

  let permits same accepts part =
    let initial = require same part true empty in
    if accepts initial
    then explore same accepts part initial (fun result _ -> result)
    else false

  (** val essential :
      ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 claims -> 'a1 -> 'a2 list
      -> 'a2 option **)

  let essential same needs d gid = function
  | [] -> None
  | k :: l ->
    (match l with
     | [] -> if (&&) (needs gid) (mem same gid d.yes) then Some k else None
     | _ :: _ -> None)

  (** val deficit : ('a1 -> bool) -> int -> int -> 'a1 list -> int **)

  let deficit flexible required confirmed possible0 =
    (fun a b -> if a <= b then 0 else a - b)
      ((fun a b -> if a <= b then 0 else a - b) required confirmed)
      (Stdlib.List.length (filter (fun k -> negb (flexible k)) possible0))
 end
