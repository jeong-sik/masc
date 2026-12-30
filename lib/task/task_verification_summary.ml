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
type submission = { submitted_at : string; previous : link option }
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

type observation =
  | Not_observed
  | Indeterminate
  | Correction_only of string
  | Observed of facts

type t =
  { task_id : string
  ; verification_id : string
  ; observation : observation
  }

type retained =
  | No_commit
  | Unverifiable
  | Confirmed of { verdict : Masc_domain.completion_verdict; authority_actor : string }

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
      | `Null, `String parent when Status.equal from_status In_progress && distinct parent ->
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
        let* submission = record facts.submission { submitted_at = at; previous } in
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
    match read config ~task_id:t.task_id ~verification_id:t.verification_id with
    | No_commit -> None
    | Unverifiable -> Some { t with observation = Indeterminate }
    | Confirmed { verdict; authority_actor } ->
        let reason = match verdict with
          | Masc_domain.Verdict_approved -> None
          | Masc_domain.Verdict_rejected { reason; _ } -> Some reason
        in
        let decision =
          { verdict = Masc_domain.completion_verdict_tag verdict
          ; source = Verifier reason
          ; authority_kind = Authority.System_llm_agent
          ; authority_actor
          }
        in
        (* An approval cannot precede a correction of a rejection. Apply
           the same consistency rules with either source of the decision. *)
        Some { t with observation = classify { submission; decision = Some decision; next } }
  in
  match t.observation with
  | Not_observed -> ask None None
  | Correction_only id -> ask None (Some (Correction id))
  | Observed { submission; decision = None; next = ((None | Some (Correction _)) as next) } ->
      ask submission next
  | Indeterminate
  | Observed { decision = Some _; _ }
  | Observed { decision = None; next = Some (Replacement _); _ } -> None
;;

let to_yojson ~include_reason t =
  let state, fields =
    match t.observation with
    | Not_observed -> "not_observed", []
    | Indeterminate -> "indeterminate", []
    | Correction_only id -> "indeterminate", [ "followed_by_verification_id", `String id ]
    | Observed { submission; decision; next } ->
        let submitted = match submission with
          | None -> []
          | Some s ->
              ("submitted_at", `String s.submitted_at) ::
              (match s.previous with
               | None -> []
               | Some (Replacement id) -> [ replaces, `String id ]
               | Some (Correction id) -> [ answers, `String id ])
        in
        let linked = match next with
          | None -> []
          | Some (Replacement id) -> [ "superseded_by_verification_id", `String id ]
          | Some (Correction id) -> [ "followed_by_verification_id", `String id ]
        in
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
        state, submitted @ reviewed @ linked
  in
  `Assoc (("task_id", `String t.task_id) :: ("verification_id", `String t.verification_id)
          :: ("state", `String state) :: fields)
;;
