(* See the [.mli]. A [Hashtbl] under [Stdlib.Mutex], as in
   [Runtime_quota_window]: notes come from Keeper fibers on several domains
   and reads come from the HTTP projection. *)

type refusal =
  | Credential_rejected
  | Refused_without_reason
  | Every_request_refused

let refusals : (Runtime_quota_window.scope, refusal * float) Hashtbl.t = Hashtbl.create 4
let mu = Stdlib.Mutex.create ()

let note_refused ~scope ~at refusal =
  Stdlib.Mutex.protect mu (fun () ->
    match refusal, Hashtbl.find_opt refusals scope with
    | Refused_without_reason, Some (Every_request_refused, (_ : float)) -> ()
    | Refused_without_reason, (Some ((Credential_rejected | Refused_without_reason), (_ : float)) | None)
    | (Credential_rejected | Every_request_refused), (Some (_ : refusal * float) | None) ->
      Hashtbl.replace refusals scope (refusal, at))

let note_answered ~scope =
  Stdlib.Mutex.protect mu (fun () -> Hashtbl.remove refusals scope)

let refused ~scope =
  Stdlib.Mutex.protect mu (fun () -> Hashtbl.find_opt refusals scope)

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
