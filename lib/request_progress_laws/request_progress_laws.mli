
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

val is_over : ('a1, 'a2) standing -> bool

val step :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) standing ->
  ('a1, 'a2, 'a3, 'a4, 'a5) fact -> ('a1, 'a2) standing answer

val write_note :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a2 notes -> ('a2, 'a1) note -> 'a2
  notes option

val transport_after :
  'a1 option -> ('a1, 'a2, 'a3, 'a4, 'a5) fact -> 'a1 option option

val approval_after :
  ('a3 -> 'a4 -> bool) -> ('a3, 'a4) approval_fact option -> ('a1, 'a2, 'a3,
  'a4, 'a5) fact -> ('a3, 'a4) approval_fact option option

val notes_after :
  ('a2 -> 'a2 -> bool) -> ('a5 -> 'a2) -> 'a5 notes -> ('a1, 'a2, 'a3, 'a4,
  'a5) fact -> 'a5 notes option

val nothing_noted : 'a1 notes

val captured : ('a1, 'a2, 'a3, 'a4, 'a5) kept

val add :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a3 -> 'a4 -> bool) ->
  ('a5 -> 'a2) -> ('a1, 'a2, 'a3, 'a4, 'a5) kept -> ('a1, 'a2, 'a3, 'a4, 'a5)
  fact -> ('a1, 'a2, 'a3, 'a4, 'a5) kept answer

val owes : ('a1, 'a2, 'a3, 'a4, 'a5) kept -> owed

val shown : ('a1 -> 'a1 -> bool) -> 'a1 edit -> 'a1 -> 'a1 view

val fact_of : 'a1 outcome -> ('a1, 'a2, 'a3, 'a4, 'a5) fact

val ended :
  ('a1 -> 'a1 -> bool) -> 'a1 edit -> 'a1 option -> 'a1 outcome option
