(* See the [.mli]. A [Hashtbl] under [Stdlib.Mutex], as in
   [Runtime_quota_window]: notes come from Keeper fibers on several domains
   and reads come from the HTTP projection. *)

type refusal =
  | Credential_rejected
  | Refused_without_reason
  | Every_request_refused

let refusals : (Runtime_quota_window.scope, refusal * float) Hashtbl.t = Hashtbl.create 4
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
    match refusal, Hashtbl.find_opt refusals scope with
    | _, _ when not (Answers.after_answer scope at && Settled.eligible scope at) -> ()
    | _, Some (_, held_at) when Float.compare at held_at < 0 -> ()
    | Refused_without_reason, Some (Every_request_refused, (_ : float)) -> ()
    | Refused_without_reason, (Some ((Credential_rejected | Refused_without_reason), (_ : float)) | None)
    | (Credential_rejected | Every_request_refused), (Some (_ : refusal * float) | None) ->
      Hashtbl.replace refusals scope (refusal, at));
  Runtime_candidate_backpressure.notify_rest_recorded ()

(* Answers are frequent; only one that removed a refusal reports. *)
let note_answered_at ~answered_at ~scope =
  let removed =
    Stdlib.Mutex.protect mu (fun () ->
      Answers.remember scope answered_at;
      if Float.equal answered_at Float.infinity then Settled.forget scope;
      match Hashtbl.find_opt refusals scope with
      | Some (_, at) when Float.compare at answered_at <= 0 ->
        Hashtbl.remove refusals scope;
        true
      | Some _ | None -> false)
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
    Hashtbl.remove refusals scope)

let probe_refused ~scope ~at observed =
  resolve_probe ~scope ~observed (fun () ->
    Hashtbl.replace refusals scope (Every_request_refused, at))

let refused_at ~scope =
  match refused ~scope with
  | Some ((Credential_rejected | Every_request_refused), at) -> Some at
  | Some (Refused_without_reason, (_ : float)) | None -> None

module For_testing = struct
  type snapshot =
    (Runtime_quota_window.scope * (refusal * float)) list *
    Answers.snapshot * Settled.snapshot

  let snapshot () =
    Stdlib.Mutex.protect mu (fun () ->
      List.of_seq (Hashtbl.to_seq refusals), Answers.snapshot (), Settled.snapshot ())

  let restore (entries, answers, settled) =
    Stdlib.Mutex.protect mu (fun () ->
      Answers.restore answers;
      Settled.restore settled;
      Hashtbl.reset refusals;
      List.iter (fun (scope, entry) -> Hashtbl.replace refusals scope entry) entries)
end
