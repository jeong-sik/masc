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
   under the same lock, with the time of that refusal. A hold is the latest
   such refusal noted after the last answer. It reads the answers as the table
   does, but not the table's last refusal, which a newer reasonless refusal
   may be: a 401 reported late, behind that refusal, still holds. So the hold
   ends the same whatever order the reports arrive in. Its time is never later
   than the last refusal's, so an answer that releases the last refusal
   releases the hold; an answer between a 401 and a newer reasonless refusal
   releases the hold alone. *)
let held : (Runtime_quota_window.scope, for_person * float) Hashtbl.t = Hashtbl.create 4
let mu = Stdlib.Mutex.create ()

module Scope = struct
  type t = Runtime_quota_window.scope
  let equal = Runtime_quota_window.scope_equal
  let hash = Hashtbl.hash
end
module Answers = Runtime_scope_answers.Make (Scope)
module Settled = Runtime_scope_answers.Make (Scope)

(* Callers of the [take_] functions hold [mu]. *)
let take_refused ~scope ~at refusal =
  let admitted = Answers.after_answer scope at && Settled.eligible scope at in
  (match refusal, Hashtbl.find_opt refusals scope with
   | _, _ when not admitted -> ()
   | _, Some (_, held_at) when Float.compare at held_at < 0 -> ()
   | Refused_without_reason, Some (Every_request_refused, (_ : float)) -> ()
   | Refused_without_reason, (Some ((Credential_rejected | Refused_without_reason), (_ : float)) | None)
   | (Credential_rejected | Every_request_refused), (Some (_ : refusal * float) | None) ->
     Hashtbl.replace refusals scope (refusal, at));
  let hold cause =
    match Hashtbl.find_opt held scope with
    | Some (_, hold_at) when Float.compare at hold_at < 0 -> ()
    | Some (_ : for_person * float) | None -> Hashtbl.replace held scope (cause, at)
  in
  match admitted, refusal with
  | true, Credential_rejected -> hold Rejected_credential
  | true, Every_request_refused -> hold Refused_smallest_request
  | true, Refused_without_reason
  | false, (Credential_rejected | Refused_without_reason | Every_request_refused) -> ()
;;

let take_answered ~answered_at ~scope =
  Answers.remember scope answered_at;
  if Float.equal answered_at Float.infinity then Settled.forget scope;
  let release table =
    match Hashtbl.find_opt table scope with
    | Some (_, at) when Float.compare at answered_at <= 0 -> Hashtbl.remove table scope
    | Some _ | None -> ()
  in
  release refusals;
  release held
;;

let refused ~scope =
  Stdlib.Mutex.protect mu (fun () -> Hashtbl.find_opt refusals scope)

(* Callers hold [mu]. *)
let resolve_probe ~scope is_the_one change =
  match Hashtbl.find_opt refusals scope with
  | Some current when is_the_one current ->
    change ();
    true
  | Some _ | None -> false
;;

let settle_probe_answered ~scope is_the_one observed =
  resolve_probe ~scope is_the_one (fun () ->
    (* A probe discharges the captured receipt only. A different refusal
       at the same time can still be current. *)
    Settled.remember scope (snd observed);
    Hashtbl.remove refusals scope;
    Hashtbl.remove held scope)

let settle_probe_refused ~scope is_the_one ~at =
  resolve_probe ~scope is_the_one (fun () ->
    Hashtbl.replace refusals scope (Every_request_refused, at);
    Hashtbl.replace held scope (Refused_smallest_request, at))

type noted =
  | Refused of
      { refusal : refusal
      ; at : float
      }
  | Answered of float
  | Probe_answered of refusal * float
  | Probe_refused of
      { observed : refusal * float
      ; at : float
      }

(* A probe's end told by another process is about the entry that says the
   same here. *)
let take ~scope = function
  | Refused { refusal; at } -> take_refused ~scope ~at refusal
  | Answered answered_at -> take_answered ~answered_at ~scope
  | Probe_answered (refusal, at) ->
    let observed = refusal, at in
    ignore (settle_probe_answered ~scope (( = ) observed) observed : bool)
  | Probe_refused { observed; at } ->
    ignore (settle_probe_refused ~scope (( = ) observed) ~at : bool)

