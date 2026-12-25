
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x



module Nat =
 struct
  (** val ltb : int -> int -> bool **)

  let ltb n m =
    (<=) (Stdlib.Int.succ n) m
 end

(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type ('actor, 'timestamp, 'vrf_id, 'text) status =
| Todo
| Claimed of 'actor * 'timestamp
| InProgress of 'actor * 'timestamp
| AwaitingVerification of 'actor * 'timestamp * 'timestamp * 'vrf_id
| Done of 'actor * 'timestamp * 'text option
| Cancelled of 'actor * 'timestamp * 'text option

type action =
| Claim
| Start
| Done_action
| Cancel
| Release
| Submit_for_verification

type 'actor invalid =
| Verification_submission_required
| Verification_pending_verdict
| Current_owner_required of 'actor
| Claim_required
| Invalid_transition

type 'vrf_id verdict_invalid =
| Verdict_authority_identity_required
| Verdict_rejection_reason_required
| Verification_id_mismatch of 'vrf_id * 'vrf_id
| Not_awaiting_verdict

type verdict_input =
| Verdict_approved
| Verdict_rejected of bool

type ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) decision = { new_status : 
                                                                 ('actor,
                                                                 'timestamp,
                                                                 'vrf_id,
                                                                 'text) status;
                                                                 set_current : 
                                                                 'task_id
                                                                 option }

type ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) verdict_outcome = { 
vd_decision : ('actor, 'task_id, 'timestamp, 'vrf_id, 'text) decision;
vd_producer : 'actor; vd_verification_id : 'vrf_id }

type ('a, 'e) outcome =
| Ok_out of 'a
| Err_out of 'e

type ('actor, 'timestamp, 'vrf_id, 'text) claim_block =
| Claim_block_pending_verdict of 'vrf_id
| Claim_block_not_todo of ('actor, 'timestamp, 'vrf_id, 'text) status

type ('actor, 'timestamp, 'vrf_id, 'text) claim_decision =
| Claim_available
| Claim_unavailable of ('actor, 'timestamp, 'vrf_id, 'text) claim_block

type ('actor, 'timestamp, 'vrf_id, 'text) claim_resolution =
| Worker_claim of ('actor, 'timestamp, 'vrf_id, 'text) status
   * ('actor, 'timestamp, 'vrf_id, 'text) status
| Start_owned of ('actor, 'timestamp, 'vrf_id, 'text) status
| Self_owned
| Held_by_other of 'actor
| Held_terminal of ('actor, 'timestamp, 'vrf_id, 'text) status
| Held_pending_verdict of 'vrf_id

type 'a selection =
| Missing
| Unique of 'a
| Ambiguous

(** val locate : ('a1 -> bool) -> 'a1 list -> 'a1 selection **)

let locate target =
  let rec locate0 = function
  | [] -> Missing
  | row :: rest ->
    if target row
    then if existsb target rest then Ambiguous else Unique row
    else locate0 rest
  in locate0

(** val replace_if_selected : ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 **)

let replace_if_selected target updated row =
  if target row then updated else row

(** val can_stage_verdict :
    ('a1 -> bool) -> bool -> bool -> 'a1 list -> bool **)

let can_stage_verdict target producer_present verification_present approvals =
  (&&) ((&&) producer_present verification_present)
    (negb (existsb target approvals))

(** val allocation_start : int -> int -> int -> int option **)

let allocation_start ceiling highest count =
  if (&&) ((&&) (Nat.ltb 0 count) ((<=) count ceiling))
       ((<=) highest ((fun n m -> Stdlib.max 0 (n-m)) ceiling count))
  then Some (Stdlib.Int.succ highest)
  else None

(** val creation_available : ('a1 -> bool) -> 'a1 list -> bool **)

let creation_available reserved proposed =
  negb (existsb reserved proposed)

(** val claim_decision_for_status :
    ('a1, 'a2, 'a3, 'a4) status -> ('a1, 'a2, 'a3, 'a4) claim_decision **)

let claim_decision_for_status = function
| Todo -> Claim_available
| Claimed (a, t) -> Claim_unavailable (Claim_block_not_todo (Claimed (a, t)))
| InProgress (a, t) ->
  Claim_unavailable (Claim_block_not_todo (InProgress (a, t)))
| AwaitingVerification (_, _, _, vid) ->
  Claim_unavailable (Claim_block_pending_verdict vid)
| Done (a, c, n) -> Claim_unavailable (Claim_block_not_todo (Done (a, c, n)))
| Cancelled (b, c, r) ->
  Claim_unavailable (Claim_block_not_todo (Cancelled (b, c, r)))

(** val resolve_claim :
    ('a1 -> bool) -> bool -> 'a1 -> 'a2 -> ('a1, 'a2, 'a3, 'a4) status ->
    ('a1, 'a2, 'a3, 'a4) claim_resolution **)

let resolve_claim same_actor auto_start agent_name now st =
  match claim_decision_for_status st with
  | Claim_available ->
    let claimed = Claimed (agent_name, now) in
    Worker_claim (claimed,
    (if auto_start then InProgress (agent_name, now) else claimed))
  | Claim_unavailable blk ->
    (match blk with
     | Claim_block_pending_verdict vid -> Held_pending_verdict vid
     | Claim_block_not_todo inner ->
       (match inner with
        | Todo -> Held_terminal Todo
        | Claimed (assignee, _) ->
          if same_actor assignee
          then if auto_start
               then Start_owned (InProgress (assignee, now))
               else Self_owned
          else Held_by_other assignee
        | InProgress (assignee, _) ->
          if same_actor assignee then Self_owned else Held_by_other assignee
        | AwaitingVerification (a, s, sub, vid) ->
          Held_terminal (AwaitingVerification (a, s, sub, vid))
        | Done (a, c, n) -> Held_terminal (Done (a, c, n))
        | Cancelled (b, c, r) -> Held_terminal (Cancelled (b, c, r))))

(** val decide_operator_cancel :
    'a1 -> ('a1, 'a3, 'a4, 'a5) status -> 'a3 -> 'a5 option -> (('a1, 'a2,
    'a3, 'a4, 'a5) decision, 'a1 invalid) outcome **)

let decide_operator_cancel operator_id st now trimmed_reason =
  match st with
  | Todo ->
    Ok_out { new_status = (Cancelled (operator_id, now, trimmed_reason));
      set_current = None }
  | Claimed (_, _) ->
    Ok_out { new_status = (Cancelled (operator_id, now, trimmed_reason));
      set_current = None }
  | InProgress (_, _) ->
    Ok_out { new_status = (Cancelled (operator_id, now, trimmed_reason));
      set_current = None }
  | AwaitingVerification (_, _, _, _) ->
    Ok_out { new_status = (Cancelled (operator_id, now, trimmed_reason));
      set_current = None }
  | Done (_, _, _) -> Err_out Invalid_transition
  | Cancelled (b, c, r) ->
    Ok_out { new_status = (Cancelled (b, c, r)); set_current = None }

(** val decide :
    (unit -> 'a4) -> ('a1 -> bool) -> 'a1 -> 'a2 -> ('a1, 'a3, 'a4, 'a5)
    status -> action -> 'a3 -> 'a5 option -> (('a1, 'a2, 'a3, 'a4, 'a5)
    decision, 'a1 invalid) outcome **)

let decide new_verification_id same_agent agent_name tid st act now reason =
  match act with
  | Claim ->
    (match claim_decision_for_status st with
     | Claim_available ->
       Ok_out { new_status = (Claimed (agent_name, now)); set_current = (Some
         tid) }
     | Claim_unavailable blk ->
       (match blk with
        | Claim_block_pending_verdict _ ->
          Err_out Verification_pending_verdict
        | Claim_block_not_todo inner ->
          (match inner with
           | Todo -> Err_out Invalid_transition
           | Claimed (assignee, t) ->
             if same_agent assignee
             then Ok_out { new_status = (Claimed (assignee, t));
                    set_current = None }
             else Err_out (Current_owner_required assignee)
           | InProgress (assignee, t) ->
             if same_agent assignee
             then Ok_out { new_status = (InProgress (assignee, t));
                    set_current = None }
             else Err_out (Current_owner_required assignee)
           | AwaitingVerification (_, _, _, _) -> Err_out Invalid_transition
           | Done (a, c, n) ->
             Ok_out { new_status = (Done (a, c, n)); set_current = None }
           | Cancelled (_, _, _) -> Err_out Invalid_transition)))
  | Start ->
    (match st with
     | Todo -> Err_out Invalid_transition
     | Claimed (assignee, _) ->
       if same_agent assignee
       then Ok_out { new_status = (InProgress (assignee, now)); set_current =
              (Some tid) }
       else Err_out (Current_owner_required assignee)
     | InProgress (assignee, t) ->
       if same_agent assignee
       then Ok_out { new_status = (InProgress (assignee, t)); set_current =
              None }
       else Err_out (Current_owner_required assignee)
     | AwaitingVerification (_, _, _, _) -> Err_out Invalid_transition
     | Done (a, c, n) ->
       Ok_out { new_status = (Done (a, c, n)); set_current = None }
     | Cancelled (_, _, _) -> Err_out Invalid_transition)
  | Done_action ->
    (match st with
     | Todo -> Err_out Invalid_transition
     | Claimed (assignee, _) ->
       if same_agent assignee
       then Err_out Verification_submission_required
       else Err_out (Current_owner_required assignee)
     | InProgress (assignee, _) ->
       if same_agent assignee
       then Err_out Verification_submission_required
       else Err_out (Current_owner_required assignee)
     | AwaitingVerification (_, _, _, _) -> Err_out Invalid_transition
     | Done (a, c, n) ->
       Ok_out { new_status = (Done (a, c, n)); set_current = None }
     | Cancelled (_, _, _) -> Err_out Invalid_transition)
  | Cancel ->
    (match st with
     | Todo ->
       Ok_out { new_status = (Cancelled (agent_name, now, reason));
         set_current = None }
     | Claimed (assignee, _) ->
       if same_agent assignee
       then Ok_out { new_status = (Cancelled (agent_name, now, reason));
              set_current = None }
       else Err_out (Current_owner_required assignee)
     | InProgress (assignee, _) ->
       if same_agent assignee
       then Ok_out { new_status = (Cancelled (agent_name, now, reason));
              set_current = None }
       else Err_out (Current_owner_required assignee)
     | AwaitingVerification (assignee, _, _, _) ->
       if same_agent assignee
       then Ok_out { new_status = (Cancelled (agent_name, now, reason));
              set_current = None }
       else Err_out (Current_owner_required assignee)
     | Done (_, _, _) -> Err_out Invalid_transition
     | Cancelled (b, c, r) ->
       Ok_out { new_status = (Cancelled (b, c, r)); set_current = None })
  | Release ->
    (match st with
     | Todo -> Ok_out { new_status = Todo; set_current = None }
     | Claimed (assignee, _) ->
       if same_agent assignee
       then Ok_out { new_status = Todo; set_current = None }
       else Err_out (Current_owner_required assignee)
     | InProgress (assignee, _) ->
       if same_agent assignee
       then Ok_out { new_status = Todo; set_current = None }
       else Err_out (Current_owner_required assignee)
     | AwaitingVerification (assignee, _, _, _) ->
       if same_agent assignee
       then Err_out Invalid_transition
       else Err_out (Current_owner_required assignee)
     | Done (_, _, _) -> Err_out Invalid_transition
     | Cancelled (_, _, _) -> Err_out Invalid_transition)
  | Submit_for_verification ->
    (match st with
     | Todo -> Err_out Claim_required
     | Claimed (assignee, claimed_at) ->
       if same_agent assignee
       then Ok_out { new_status = (AwaitingVerification (assignee,
              claimed_at, now, (new_verification_id ()))); set_current =
              None }
       else Err_out (Current_owner_required assignee)
     | InProgress (assignee, started_at) ->
       if same_agent assignee
       then Ok_out { new_status = (AwaitingVerification (assignee,
              started_at, now, (new_verification_id ()))); set_current =
              None }
       else Err_out (Current_owner_required assignee)
     | AwaitingVerification (assignee, started_at, _, _) ->
       if same_agent assignee
       then Ok_out { new_status = (AwaitingVerification (assignee,
              started_at, now, (new_verification_id ()))); set_current =
              None }
       else Err_out (Current_owner_required assignee)
     | Done (_, _, _) -> Err_out Invalid_transition
     | Cancelled (_, _, _) -> Err_out Invalid_transition)

(** val decide_verdict :
    bool -> ('a4 -> 'a4 -> bool) -> verdict_input -> 'a2 -> 'a4 -> ('a1, 'a3,
    'a4, 'a5) status -> 'a3 -> 'a5 option -> (('a1, 'a2, 'a3, 'a4, 'a5)
    verdict_outcome, 'a4 verdict_invalid) outcome **)

let decide_verdict authority_has_identity vrf_eqb verdict tid expected_vrf_id st now notes =
  match st with
  | Todo -> Err_out Not_awaiting_verdict
  | Claimed (_, _) -> Err_out Not_awaiting_verdict
  | InProgress (_, _) -> Err_out Not_awaiting_verdict
  | AwaitingVerification (assignee, started_at, _, actual_vrf_id) ->
    if vrf_eqb expected_vrf_id actual_vrf_id
    then (match verdict with
          | Verdict_approved ->
            if authority_has_identity
            then Ok_out { vd_decision = { new_status = (Done (assignee, now,
                   notes)); set_current = None }; vd_producer = assignee;
                   vd_verification_id = actual_vrf_id }
            else Err_out Verdict_authority_identity_required
          | Verdict_rejected reason_non_blank ->
            if reason_non_blank
            then if authority_has_identity
                 then Ok_out { vd_decision = { new_status = (InProgress
                        (assignee, started_at)); set_current = (Some tid) };
                        vd_producer = assignee; vd_verification_id =
                        actual_vrf_id }
                 else Err_out Verdict_authority_identity_required
            else Err_out Verdict_rejection_reason_required)
    else Err_out (Verification_id_mismatch (expected_vrf_id, actual_vrf_id))
  | Done (_, _, _) -> Err_out Not_awaiting_verdict
  | Cancelled (_, _, _) -> Err_out Not_awaiting_verdict

(** val is_active_for :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3, 'a4) status -> bool **)

let is_active_for actor_eqb producer = function
| Todo -> false
| Claimed (assignee, _) -> actor_eqb assignee producer
| InProgress (assignee, _) -> actor_eqb assignee producer
| AwaitingVerification (_, _, _, _) -> false
| Done (_, _, _) -> false
| Cancelled (_, _, _) -> false

(** val holds_active :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2) -> 'a1 ->
    ('a2 * ('a1, 'a3, 'a4, 'a5) status) list -> 'a2 -> bool **)

let holds_active actor_eqb task_eqb key producer tasks target_id =
  match locate (fun row -> task_eqb (key (fst row)) target_id) tasks with
  | Missing -> false
  | Unique row ->
    let (id, st) = row in
    (&&) (task_eqb id target_id) (is_active_for actor_eqb producer st)
  | Ambiguous -> false

(** val focus_after_rejection :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2) -> 'a1 ->
    'a2 -> 'a2 option -> ('a2 * ('a1, 'a3, 'a4, 'a5) status) list -> 'a2 **)

let focus_after_rejection actor_eqb task_eqb key producer rejected_task current_task tasks =
  match current_task with
  | Some other ->
    if task_eqb other rejected_task
    then rejected_task
    else if holds_active actor_eqb task_eqb key producer tasks other
         then other
         else rejected_task
  | None -> rejected_task

module Reading =
 struct
  type ('obligation, 'evidence) step =
  | Commit of ('obligation * 'evidence) option
  | Read of 'obligation
  | Overtaken

  (** val next :
      ('a1 -> 'a1 -> bool) -> ('a1 * 'a2) option -> 'a1 option -> ('a1, 'a2)
      step **)

  let next same read needed =
    match read with
    | Some p ->
      let (read_for, found) = p in
      (match needed with
       | Some o ->
         if same read_for o then Commit (Some (o, found)) else Overtaken
       | None -> Overtaken)
    | None -> (match needed with
               | Some o -> Read o
               | None -> Commit None)

  (** val version_stands : bool -> bool option -> bool **)

  let version_stands at_version unchanged =
    (||) at_version (match unchanged with
                     | Some same -> same
                     | None -> false)
 end

module VerdictDelivery =
 struct
  type standing =
  | Retired
  | Conflict
  | Current

  (** val inspect :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1
      list -> standing **)

  let inspect target same_submission equal expected pending =
    match locate target pending with
    | Missing -> Retired
    | Unique found ->
      if same_submission found
      then if equal expected found then Current else Conflict
      else Retired
    | Ambiguous -> Conflict

  (** val matches_done :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 -> 'a2 -> bool ->
      bool -> ('a1 * 'a2) option -> bool **)

  let matches_done actor_eq time_eq producer committed deleted rejected = function
  | Some p ->
    let (owner, at_time) = p in
    (&&)
      ((&&) ((&&) (negb deleted) (negb rejected)) (actor_eq producer owner))
      (time_eq committed at_time)
  | None -> false
 end

module VerdictConfirmation =
 struct
  type evidence =
  | Queue_committed
  | No_keeper
  | Retry

  (** val settle :
      ('a1 -> bool) -> evidence -> 'a1 list -> 'a1 list option **)

  let settle target receipt pending =
    match receipt with
    | Queue_committed -> Some (filter (fun r -> negb (target r)) pending)
    | No_keeper -> Some (filter (fun r -> negb (target r)) pending)
    | Retry -> None

  (** val confirm :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> bool
      -> evidence -> 'a1 list -> 'a1 list option **)

  let confirm target same_submission equal expected eligible receipt pending =
    match VerdictDelivery.inspect target same_submission equal expected
            pending with
    | VerdictDelivery.Retired -> None
    | VerdictDelivery.Conflict -> None
    | VerdictDelivery.Current ->
      if eligible then settle target receipt pending else None
 end

module Rejection =
 struct
  (** val active :
      ('a1 -> 'a1 -> bool) -> 'a1 -> bool -> bool -> 'a1 option -> bool **)

  let active equal producer deleted approved = function
  | Some owner ->
    (&&) ((&&) (equal producer owner) (negb deleted)) (negb approved)
  | None -> false

  (** val finish :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> 'a1 -> bool) -> 'a1 -> bool
      -> VerdictConfirmation.evidence -> 'a1 list -> 'a1 list -> ('a1
      list * 'a1 list) option **)

  let finish target same_submission equal expected eligible proof pending delivered =
    if existsb target delivered
    then None
    else (match VerdictConfirmation.confirm target same_submission equal
                  expected eligible proof pending with
          | Some rest ->
            (match proof with
             | VerdictConfirmation.Queue_committed ->
               Some (rest, (expected :: delivered))
             | VerdictConfirmation.No_keeper -> Some (rest, delivered)
             | VerdictConfirmation.Retry -> None)
          | None -> None)

  type 'detail conflict =
  | Several_relations
  | Relation_of_an_alias
  | Payload_differs
  | Not_its_owner
  | Task_unread of 'detail

  type 'detail standing =
  | Current
  | Obsolete
  | Undecided of 'detail conflict

  (** val recheck :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 selection ->
      (bool, 'a2) outcome -> 'a2 standing **)

  let recheck exact same_submission same_payload relation owned =
    match relation with
    | Missing -> Obsolete
    | Unique found ->
      if negb (exact found)
      then Undecided Relation_of_an_alias
      else if negb (same_submission found)
           then Obsolete
           else if negb (same_payload found)
                then Undecided Payload_differs
                else (match owned with
                      | Ok_out v ->
                        if v then Current else Undecided Not_its_owner
                      | Err_out why -> Undecided (Task_unread why))
    | Ambiguous -> Undecided Several_relations

  (** val retired_by : action -> bool **)

  let retired_by = function
  | Claim -> false
  | Start -> false
  | Done_action -> true
  | Cancel -> true
  | Release -> true
  | Submit_for_verification -> true
 end
