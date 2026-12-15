(* See the [.mli]. A [Hashtbl] under [Stdlib.Mutex], as in
   [Runtime_quota_window]: notes come from Keeper fibers on several domains
   and reads come from the HTTP projection. *)

type refusal =
  | Credential_rejected
  | Refused_without_reason
  | Every_request_refused

type for_person =
  | Rejected_credential
  | Refused_smallest_request

let refusals : (Runtime_quota_window.scope, refusal * float) Hashtbl.t = Hashtbl.create 4

(* The scopes a refusal only a person can clear holds, beside [refusals] and
   under the same lock, with the time of that refusal. It is written only with
   a refusal the table keeps, so it is never newer than the last refusal. A
   later reasonless refusal replaces the last refusal and leaves the hold, so
   an answer releases the hold by the hold's own time: an answer noted late,
   after a newer reasonless refusal, still releases the older 401. *)
let held : (Runtime_quota_window.scope, for_person * float) Hashtbl.t = Hashtbl.create 4
let mu = Stdlib.Mutex.create ()

module Scope = struct
  type t = Runtime_quota_window.scope
  let equal = Runtime_quota_window.scope_equal
  let hash = Hashtbl.hash
end
module Answers = Runtime_scope_answers.Make (Scope)
module Settled = Runtime_scope_answers.Make (Scope)

(* A refusal can decide the runtime standing the Quotas view is told about,
   so a note reports to the rest observer as the other standing stores do. *)
let note_refused ~scope ~at refusal =
  Stdlib.Mutex.protect mu (fun () ->
    let kept =
      match refusal, Hashtbl.find_opt refusals scope with
      | _, _ when not (Answers.after_answer scope at && Settled.eligible scope at) -> false
      | _, Some (_, held_at) when Float.compare at held_at < 0 -> false
      | Refused_without_reason, Some (Every_request_refused, (_ : float)) -> false
      | Refused_without_reason, (Some ((Credential_rejected | Refused_without_reason), (_ : float)) | None)
      | (Credential_rejected | Every_request_refused), (Some (_ : refusal * float) | None) ->
        Hashtbl.replace refusals scope (refusal, at);
        true
    in
    match kept, refusal with
    | true, Credential_rejected -> Hashtbl.replace held scope (Rejected_credential, at)
    | true, Every_request_refused -> Hashtbl.replace held scope (Refused_smallest_request, at)
    | true, Refused_without_reason
    | false, (Credential_rejected | Refused_without_reason | Every_request_refused) -> ());
  Runtime_candidate_backpressure.notify_rest_recorded ()

(* Answers are frequent; only one that removed a refusal reports. *)
let note_answered_at ~answered_at ~scope =
  let removed =
    Stdlib.Mutex.protect mu (fun () ->
      Answers.remember scope answered_at;
      if Float.equal answered_at Float.infinity then Settled.forget scope;
      let release table =
        match Hashtbl.find_opt table scope with
        | Some (_, at) when Float.compare at answered_at <= 0 ->
          Hashtbl.remove table scope;
          true
        | Some _ | None -> false
      in
      let refusal_removed = release refusals in
      let hold_removed = release held in
      refusal_removed || hold_removed)
  in
  if removed then Runtime_candidate_backpressure.notify_rest_recorded ()

let note_answered ~scope = note_answered_at ~answered_at:Float.infinity ~scope

let refused ~scope =
  Stdlib.Mutex.protect mu (fun () -> Hashtbl.find_opt refusals scope)

let resolve_probe ~scope ~observed change =
  let changed =
    Stdlib.Mutex.protect mu (fun () ->
      match Hashtbl.find_opt refusals scope with
      | Some current when current == observed ->
        change ();
        true
      | Some _ | None -> false)
  in
  if changed then Runtime_candidate_backpressure.notify_rest_recorded ()

let probe_answered ~scope observed =
  resolve_probe ~scope ~observed (fun () ->
    (* A probe discharges the captured receipt only. A different refusal
       at the same time can still be current. *)
    Settled.remember scope (snd observed);
    Hashtbl.remove refusals scope;
    Hashtbl.remove held scope)

let probe_refused ~scope ~at observed =
  resolve_probe ~scope ~observed (fun () ->
    Hashtbl.replace refusals scope (Every_request_refused, at);
    Hashtbl.replace held scope (Refused_smallest_request, at))

let held_for_person ~scope =
  Stdlib.Mutex.protect mu (fun () -> Option.map fst (Hashtbl.find_opt held scope))

let refused_at ~scope =
  match refused ~scope with
  | Some ((Credential_rejected | Every_request_refused), at) -> Some at
  | Some (Refused_without_reason, (_ : float)) | None -> None

module For_testing = struct
  type snapshot =
    { refusals : (Runtime_quota_window.scope * (refusal * float)) list
    ; held : (Runtime_quota_window.scope * (for_person * float)) list
    ; answers : Answers.snapshot
    ; settled : Settled.snapshot
    }

  let snapshot () =
    Stdlib.Mutex.protect mu (fun () ->
      { refusals = List.of_seq (Hashtbl.to_seq refusals)
      ; held = List.of_seq (Hashtbl.to_seq held)
      ; answers = Answers.snapshot ()
      ; settled = Settled.snapshot ()
      })

  let restore saved =
    Stdlib.Mutex.protect mu (fun () ->
      Answers.restore saved.answers;
      Settled.restore saved.settled;
      Hashtbl.reset refusals;
      Hashtbl.reset held;
      List.iter (fun (scope, entry) -> Hashtbl.replace refusals scope entry) saved.refusals;
      List.iter (fun (scope, entry) -> Hashtbl.replace held scope entry) saved.held)
end
