
type 'j sighting =
| Waiting of 'j
| Outcome_unknown of 'j
| Absent of 'j

type refusal_stage =
| Before_dispatch
| Execution

type 'j no_answer = { stage : refusal_stage; evidence : 'j }

type 'j edit = { before : 'j; after : 'j }

type 'j settling = { judgment : 'j; change : 'j edit }

type 't child = { request_id : 't; request_digest : 't }

type ('j, 't) standing =
| Captured
| Admission_wait of 'j
| Dispatch_pending of 'j sighting option
| Judged of 'j
| Committing of 'j settling
| Commit_unknown of 'j settling * 'j
| Finished of 'j settling
| Conflicted of 'j settling * 'j
| Rejected of 'j no_answer
| Subdividing of 'j no_answer * 't child
| Subdivided of 'j no_answer * 't child

type observer_stage =
| Registration
| Completion

type ('r, 't) note =
| Intended of observer_stage * 'r
| Recorded of observer_stage * 't

type 'r publication =
| Unobserved
| Pending of 'r
| Acknowledged of 'r

type 'r notes = { registration : 'r publication; completion : 'r publication }

type ('a, 'w) approval_fact =
| Intent_pending of 'a
| Waiting_for_approval of 'a * 'w

type ('j, 't, 'a, 'w, 'r) fact =
| Approval_intended of 'a
| Approval_wait_retained of 'w
| Transport_observed of 'j
| Dispatch_intended
| Admission_declined of 'j
| Execution_observed of 'j sighting
| Judgment_retained of 'j
| Commit_intended of 'j edit
| Commit_uncertain of 'j
| Commit_retry_observed of 'j
| Commit_observed of 'j
| Commit_conflicted of 'j
| Refused of 'j no_answer
| Successor_intended of 't child
| Successor_observed of 't
| Observer of ('r, 't) note

type ('j, 't, 'a, 'w, 'r) kept = { events_rev : ('j, 't, 'a, 'w, 'r) fact list;
                                   phase : ('j, 't) standing;
                                   approval : ('a, 'w) approval_fact option;
                                   transport : 'j option; observer : 
                                   'r notes }

type misfit =
| Out_of_order
| Not_where_the_change_starts
| Not_where_the_change_leads
| No_other_state
| Another_child
| Not_over
| Transport_known
| Approval_unlinked
| Note_out_of_order

type 's answer =
| Taken of 's
| Left_out of misfit

type 'j outcome =
| Made of 'j
| Overtaken of 'j

type 'j view =
| Still_before of 'j
| Over of 'j outcome

type owed =
| Nothing_owed
| The_change
| The_report

(** val is_over : ('a1, 'a2) standing -> bool **)

let is_over = function
| Captured -> false
| Admission_wait _ -> false
| Dispatch_pending _ -> false
| Judged _ -> false
| Committing _ -> false
| Commit_unknown (_, _) -> false
| Finished _ -> true
| Conflicted (_, _) -> true
| Rejected _ -> true
| Subdividing (_, _) -> true
| Subdivided (_, _) -> true

(** val step :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) standing ->
    ('a1, 'a2, 'a3, 'a4, 'a5) fact -> ('a1, 'a2) standing answer **)

let step same same_text p = function
| Approval_intended _ ->
  (match p with
   | Captured -> Taken p
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Approval_wait_retained _ ->
  (match p with
   | Captured -> Taken p
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Transport_observed _ -> Taken p
| Dispatch_intended ->
  (match p with
   | Captured -> Taken (Dispatch_pending None)
   | Admission_wait _ -> Taken (Dispatch_pending None)
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Admission_declined e ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending seen ->
     (match seen with
      | Some _ -> Left_out Out_of_order
      | None -> Taken (Admission_wait e))
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Execution_observed o ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Taken (Dispatch_pending (Some o))
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Judgment_retained j ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Taken (Judged j)
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Commit_intended c ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged j -> Taken (Committing { judgment = j; change = c })
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Commit_uncertain e ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing c -> Taken (Commit_unknown (c, e))
   | Commit_unknown (c, _) -> Taken (Commit_unknown (c, e))
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Commit_retry_observed b ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (c, _) ->
     if same b c.change.after
     then Left_out Not_where_the_change_starts
     else if same b c.change.before
          then Taken (Committing c)
          else Left_out Not_where_the_change_starts
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Commit_observed a ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing c ->
     if same a c.change.after
     then Taken (Finished c)
     else Left_out Not_where_the_change_leads
   | Commit_unknown (c, _) ->
     if same a c.change.after
     then Taken (Finished c)
     else Left_out Not_where_the_change_leads
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Commit_conflicted o ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing c ->
     if same o c.change.after
     then Left_out No_other_state
     else if same o c.change.before
          then Left_out No_other_state
          else Taken (Conflicted (c, o))
   | Commit_unknown (c, _) ->
     if same o c.change.after
     then Left_out No_other_state
     else if same o c.change.before
          then Left_out No_other_state
          else Taken (Conflicted (c, o))
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Refused r ->
  (match p with
   | Captured ->
     (match r.stage with
      | Before_dispatch -> Taken (Rejected r)
      | Execution -> Left_out Out_of_order)
   | Admission_wait _ ->
     (match r.stage with
      | Before_dispatch -> Taken (Rejected r)
      | Execution -> Left_out Out_of_order)
   | Dispatch_pending _ ->
     (match r.stage with
      | Before_dispatch -> Left_out Out_of_order
      | Execution -> Taken (Rejected r))
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Successor_intended s ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected r -> Taken (Subdividing (r, s))
   | Subdividing (_, _) -> Left_out Out_of_order
   | Subdivided (_, _) -> Left_out Out_of_order)
| Successor_observed id ->
  (match p with
   | Captured -> Left_out Out_of_order
   | Admission_wait _ -> Left_out Out_of_order
   | Dispatch_pending _ -> Left_out Out_of_order
   | Judged _ -> Left_out Out_of_order
   | Committing _ -> Left_out Out_of_order
   | Commit_unknown (_, _) -> Left_out Out_of_order
   | Finished _ -> Left_out Out_of_order
   | Conflicted (_, _) -> Left_out Out_of_order
   | Rejected _ -> Left_out Out_of_order
   | Subdividing (r, s) ->
     if same_text id s.request_id
     then Taken (Subdivided (r, s))
     else Left_out Another_child
   | Subdivided (_, _) -> Left_out Out_of_order)
| Observer n ->
  (match n with
   | Intended (s, _) ->
     (match s with
      | Registration -> Taken p
      | Completion -> if is_over p then Taken p else Left_out Not_over)
   | Recorded (_, _) -> Taken p)

(** val write_note :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a2 notes -> ('a2, 'a1) note ->
    'a2 notes option **)

let write_note same_text digest_of n = function
| Intended (s, r) ->
  (match s with
   | Registration ->
     (match n.registration with
      | Unobserved ->
        (match n.completion with
         | Unobserved ->
           Some { registration = (Pending r); completion = Unobserved }
         | Pending _ -> None
         | Acknowledged _ -> None)
      | Pending _ -> None
      | Acknowledged _ -> None)
   | Completion ->
     (match n.registration with
      | Unobserved -> None
      | Pending _ ->
        (match n.completion with
         | Unobserved ->
           Some { registration = n.registration; completion = (Pending r) }
         | Pending _ -> None
         | Acknowledged _ -> None)
      | Acknowledged _ ->
        (match n.completion with
         | Unobserved ->
           Some { registration = n.registration; completion = (Pending r) }
         | Pending _ -> None
         | Acknowledged _ -> None)))
| Recorded (s, d) ->
  (match s with
   | Registration ->
     (match n.registration with
      | Unobserved -> None
      | Pending r ->
        if same_text (digest_of r) d
        then Some { registration = (Acknowledged r); completion =
               n.completion }
        else None
      | Acknowledged _ -> None)
   | Completion ->
     (match n.registration with
      | Unobserved -> None
      | Pending _ -> None
      | Acknowledged _ ->
        (match n.completion with
         | Unobserved -> None
         | Pending r ->
           if same_text (digest_of r) d
           then Some { registration = n.registration; completion =
                  (Acknowledged r) }
           else None
         | Acknowledged _ -> None)))

(** val transport_after :
    'a1 option -> ('a1, 'a2, 'a3, 'a4, 'a5) fact -> 'a1 option option **)

let transport_after t = function
| Approval_intended _ -> Some t
| Approval_wait_retained _ -> Some t
| Transport_observed e ->
  (match t with
   | Some _ -> None
   | None -> Some (Some e))
| Dispatch_intended -> Some t
| Admission_declined _ -> Some t
| Execution_observed _ -> Some t
| Judgment_retained _ -> Some t
| Commit_intended _ -> Some t
| Commit_uncertain _ -> Some t
| Commit_retry_observed _ -> Some t
| Commit_observed _ -> Some t
| Commit_conflicted _ -> Some t
| Refused _ -> Some t
| Successor_intended _ -> Some t
| Successor_observed _ -> Some t
| Observer _ -> Some t

(** val approval_after :
    ('a3 -> 'a4 -> bool) -> ('a3, 'a4) approval_fact option -> ('a1, 'a2,
    'a3, 'a4, 'a5) fact -> ('a3, 'a4) approval_fact option option **)

let approval_after links a = function
| Approval_intended i ->
  (match a with
   | Some _ -> None
   | None -> Some (Some (Intent_pending i)))
| Approval_wait_retained w ->
  (match a with
   | Some a0 ->
     (match a0 with
      | Intent_pending i ->
        if links i w then Some (Some (Waiting_for_approval (i, w))) else None
      | Waiting_for_approval (_, _) -> None)
   | None -> None)
| Transport_observed _ -> Some a
| Dispatch_intended -> Some a
| Admission_declined _ -> Some a
| Execution_observed _ -> Some a
| Judgment_retained _ -> Some a
| Commit_intended _ -> Some a
| Commit_uncertain _ -> Some a
| Commit_retry_observed _ -> Some a
| Commit_observed _ -> Some a
| Commit_conflicted _ -> Some a
| Refused _ -> Some a
| Successor_intended _ -> Some a
| Successor_observed _ -> Some a
| Observer _ -> Some a

(** val notes_after :
    ('a2 -> 'a2 -> bool) -> ('a5 -> 'a2) -> 'a5 notes -> ('a1, 'a2, 'a3, 'a4,
    'a5) fact -> 'a5 notes option **)

let notes_after same_text digest_of n = function
| Approval_intended _ -> Some n
| Approval_wait_retained _ -> Some n
| Transport_observed _ -> Some n
| Dispatch_intended -> Some n
| Admission_declined _ -> Some n
| Execution_observed _ -> Some n
| Judgment_retained _ -> Some n
| Commit_intended _ -> Some n
| Commit_uncertain _ -> Some n
| Commit_retry_observed _ -> Some n
| Commit_observed _ -> Some n
| Commit_conflicted _ -> Some n
| Refused _ -> Some n
| Successor_intended _ -> Some n
| Successor_observed _ -> Some n
| Observer e -> write_note same_text digest_of n e

(** val nothing_noted : 'a1 notes **)

let nothing_noted =
  { registration = Unobserved; completion = Unobserved }

(** val captured : ('a1, 'a2, 'a3, 'a4, 'a5) kept **)

let captured =
  { events_rev = []; phase = Captured; approval = None; transport = None;
    observer = nothing_noted }

(** val add :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a4 -> bool) ->
    ('a5 -> 'a2) -> ('a1, 'a2, 'a3, 'a4, 'a5) kept -> ('a1, 'a2, 'a3, 'a4,
    'a5) fact -> ('a1, 'a2, 'a3, 'a4, 'a5) kept answer **)

let add same same_text links digest_of k f =
  match transport_after k.transport f with
  | Some t ->
    (match approval_after links k.approval f with
     | Some a ->
       (match step same same_text k.phase f with
        | Taken p ->
          (match notes_after same_text digest_of k.observer f with
           | Some n ->
             Taken { events_rev = (f :: k.events_rev); phase = p; approval =
               a; transport = t; observer = n }
           | None -> Left_out Note_out_of_order)
        | Left_out why -> Left_out why)
     | None -> Left_out Approval_unlinked)
  | None -> Left_out Transport_known

(** val owes : ('a1, 'a2, 'a3, 'a4, 'a5) kept -> owed **)

let owes k =
  match k.phase with
  | Captured -> Nothing_owed
  | Admission_wait _ -> Nothing_owed
  | Dispatch_pending _ -> Nothing_owed
  | Judged _ -> The_change
  | Committing _ -> The_change
  | Commit_unknown (_, _) -> The_change
  | Finished _ ->
    (match k.observer.completion with
     | Unobserved -> The_report
     | Pending _ -> The_report
     | Acknowledged _ -> Nothing_owed)
  | Conflicted (_, _) ->
    (match k.observer.completion with
     | Unobserved -> The_report
     | Pending _ -> The_report
     | Acknowledged _ -> Nothing_owed)
  | Rejected _ -> Nothing_owed
  | Subdividing (_, _) -> Nothing_owed
  | Subdivided (_, _) -> Nothing_owed

(** val shown : ('a1 -> 'a1 -> bool) -> 'a1 edit -> 'a1 -> 'a1 view **)

let shown same c v =
  if same v c.after
  then Over (Made v)
  else if same v c.before then Still_before v else Over (Overtaken v)

(** val fact_of : 'a1 outcome -> ('a1, 'a2, 'a3, 'a4, 'a5) fact **)

let fact_of = function
| Made v -> Commit_observed v
| Overtaken v -> Commit_conflicted v

(** val ended :
    ('a1 -> 'a1 -> bool) -> 'a1 edit -> 'a1 option -> 'a1 outcome option **)

let ended same c = function
| Some v ->
  (match shown same c v with
   | Still_before _ -> None
   | Over o -> Some o)
| None -> None
