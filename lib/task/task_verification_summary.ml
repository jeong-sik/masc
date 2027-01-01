module Loop = Workspace_task_loop_event
module Status = Masc_domain.Task_status_tag
module Verdict = Masc_domain.Completion_verdict_tag
module Authority = Shared_types.Completion_authority_kind

let id_key = "verification_id"
let replaces = "supersedes_verification_id"
let answers = "follows_rejected_verification_id"

let related ~verification_id row =
  match row with
  | `Assoc fields ->
      List.exists (fun (key, value) ->
        (String.equal key id_key || String.equal key replaces || String.equal key answers)
        && value = `String verification_id) fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

type link = Replacement of string | Correction of string
type submission =
  { submitted_at : string
  ; previous : link option
  ; submitted_by : string option
  }
type source = Ledger of string | Verifier of string option
type decision =
  { verdict : Verdict.t
  ; source : source
  ; authority_kind : Authority.t
  ; authority_actor : string
  }

type facts =
  { submission : submission option
  ; decision : decision option
  ; next : link option
  }

type review_issue =
  | Store_unavailable
  | Record_invalid
  | Task_read_failed
  | Commit_intended
  | Commit_unknown
  | Commit_conflict
  | Publication_unconfirmed

type observation =
  | Not_observed
  | Indeterminate
  | Correction_only of string
  | Unconfirmed of { submission : submission option; next : link option; issue : review_issue }
  | Observed of facts

type t =
  { task_id : string
  ; verification_id : string
  ; observation : observation
  }

type retained =
  | No_commit
  | Unverifiable of review_issue
  | Approved_by of string
  | Rejected_by of { authority_actor : string; reason : string }

type reader =
  Workspace_core.config -> task_id:string -> verification_id:string -> retained

open Option.Syntax

(* A repeated outbox write is harmless. Two different answers to the same
   question cannot be resolved by whichever one happened to append last. *)
let record previous value =
  match previous with
  | Some other when other <> value -> None
  | Some _ | None -> Some (Some value)
;;

let text row name =
  let* value = Safe_ops.json_string_opt name row in
  if String.trim value = "" then None else Some value
;;

let predecessor row ~id ~from_status =
  let distinct parent = parent <> id && String.trim parent <> "" in
  match (from_status : Status.t) with
  | Todo | Done | Cancelled -> None
  | Claimed | In_progress | Awaiting_verification ->
      match Safe_ops.safe_member replaces row, Safe_ops.safe_member answers row with
      | `Null, `Null when not (Status.equal from_status Awaiting_verification) ->
          Some None
      | `String parent, `Null when Status.equal from_status Awaiting_verification && distinct parent ->
          Some (Some (Replacement parent))
      | `Null, `String parent when not (Status.equal from_status Awaiting_verification)
                                  && distinct parent ->
          Some (Some (Correction parent))
      | _ -> None
;;

(* The ledger admits open-ended payloads, but never two meanings of a key.
   In particular, the two Task keys must not select different histories. *)
let unambiguous ~task_id = function
  | `Assoc fields ->
      let keys = List.map fst fields in
      List.length keys = List.length (List.sort_uniq String.compare keys)
      && List.for_all (fun (key, value) ->
           not (String.equal key Loop.Key.transition_task || String.equal key Loop.Key.verdict_task)
           || value = `String task_id) fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> false
;;

let decision row ~decided_at verdict =
  let* authority_kind = Option.bind (text row "authority_kind") Authority.of_string in
  let* authority_actor = text row "authority_actor" in
  let status key = Option.bind (text row key) Status.of_string in
  let after = match verdict with Verdict.Approved -> Status.Done | Rejected -> Status.In_progress in
  if status Loop.Key.from_status = Some Status.Awaiting_verification
     && status Loop.Key.to_status = Some after
  then Some { verdict; source = Ledger decided_at; authority_kind; authority_actor }
  else None
;;