(* What refuses the account, without the times it answered at. Callers hold
   [mu]. *)
let against scope = Hashtbl.find_opt refusals scope, Hashtbl.find_opt held scope

(* A refusal can decide the runtime standing the Quotas view is told about, so
   a change reports to the rest observer as the other standing stores do.
   Answers are frequent; only one that removed a refusal reports. *)
let apply ~scope noted =
  let changed =
    Stdlib.Mutex.protect mu (fun () ->
      let before = against scope in
      take ~scope noted;
      against scope <> before)
  in
  if changed then Runtime_candidate_backpressure.notify_rest_recorded ();
  changed
;;

type held =
  { last : (refusal * float) option
  ; for_person : (for_person * float) option
  ; answered_at : float option
  ; settled_at : float option
  }

let nothing_held = { last = None; for_person = None; answered_at = None; settled_at = None }

(* Callers of the two below hold [mu]. *)
let held_now scope =
  { last = Hashtbl.find_opt refusals scope
  ; for_person = Hashtbl.find_opt held scope
  ; answered_at = Answers.last scope
  ; settled_at = Settled.last scope
  }
;;

let hold scope { last; for_person; answered_at; settled_at } =
  let put table = function
    (* A probe on the wire asks for the very entry it was sent for. *)
    | Some entry when Hashtbl.find_opt table scope = Some entry -> ()
    | Some entry -> Hashtbl.replace table scope entry
    | None -> Hashtbl.remove table scope
  in
  put refusals last;
  put held for_person;
  Answers.forget scope;
  Settled.forget scope;
  Option.iter (Answers.remember scope) answered_at;
  Option.iter (Settled.remember scope) settled_at
;;

let refusal_that_holds = function
  | Rejected_credential -> Credential_rejected
  | Refused_smallest_request -> Every_request_refused

(* [settled_at] is about a receipt that was discharged where it was held. *)
let notes_in { last; for_person; answered_at; settled_at = _ } =
  List.filter_map Fun.id
    [ Option.map (fun at -> Answered at) answered_at
    ; Option.map
        (fun (cause, at) -> Refused { refusal = refusal_that_holds cause; at })
        for_person
    ; Option.map (fun (refusal, at) -> Refused { refusal; at }) last
    ]
;;

let held_of ~scope = Stdlib.Mutex.protect mu (fun () -> held_now scope)

let adopt ~scope held =
  Stdlib.Mutex.protect mu (fun () -> hold scope held);
  Runtime_candidate_backpressure.notify_rest_recorded ()
;;

let join ~scope held =
  let changed =
    Stdlib.Mutex.protect mu (fun () ->
      let before = against scope in
      if held_now scope = nothing_held
      then hold scope held
      else List.iter (take ~scope) (notes_in held);
      against scope <> before)
  in
  if changed then Runtime_candidate_backpressure.notify_rest_recorded ();
  changed
;;

let observer : (Runtime_quota_window.scope -> noted -> changed:bool -> unit) Atomic.t =
  Atomic.make (fun _ _ ~changed:_ -> ())
let observe_notes tell = Atomic.set observer tell

let note ~scope noted =
  let changed = apply ~scope noted in
  (Atomic.get observer) scope noted ~changed
;;

let probe_ended ~scope settle noted =
  if Stdlib.Mutex.protect mu settle
  then (
    Runtime_candidate_backpressure.notify_rest_recorded ();
    (Atomic.get observer) scope noted ~changed:true)
;;

let note_refused ~scope ~at refusal = note ~scope (Refused { refusal; at })
let note_answered_at ~answered_at ~scope = note ~scope (Answered answered_at)
let note_answered ~scope = note_answered_at ~answered_at:Float.infinity ~scope

(* Here the entry is the very one the probe was sent for: a sibling may have
   noted an equal one since. *)
let probe_answered ~scope ((refusal, at) as observed) =
  probe_ended ~scope
    (fun () -> settle_probe_answered ~scope (( == ) observed) observed)
    (Probe_answered (refusal, at))

let probe_refused ~scope ~at observed =
  probe_ended ~scope
    (fun () -> settle_probe_refused ~scope (( == ) observed) ~at)
    (Probe_refused { observed; at })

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
