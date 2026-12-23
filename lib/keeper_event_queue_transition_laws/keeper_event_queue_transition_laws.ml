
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



(** val rev_append : 'a1 list -> 'a1 list -> 'a1 list **)

let rev_append l =
  let rec rev_append0 l0 l' =
    match l0 with
    | [] -> l'
    | a :: l1 -> rev_append0 l1 (a :: l')
  in rev_append0 l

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

type transition_kind =
| TK_Cancel
| TK_Transfer
| TK_Ack_terminal

(** val all_transition_kinds : transition_kind list **)

let all_transition_kinds =
  TK_Cancel :: (TK_Transfer :: (TK_Ack_terminal :: []))

type prior_disposition_kind =
| PD_None
| PD_Current_exact
| PD_Current_other
| PD_Projected_exact
| PD_Projected_other

(** val all_prior_disposition_kinds : prior_disposition_kind list **)

let all_prior_disposition_kinds =
  PD_None :: (PD_Current_exact :: (PD_Current_other :: (PD_Projected_exact :: (PD_Projected_other :: []))))

type replay_decision =
| RD_Fresh
| RD_Already
| RD_Conflict

(** val replay_decide :
    transition_kind -> prior_disposition_kind -> replay_decision **)

let replay_decide _ = function
| PD_None -> RD_Fresh
| PD_Current_exact -> RD_Already
| PD_Current_other -> RD_Conflict
| PD_Projected_exact -> RD_Already
| PD_Projected_other -> RD_Conflict

type count_class =
| CC_Zero
| CC_One
| CC_Many

(** val all_count_classes : count_class list **)

let all_count_classes =
  CC_Zero :: (CC_One :: (CC_Many :: []))

type stimuli_decision =
| SD_Accept
| SD_Source_mismatch
| SD_Count_error

(** val stimuli_decide :
    transition_kind -> count_class -> bool -> stimuli_decision **)

let stimuli_decide _ count source_matches =
  match count with
  | CC_Zero -> SD_Count_error
  | CC_One -> if source_matches then SD_Accept else SD_Source_mismatch
  | CC_Many -> SD_Count_error

type selection_decision =
| SEL_Exact
| SEL_Incarnation_changed
| SEL_Not_pending
| SEL_Ambiguous

(** val selection_decide : count_class -> bool -> selection_decision **)

let selection_decide count incarnation_equal =
  match count with
  | CC_Zero -> SEL_Not_pending
  | CC_One -> if incarnation_equal then SEL_Exact else SEL_Incarnation_changed
  | CC_Many -> SEL_Ambiguous

type validate_decision =
| PV_Exact
| PV_Snapshot_changed
| PV_Incarnation_changed
| PV_Not_present
| PV_Duplicated

(** val validate_decide : count_class -> bool -> bool -> validate_decision **)

let validate_decide count entry_equal source_equal =
  match count with
  | CC_Zero -> PV_Not_present
  | CC_One ->
    if entry_equal
    then PV_Exact
    else if source_equal then PV_Incarnation_changed else PV_Snapshot_changed
  | CC_Many -> PV_Duplicated

module Verdict =
 struct
  type evidence =
  | Absent
  | Pending
  | Settled
  | Conflict

  type decision =
  | Insert
  | Resume
  | Confirm
  | Withhold

  (** val observe : bool -> bool -> bool -> evidence **)

  let observe same_post same_payload terminal =
    if same_post
    then if same_payload
         then if terminal then Settled else Pending
         else Conflict
    else Absent

  (** val combine : evidence -> evidence -> evidence **)

  let combine a b =
    match a with
    | Absent -> b
    | Pending ->
      (match b with
       | Absent -> a
       | Pending -> Conflict
       | Settled -> Conflict
       | Conflict -> Conflict)
    | Settled ->
      (match b with
       | Absent -> a
       | Pending -> Conflict
       | Settled -> Settled
       | Conflict -> Conflict)
    | Conflict ->
      (match b with
       | Absent -> a
       | Pending -> Conflict
       | Settled -> Conflict
       | Conflict -> Conflict)

  (** val decide : evidence -> decision **)

  let decide = function
  | Absent -> Insert
  | Pending -> Resume
  | Settled -> Confirm
  | Conflict -> Withhold
 end

module Checkpoint =
 struct
  type boundary =
  | Snapshot
  | Keeper_directory
  | Workspace_directory

  type operation =
  | Strict_rename
  | Retire_wal

  (** val required : operation -> boundary list **)

  let required = function
  | Strict_rename -> Keeper_directory :: (Workspace_directory :: [])
  | Retire_wal ->
    Snapshot :: (Keeper_directory :: (Workspace_directory :: []))

  (** val run : (boundary -> 'a1 option) -> boundary list -> 'a1 option **)

  let run check =
    let rec run0 = function
    | [] -> None
    | step :: rest ->
      (match check step with
       | Some reason -> Some reason
       | None -> run0 rest)
    in run0

  (** val confirm : (boundary -> 'a1 option) -> operation -> 'a1 option **)

  let confirm check op =
    run check (required op)
 end

module Coverage =
 struct
  type evidence =
  | Projected
  | Copied
  | Displaced
  | Replay

  (** val classify : bool -> bool -> bool -> bool -> bool -> evidence **)

  let classify snapshot projected copied older retained_id =
    if snapshot
    then if projected
         then Projected
         else if copied
              then Copied
              else if (&&) older retained_id then Displaced else Replay
    else Replay

  (** val covered : evidence -> bool **)

  let covered = function
  | Projected -> true
  | Copied -> true
  | Displaced -> true
  | Replay -> false

  (** val may_retire : ('a1 -> evidence) -> 'a1 list -> bool **)

  let may_retire certificate rows = match rows with
  | [] -> false
  | _ :: _ -> forallb (fun row -> covered (certificate row)) rows
 end

module Retained =
 struct
  type 'a evidence =
  | Exact of 'a
  | Conflict

  type result =
  | Import
  | Missing
  | Disagrees
  | Incomplete

  (** val combine :
      ('a1 -> 'a1 -> bool) -> 'a1 evidence -> 'a1 evidence -> 'a1 evidence **)

  let combine eqb left right =
    match left with
    | Exact x ->
      (match right with
       | Exact y -> if eqb x y then left else Conflict
       | Conflict -> Conflict)
    | Conflict -> Conflict

  (** val lookup :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 evidence option -> bool -> result **)

  let lookup eqb requested entry complete =
    match entry with
    | Some y ->
      (match y with
       | Exact x -> if eqb x requested then Import else Disagrees
       | Conflict -> Disagrees)
    | None -> if complete then Missing else Incomplete
 end

module Publication =
 struct
  type action =
  | Keep
  | Refresh
  | Reconfirm
  | Write

  (** val plan : bool -> bool -> bool -> action **)

  let plan unchanged strict confirmed =
    if unchanged
    then if strict then if confirmed then Refresh else Reconfirm else Keep
    else Write
 end

module Receipt =
 struct
  type action =
  | Insert
  | Resume
  | Confirm_queue
  | Sync_digest
  | Withhold

  (** val route : Verdict.evidence -> Verdict.evidence -> action **)

  let route digest queue =
    match Verdict.decide (Verdict.combine digest queue) with
    | Verdict.Insert -> Insert
    | Verdict.Resume -> Resume
    | Verdict.Confirm ->
      (match digest with
       | Verdict.Absent -> Confirm_queue
       | Verdict.Pending -> Confirm_queue
       | Verdict.Settled -> Sync_digest
       | Verdict.Conflict -> Confirm_queue)
    | Verdict.Withhold -> Withhold
 end

module Occurrence =
 struct
  (** val select : count_class -> bool -> bool -> selection_decision **)

  let select count same_source same_generation =
    selection_decide count ((&&) same_source same_generation)

  (** val restore : ('a1 -> bool) -> 'a1 -> 'a1 option -> 'a1 option **)

  let restore matches current legacy =
    if matches current
    then Some current
    else (match legacy with
          | Some old -> if matches old then Some old else None
          | None -> None)
 end

module TransferOwner =
 struct
  type side =
  | Outgoing
  | Incoming

  (** val accepts :
      ('a1 -> 'a1 -> bool) -> side -> 'a1 -> 'a1 -> 'a1 -> bool **)

  let accepts eqb side0 owner sender target =
    (&&) (negb (eqb sender target))
      (match side0 with
       | Outgoing -> eqb owner sender
       | Incoming -> eqb owner target)
 end

module Handoff =
 struct
  (** val authorize :
      bool -> (unit -> (unit, 'a1) result) -> (unit, 'a1) result **)

  let authorize bound check =
    if bound then Ok () else check ()

  type ('t, 's, 'tE, 'sE) delivery =
  | Target_pending of 'tE
  | Source_pending of 't * 'sE
  | Complete of 't * 's

  (** val deliver :
      (unit -> ('a1, 'a3) result) -> (unit -> ('a2, 'a4) result) -> ('a1,
      'a2, 'a3, 'a4) delivery **)

  let deliver place project =
    match place () with
    | Ok target ->
      (match project () with
       | Ok source -> Complete (target, source)
       | Error reason -> Source_pending (target, reason))
    | Error reason -> Target_pending reason
 end

module Destination =
 struct
  (** val same_key :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> 'a1 -> bool **)

  let same_key eqb sender operation0 owner prior =
    (&&) (eqb sender owner) (eqb operation0 prior)

  type action =
  | Replay
  | Operation_conflict
  | Receive
  | Attach
  | Source_conflict
  | Ambiguous

  (** val decide :
      ('a1 -> bool) -> ('a1 -> bool) -> ('a2 -> bool) -> ('a2 -> bool) -> 'a1
      list -> 'a2 list -> action **)

  let decide bound exact matches identical bindings pending =
    match find bound bindings with
    | Some b -> if exact b then Replay else Operation_conflict
    | None ->
      (match filter matches pending with
       | [] -> Receive
       | p :: l ->
         (match l with
          | [] -> if identical p then Attach else Source_conflict
          | _ :: _ -> Ambiguous))
 end

module ReturnedVerdict =
 struct
  type plan =
  | Ordinary of Receipt.action
  | Sync_return

  (** val route :
      bool -> Verdict.evidence -> Verdict.evidence -> Verdict.evidence -> plan **)

  let route received pending past digest =
    if received
    then (match pending with
          | Verdict.Absent ->
            Ordinary (Receipt.route digest (Verdict.combine pending past))
          | Verdict.Pending ->
            (match past with
             | Verdict.Absent ->
               (match digest with
                | Verdict.Absent ->
                  Ordinary
                    (Receipt.route digest (Verdict.combine pending past))
                | Verdict.Pending ->
                  Ordinary
                    (Receipt.route digest (Verdict.combine pending past))
                | Verdict.Settled -> Sync_return
                | Verdict.Conflict ->
                  Ordinary
                    (Receipt.route digest (Verdict.combine pending past)))
             | Verdict.Pending ->
               Ordinary (Receipt.route digest (Verdict.combine pending past))
             | Verdict.Settled ->
               (match digest with
                | Verdict.Absent -> Ordinary Receipt.Resume
                | Verdict.Pending ->
                  Ordinary
                    (Receipt.route digest (Verdict.combine pending past))
                | Verdict.Settled -> Sync_return
                | Verdict.Conflict ->
                  Ordinary
                    (Receipt.route digest (Verdict.combine pending past)))
             | Verdict.Conflict ->
               Ordinary (Receipt.route digest (Verdict.combine pending past)))
          | Verdict.Settled ->
            Ordinary (Receipt.route digest (Verdict.combine pending past))
          | Verdict.Conflict ->
            Ordinary (Receipt.route digest (Verdict.combine pending past)))
    else Ordinary (Receipt.route digest (Verdict.combine pending past))
 end

module VerdictArchive =
 struct
  type history =
  | Missing
  | Forwarded
  | Finished
  | Invalid

  (** val store : history -> bool -> history **)

  let store prior forward =
    match prior with
    | Missing -> if forward then Forwarded else Finished
    | Forwarded -> if forward then Forwarded else Finished
    | Finished -> Finished
    | Invalid -> Invalid

  (** val route :
      history -> bool -> Verdict.evidence -> Verdict.evidence ->
      ReturnedVerdict.plan **)

  let route prior received pending past =
    let evidence0 =
      match prior with
      | Missing -> Verdict.Absent
      | Forwarded -> Verdict.Settled
      | Finished -> Verdict.Settled
      | Invalid -> Verdict.Conflict
    in
    let eligible =
      match prior with
      | Missing -> received
      | Forwarded -> received
      | Finished -> false
      | Invalid -> false
    in
    ReturnedVerdict.route eligible pending past evidence0
 end

module Generation =
 struct
  type choice =
  | Keep
  | Replace
  | Conflict

  (** val ordinary :
      (unit -> ('a1 option, 'a2) result) -> bool -> (bool, 'a2) result **)

  let ordinary archive = function
  | true -> Ok false
  | false ->
    (match archive () with
     | Ok value -> (match value with
                    | Some _ -> Ok false
                    | None -> Ok true)
     | Error reason -> Error reason)

  (** val select :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool -> bool -> (unit -> bool) ->
      (unit -> bool) -> choice **)

  let select before left right forward_left forward_right identical compatible =
    if before left right
    then if (&&) forward_left (compatible ()) then Replace else Conflict
    else if before right left
         then if (&&) forward_right (compatible ()) then Keep else Conflict
         else if identical () then Keep else Conflict

  type 'a resolution =
  | Selected of 'a
  | Disputed of 'a * 'a

  (** val walk :
      ('a1 -> 'a1 -> choice) -> 'a1 -> 'a1 list -> 'a1 resolution **)

  let rec walk step current = function
  | [] -> Selected current
  | next :: rest ->
    (match step current next with
     | Keep -> walk step current rest
     | Replace -> walk step next rest
     | Conflict -> Disputed (current, next))

  (** val covers : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> bool **)

  let covers earlier lower upper received =
    (&&) (earlier lower received) (negb (earlier upper received))

  (** val linked :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> ('a2 -> bool) -> ('a3 ->
      ('a1 * 'a2) option) -> 'a3 list -> bool **)

  let linked earlier lower upper live inspect receipts =
    existsb (fun t ->
      match inspect t with
      | Some p ->
        let (received, arrival) = p in
        (&&) (covers earlier lower upper received) (live arrival)
      | None -> false) receipts

  (** val retired :
      ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> bool -> bool -> bool **)

  let retired earlier previous current recorded same_source =
    (&&) ((&&) recorded (earlier previous current)) same_source

  (** val address : bool -> bool -> bool -> bool -> bool **)

  let address named agrees omitted routed =
    (&&) named ((||) agrees ((&&) omitted (negb routed)))

  (** val retained : ('a1 -> bool) -> 'a1 list -> bool **)

  let retained =
    forallb

  (** val reissue :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 * 'a2) ->
      ('a1 * 'a2) -> 'a1 list -> bool **)

  let reissue earlier lt saved proposed previous =
    (&&)
      ((&&) (negb (earlier (fst proposed) (fst saved)))
        (negb (lt (snd proposed) (snd saved))))
      (forallb (fun old -> earlier old (fst saved)) previous)

  type reception =
  | Inserted
  | Attached

  (** val evidence : reception -> 'a1 -> 'a1 option **)

  let evidence kind stamp =
    match kind with
    | Inserted -> Some stamp
    | Attached -> None

  (** val resume :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a2 -> 'a2 -> bool) ->
      reception -> reception -> ('a1 * 'a2) -> ('a1 * 'a2) -> (unit -> 'a1
      list) -> bool **)

  let resume earlier lt eqb old next saved proposed previous =
    match old with
    | Inserted ->
      (match next with
       | Inserted -> reissue earlier lt saved proposed (previous ())
       | Attached -> false)
    | Attached ->
      (match next with
       | Inserted -> false
       | Attached -> eqb (snd saved) (snd proposed))
 end

module Observation =
 struct
  (** val reusable : ('a1 -> 'a1 -> bool) -> bool -> 'a1 -> 'a1 -> bool **)

  let reusable before fresh source observed =
    (&&) (negb fresh) (before source observed)

  type 'e failure =
  | Unavailable of 'e
  | Inconsistent of 'e

  (** val resolve :
      (bool -> ('a1, 'a2 failure) result) -> ('a1, 'a2 failure) result **)

  let resolve read =
    match read false with
    | Ok value -> Ok value
    | Error reason ->
      (match reason with
       | Unavailable e -> Error (Unavailable e)
       | Inconsistent _ -> read true)
 end

module TransferAdmission =
 struct
  type action =
  | No_marker
  | Save_return
  | Confirm_return
  | Refuse

  (** val plan :
      bool -> bool -> VerdictArchive.history -> Verdict.evidence ->
      Verdict.evidence -> action **)

  let plan new_entry eligible prior pending past =
    match VerdictArchive.route prior eligible pending past with
    | ReturnedVerdict.Ordinary action0 ->
      (match action0 with
       | Receipt.Insert -> Refuse
       | Receipt.Resume ->
         (match past with
          | Verdict.Absent -> No_marker
          | Verdict.Pending -> Refuse
          | Verdict.Settled ->
            if new_entry then Save_return else Confirm_return
          | Verdict.Conflict -> Refuse)
       | Receipt.Confirm_queue -> Refuse
       | Receipt.Sync_digest -> Refuse
       | Receipt.Withhold -> Refuse)
    | ReturnedVerdict.Sync_return ->
      if new_entry then Save_return else Confirm_return
 end

module Restoration =
 struct
  type 'a decision =
  | Install of 'a
  | Confirm of 'a
  | Incomplete

  (** val decide : ('a1 -> bool) -> 'a1 option -> 'a1 list -> 'a1 decision **)

  let decide matches intent bindings =
    match intent with
    | Some i -> if matches i then Install i else Incomplete
    | None ->
      (match find matches bindings with
       | Some b -> Confirm b
       | None -> Incomplete)
 end

module Claim =
 struct
  (** val claim :
      (unit -> (bool, 'a2) result) -> (unit -> ('a1, 'a2) result) -> ('a1
      option, 'a2) result **)

  let claim occupied save =
    match occupied () with
    | Ok value ->
      if value
      then Ok None
      else (match save () with
            | Ok a -> Ok (Some a)
            | Error e -> Error e)
    | Error e -> Error e
 end

module VerdictProducer =
 struct
  type spelling =
  | Exact
  | Padded
  | Blank

  (** val classify : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 -> 'a1 -> spelling **)

  let classify equal empty raw trimmed =
    if equal trimmed empty
    then Blank
    else if equal raw trimmed then Exact else Padded

  type 'name route =
  | Deliver of 'name
  | No_queue
  | Ambiguous

  (** val resolve : spelling -> 'a1 option -> 'a1 route **)

  let resolve written = function
  | Some keeper ->
    (match written with
     | Exact -> Deliver keeper
     | Padded -> Ambiguous
     | Blank -> Ambiguous)
  | None -> No_queue

  (** val admissible : bool -> spelling option -> bool **)

  let admissible finite = function
  | Some s -> (match s with
               | Exact -> finite
               | Padded -> false
               | Blank -> false)
  | None -> finite
 end

module BoardDelivery =
 struct
  (** val route : Verdict.evidence -> Verdict.evidence -> Verdict.decision **)

  let route live retired0 =
    match live with
    | Verdict.Absent ->
      (match retired0 with
       | Verdict.Absent -> Verdict.Insert
       | Verdict.Pending -> Verdict.Withhold
       | Verdict.Settled -> Verdict.Confirm
       | Verdict.Conflict -> Verdict.Withhold)
    | Verdict.Pending ->
      (match retired0 with
       | Verdict.Absent -> Verdict.Resume
       | Verdict.Pending -> Verdict.Withhold
       | Verdict.Settled -> Verdict.Resume
       | Verdict.Conflict -> Verdict.Withhold)
    | Verdict.Settled -> Verdict.Withhold
    | Verdict.Conflict -> Verdict.Withhold

  type recovery =
  | Fresh
  | Restore
  | Refuse
  | Unavailable

  (** val recover : Retained.result -> recovery **)

  let recover = function
  | Retained.Import -> Restore
  | Retained.Missing -> Fresh
  | Retained.Disagrees -> Refuse
  | Retained.Incomplete -> Unavailable
 end

module Admission =
 struct
  (** val available :
      ('a1 option, 'a2) result -> (unit -> (bool, 'a2) result) -> ('a1
      option, 'a2) result **)

  let available queue earlier =
    match queue with
    | Ok value ->
      (match value with
       | Some write ->
         (match earlier () with
          | Ok held0 -> Ok (if held0 then None else Some write)
          | Error reason -> Error reason)
       | None -> Ok None)
    | Error reason -> Error reason

  (** val held : ('a1 option, 'a2) result -> (bool, 'a2) result **)

  let held = function
  | Ok value -> (match value with
                 | Some _ -> Ok false
                 | None -> Ok true)
  | Error reason -> Error reason
 end

module WakeBatch =
 struct
  (** val scan :
      ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> ('a2 -> 'a3 -> 'a3) -> int ->
      'a3 -> 'a1 list -> 'a1 list -> 'a1 list * bool **)

  let scan key mem add =
    let rec scan0 room seen xs acc =
      match xs with
      | [] -> (acc, false)
      | x :: rest ->
        let k = key x in
        if mem k seen
        then scan0 room seen rest acc
        else ((fun fO fS n -> if n=0 then fO () else fS (n-1))
                (fun _ -> (acc, true))
                (fun n -> scan0 n (add k seen) rest (x :: acc))
                room)
    in scan0

  (** val select :
      ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> ('a2 -> 'a3 -> 'a3) -> int ->
      'a3 -> 'a1 list -> 'a1 list * bool **)

  let select key mem add room seen xs =
    let (backwards, deferred) = scan key mem add room seen xs [] in
    ((rev_append backwards []), deferred)

  (** val should_signal :
      ('a1 -> 'a2) -> ('a2 -> 'a3 -> bool) -> 'a3 -> 'a1 list -> 'a1 list ->
      bool **)

  let should_signal key mem pending inputs = function
  | [] -> existsb (fun x -> mem (key x) pending) inputs
  | _ :: _ -> true
 end
