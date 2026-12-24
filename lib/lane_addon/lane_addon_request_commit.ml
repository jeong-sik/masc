module Progress = Lane_addon_request_progress
open Result.Syntax

type 'error waiting =
  | Not_read of string
  | Not_applied of 'error
  | Not_shown

type 'error ending =
  | Settled
  | Superseded of { commit : Progress.commit; observed : Yojson.Safe.t }
  | Waiting of 'error waiting
  | Another_change
  | Not_judged

let same = Yojson.Safe.equal

(* The record keeps a change in canonical form, so a change that a host has
   just built is compared in that form. *)
let kept_as (kept : Progress.change) (change : Progress.change) =
  match Lane_addon_json.canonical change.before, Lane_addon_json.canonical change.after with
  | Ok before, Ok after -> same kept.before before && same kept.after after
  | Error _, _ | _, Error _ -> false
;;

let call_may_have_been_made = `Assoc [ "call", `String "may_have_been_made" ]

(* A look that shows anything but the start ends the change. So what is seen
   here is the state that the record keeps as the start. *)
let after_the_call ~told answered seen =
  `Assoc
    [ (match answered with
       | Ok () -> "call_answered", `String "applied"
       | Error error -> "call_refused", `String (told error))
    ; (match seen with
       | Ok (_ : Yojson.Safe.t) -> "seen", `String "still_before"
       | Error detail -> "not_read", `String detail)
    ]
;;

let settle ~progress ~save ~change ~observe ~apply ~told record =
  let look (commit : Progress.commit) =
    Result.bind (observe commit.change) Lane_addon_json.canonical
  in
  let close record commit outcome =
    let+ record = save record (Request_progress_laws.fact_of outcome) in
    ( record
    , match outcome with
      | Request_progress_laws.Made _ -> Settled
      | Overtaken observed -> Superseded { commit; observed } )
  in
  let pass record (commit : Progress.commit) =
    match look commit with
    | Error detail -> Ok (record, Waiting (Not_read detail))
    | Ok value ->
      (match Request_progress_laws.shown same commit.change value with
       | Over outcome -> close record commit outcome
       | Still_before before ->
         let* record = save record (Progress.Commit_retry_observed before) in
         let answered = apply commit.change in
         let seen = look commit in
         (match Request_progress_laws.ended same commit.change (Result.to_option seen) with
          | Some outcome -> close record commit outcome
          | None ->
            let+ record =
              save record (Progress.Commit_uncertain (after_the_call ~told answered seen))
            in
            ( record
            , Waiting
                (match seen, answered with
                 | Error detail, (Ok () | Error _) -> Not_read detail
                 | Ok _, Error error -> Not_applied error
                 | Ok _, Ok () -> Not_shown) )))
  in
  let rec go record =
    match Progress.phase (progress record) with
    | Judged _ ->
      let* record = save record (Progress.Commit_intended change) in
      go record
    | Committing commit | Commit_unknown (commit, _) | Finished commit | Conflicted (commit, _)
      when not (kept_as commit.change change) -> Ok (record, Another_change)
    | Committing _ ->
      let* record = save record (Progress.Commit_uncertain call_may_have_been_made) in
      go record
    | Commit_unknown (commit, _) -> pass record commit
    | Finished _ -> Ok (record, Settled)
    | Conflicted (commit, observed) -> Ok (record, Superseded { commit; observed })
    | Captured | Admission_wait _ | Dispatch_pending _ | Rejected _ | Subdividing _ | Subdivided _
      -> Ok (record, Not_judged)
  in
  go record
;;
