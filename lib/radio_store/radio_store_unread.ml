module Index = Map.Make (String)
module Laws = Radio_scripts_laws

(* This state belongs to one running station. A new process has not
   witnessed any earlier controller's delivery. No time or saved row
   can supply that observation. *)
type invitation = {
  script : string;
  channel : string;
  revision : int;
  message : string;
  event : string;
  retained_by : int option;
}

type t = { controller : int; pending : invitation Index.t }

let empty = { controller = 0; pending = Index.empty }
let controller t = t.controller
let clear t = { t with pending = Index.empty }
let attach generation t = { t with controller = Int.max generation t.controller }
let remove script t = { t with pending = Index.remove script t.pending }

let offer ~enabled ~live ~original ~channel ~message ~event (script : Laws.script) t =
  if Laws.watch_review enabled live original t.controller then
    let invite = { script = script.sc_id; channel; revision = script.sc_revision;
                   message; event; retained_by = None } in
    { t with pending = Index.add invite.script invite t.pending }
  else remove script.sc_id t

let retain ~message ~receipt t =
  let save entry =
    if String.equal entry.message message && String.equal entry.event receipt &&
       Option.is_none entry.retained_by then
      { entry with retained_by = Some t.controller }
    else entry in
  { t with pending = Index.map save t.pending }

let opened ~generation ~script ~revision ~event t =
  match Index.find_opt script t.pending with
  | Some entry when generation = t.controller && revision = entry.revision &&
                    String.equal event entry.event -> remove script t
  | Some _ | None -> t

(* Run in the transaction that has just discarded stale drafts.
   Taking an entry consumes it even when the final recheck refuses
   delivery. Rollback leaves the original entry untouched. *)
let take ~channel ~enabled ~pending t =
  let consider id entry (next, checks) =
    if not (String.equal channel entry.channel) then next, checks
    else
      let eligible = enabled && pending entry in
      match Laws.unread eligible entry.retained_by t.controller with
      | Await_reader -> next, checks
      | Forget_review -> Index.remove id next, checks
      | Recheck_delivery -> Index.remove id next, entry :: checks in
  let pending, checks = Index.fold consider t.pending (t.pending, []) in
  { t with pending }, List.rev checks
