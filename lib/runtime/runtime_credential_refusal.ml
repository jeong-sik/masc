(* See the [.mli]. A [Hashtbl] under [Stdlib.Mutex], as in
   [Runtime_quota_window]: notes come from Keeper fibers on several domains
   and reads come from the HTTP projection. *)

type refusal =
  | Credential_rejected
  | Refused_without_reason
  | Every_request_refused

let refusals : (Runtime_quota_window.scope, refusal * float) Hashtbl.t = Hashtbl.create 4
let mu = Stdlib.Mutex.create ()

(* A refusal can decide the runtime standing the Quotas view is told about,
   so a note reports to the rest observer as the other standing stores do. *)
let note_refused ~scope ~at refusal =
  Stdlib.Mutex.protect mu (fun () ->
    match refusal, Hashtbl.find_opt refusals scope with
    | Refused_without_reason, Some (Every_request_refused, (_ : float)) -> ()
    | Refused_without_reason, (Some ((Credential_rejected | Refused_without_reason), (_ : float)) | None)
    | (Credential_rejected | Every_request_refused), (Some (_ : refusal * float) | None) ->
      Hashtbl.replace refusals scope (refusal, at));
  Runtime_candidate_backpressure.notify_rest_recorded ()

(* Answers are frequent; only one that removed a refusal reports. *)
let note_answered ~scope =
  let removed =
    Stdlib.Mutex.protect mu (fun () ->
      let held = Hashtbl.mem refusals scope in
      if held then Hashtbl.remove refusals scope;
      held)
  in
  if removed then Runtime_candidate_backpressure.notify_rest_recorded ()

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
  resolve_probe ~scope ~observed (fun () -> Hashtbl.remove refusals scope)

let probe_refused ~scope ~at observed =
  resolve_probe ~scope ~observed (fun () ->
    Hashtbl.replace refusals scope (Every_request_refused, at))

let refused_at ~scope =
  match refused ~scope with
  | Some ((Credential_rejected | Every_request_refused), at) -> Some at
  | Some (Refused_without_reason, (_ : float)) | None -> None

module For_testing = struct
  type snapshot = (Runtime_quota_window.scope * (refusal * float)) list

  let snapshot () =
    Stdlib.Mutex.protect mu (fun () -> List.of_seq (Hashtbl.to_seq refusals))

  let restore entries =
    Stdlib.Mutex.protect mu (fun () ->
      Hashtbl.reset refusals;
      List.iter (fun (scope, entry) -> Hashtbl.replace refusals scope entry) entries)
end