let observe ~task_id ~verification_id progress row =
  let* facts = progress in
  let* () = if unambiguous ~task_id row then Some () else None in
  let* id = text row id_key in
  let* at = text row Loop.Key.recorded_at in
  match Loop.of_json row with
  | Event (Transition { task_id = task; from_status; to_status; _ })
    when String.equal task task_id && Status.equal to_status Status.Awaiting_verification ->
      let* previous = predecessor row ~id ~from_status in
      if String.equal id verification_id then (
        let submitted_by = text row "agent" in
        let* submission = record facts.submission { submitted_at = at; previous; submitted_by } in
        Some { facts with submission })
      else (
        (* Only the edge points back to the requested verification. Never
           inherit the successor's submission body or its later decision. *)
        let* edge = previous in
        let* next = match edge with
          | Replacement parent when String.equal parent verification_id ->
              record facts.next (Replacement id)
          | Correction parent when String.equal parent verification_id ->
              record facts.next (Correction id)
          | Replacement _ | Correction _ -> None
        in
        Some { facts with next })
  | Event (Verdict { task_id = task; verdict; _ })
    when String.equal task task_id && String.equal id verification_id ->
      let* value = decision row ~decided_at:at verdict in
      let* decision = record facts.decision value in
      Some { facts with decision }
  | Event (Transition _ | Verdict _) | Unreadable_loop_row | Not_a_loop_row -> None
;;

let classify facts =
  (* Even the predecessor's own rows may be missing during outbox replay.
     Keep the successor's explicit edge but never supply a missing verdict. *)
  match facts.submission, facts.decision, facts.next with
  | None, None, None -> Not_observed
  | None, None, Some (Correction id) -> Correction_only id
  | None, None, Some (Replacement _)
  | Some _, None, _
  | _, Some _, None -> Observed facts
  | _, Some _, Some (Replacement _) -> Indeterminate
  | _, Some { verdict; _ }, Some (Correction _) ->
      (match verdict with
       | Verdict.Approved -> Indeterminate
       | Verdict.Rejected -> Observed facts)
;;

let of_rows ~task_id ~verification_id rows =
  let empty = { submission = None; decision = None; next = None } in
  let observation =
    match List.fold_left (observe ~task_id ~verification_id) (Some empty) rows with
    | None -> Indeterminate
    | Some facts -> classify facts
  in
  { task_id; verification_id; observation }
;;

let supplement (read : reader) config t =
  let ask submission next =
    let confirmed verdict authority_actor reason =
      let decision =
        { verdict
        ; source = Verifier reason
        ; authority_kind = Authority.System_llm_agent
        ; authority_actor
        }
      in
      (* An approval cannot precede a correction of a rejection. Apply
         the same consistency rules with either source of the decision. *)
      Some { t with observation = classify { submission; decision = Some decision; next } }
    in
    match read config ~task_id:t.task_id ~verification_id:t.verification_id with
    | No_commit -> None
    | Unverifiable issue -> Some { t with observation = Unconfirmed { submission; next; issue } }
    | Approved_by actor -> confirmed Verdict.Approved actor None
    | Rejected_by { authority_actor; reason } ->
        confirmed Verdict.Rejected authority_actor (Some reason)
  in
  match t.observation with
  | Not_observed -> ask None None
  | Correction_only id -> ask None (Some (Correction id))
  | Observed { submission; decision = None; next = ((None | Some (Correction _)) as next) } ->
      ask submission next
  | Indeterminate | Unconfirmed _
  | Observed { decision = Some _; _ }
  | Observed { decision = None; next = Some (Replacement _); _ } -> None
;;

let issue_name = function
  | Store_unavailable -> "store_unavailable"
  | Record_invalid -> "record_invalid"
  | Task_read_failed -> "task_read_failed"
  | Commit_intended -> "commit_intended"
  | Commit_unknown -> "commit_unknown"
  | Commit_conflict -> "commit_conflict"
  | Publication_unconfirmed -> "publication_unconfirmed"
;;

let submission_fields = function
  | None -> []
  | Some s ->
      ("submitted_at", `String s.submitted_at) ::
      (match s.previous with
       | None -> []
       | Some (Replacement id) -> [ replaces, `String id ]
       | Some (Correction id) -> [ answers, `String id ])
;;

let successor_fields = function
  | None -> []
  | Some (Replacement id) -> [ "superseded_by_verification_id", `String id ]
  | Some (Correction id) -> [ "followed_by_verification_id", `String id ]
;;

(* Receipt order is independent of the Task's current assignment. A verdict
   or a queue item alone never establishes that somebody should act on it. *)
type standing =
  | Pending of string
  | Returned of string
  | Live_return of { producer : string; reason : string option }
  | Inactive
  | Unknown

let pending (backlog : Masc_domain.backlog) t submitter =
  match Workspace_task_lifecycle.find_for_update ~task_id:t.task_id backlog.tasks with
  | Error _ -> Unknown
  | Ok (Some { task_status = AwaitingVerification { verification_id; assignee; _ }; _ }) ->
      if not (String.equal verification_id t.verification_id) then Inactive
      else if String.equal assignee submitter then Pending submitter
      else Unknown
  | Ok (Some { task_status = (Todo | Claimed _ | InProgress _ | Done _ | Cancelled _); _ })
  | Ok None -> Inactive
;;

(* History is retained for a bounded period, but delivery acknowledgement
   does not end a return. A current obligation can tell its producer what
   remains to do. It cannot supply a missing historical decision. *)
let outstanding backlog t ~submitter ~decision =
  match Workspace_task_rejection_outbox.current_rejection backlog ~task_id:t.task_id with
  | Error _ -> Unknown
  | Ok None ->
      (match submitter, decision with
       | Some producer, None -> pending backlog t producer
       | Some _, Some _ -> Inactive
       | None, _ -> Unknown)
  | Ok (Some item) ->
      if not (String.equal item.verification_id t.verification_id)
      then (match submitter with None -> Unknown | Some _ -> Inactive)
      else if Option.exists (fun name -> not (String.equal name item.producer)) submitter
      then Unknown
      else
        match decision, submitter with
        | None, _ -> Live_return { producer = item.producer; reason = Some item.reason }
        | Some d, _ when not
            (String.equal d.authority_actor (Masc_domain.completion_authority_actor item.authority)
             && String.equal (Authority.to_string d.authority_kind)
                  (Masc_domain.completion_authority_kind item.authority)) -> Unknown
        | Some _, Some producer -> Returned producer
        (* The decision still carries the reason. Only the identity of
           the current producer comes from the live return. *)
        | Some _, None -> Live_return { producer = item.producer; reason = None }
;;

let standing config t =
  let observe classify =
    match Workspace_backlog.read_backlog_r config with
    | Error _ -> Unknown
    | Ok backlog -> classify backlog
  in
  match t.observation with
  | Indeterminate | Unconfirmed _ -> Unknown
  | Not_observed -> observe (fun backlog -> outstanding backlog t ~submitter:None ~decision:None)
  | Correction_only _ | Observed { next = Some _; _ } -> Inactive
  | Observed { submission; decision; next = None } ->
      let submitter = Option.bind submission (fun s -> s.submitted_by) in
      match decision, submitter with
      | Some { verdict = Rejected; _ }, _ | None, Some _ ->
          observe (fun backlog -> outstanding backlog t ~submitter ~decision)
      | Some { verdict = Approved; _ }, Some _ -> Inactive
      | (None | Some { verdict = Approved; _ }), None -> Unknown
;;

let current_review config ~reader ~unreadable_rows ~include_reason t =
  let mine = Workspace_task_classify.same_task_actor config reader in
  let active state ~reader_is_submitter =
    [ "state", `String state; "reader_is_submitter", `Bool reader_is_submitter ]
  in
  let view =
    if unreadable_rows <> 0 || String.trim reader = "" then Unknown
    else standing config t
  in
  `Assoc (match view with
    | Pending name -> active "pending" ~reader_is_submitter:(mine name)
    | Returned name -> active "returned" ~reader_is_submitter:(mine name)
    | Live_return { producer; reason } ->
        if not (mine producer) then [ "state", `String "unknown" ]
        else
          active "returned" ~reader_is_submitter:true
          @ [ "source", `String "current_rejection" ]
          @ (match reason with
             | Some text when include_reason -> [ "reason", `String text ]
             | Some _ | None -> [])
    | Inactive -> [ "state", `String "inactive" ]
    | Unknown -> [ "state", `String "unknown" ])
;;

let to_yojson ~include_reason t =
  let state, fields =
    match t.observation with
    | Not_observed -> "not_observed", []
    | Indeterminate -> "indeterminate", []
    | Correction_only id -> "indeterminate", successor_fields (Some (Correction id))
    | Unconfirmed { submission; next; issue } ->
        "indeterminate",
        submission_fields submission @ [ "review_issue", `String (issue_name issue) ]
        @ successor_fields next
    | Observed { submission; decision; next } ->
        let state, reviewed = match decision, next with
          | None, Some (Replacement _) -> "superseded", []
          | None, (None | Some (Correction _)) -> "submission_only", []
          | Some d, _ ->
              let details = match d.source with
                | Ledger at -> [ "decided_at", `String at ]
                | Verifier reason ->
                    let extra = match reason with
                      | Some value when include_reason -> [ "reason", `String value ]
                      | Some _ | None -> []
                    in
                    ("source", `String "verifier_commit") :: extra
              in
              Verdict.to_string d.verdict,
              details @
              [ "authority_kind", `String (Authority.to_string d.authority_kind)
              ; "authority_actor", `String d.authority_actor ]
        in
        state, submission_fields submission @ reviewed @ successor_fields next
  in
  `Assoc (("task_id", `String t.task_id) :: ("verification_id", `String t.verification_id)
          :: ("state", `String state) :: fields)
;;
