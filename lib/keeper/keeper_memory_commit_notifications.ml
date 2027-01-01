type store = Ordinary | Source_bound

type event =
  { keepers_dir : string
  ; keeper_id : string
  ; store : store
  ; revision : int
  }

type snapshot = int * Agent_core.Checkpoint_objects.digest
type rewrite = { before : snapshot; after : snapshot; affected : string list }

let subscribers : (event -> rewrite option -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe_with_rewrites callback = Subscriber_list.add subscribers callback
let subscribe callback = subscribe_with_rewrites (fun event _ -> callback event)

let dispatch event rewrite =
  let module Notices = Keeper_memory_budget_laws.Notices in
  let reserved (exn, _) = Llm_provider.Reserved_exn.contains_reserved exn in
  let pending =
    List.fold_left
      (fun pending callback ->
         match callback event rewrite with
         | () -> pending
         | exception exn ->
           let failure = exn, Printexc.get_raw_backtrace () in
           (match Notices.remember reserved pending failure with
            | Defer all -> all
            | Log ->
              Log.Keeper.warn
                "memory commit subscriber failed keeper=%s revision=%d: %s"
                event.keeper_id event.revision (Printexc.to_string exn);
              pending))
      [] (Subscriber_list.current subscribers)
  in
  match Notices.deliver pending with
  | Complete -> ()
  | Single (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
  | Multiple failures -> raise (Eio.Exn.Multiple failures)
;;

let notify_committed event = dispatch event None

(* A touch changes only last_seen. A replacement can carry earlier
   claims into an existing fact. A new fact can also return under the
   identity of an earlier departure. Never publish personal identities. *)
let affected_ids effects =
  let module Types = Keeper_memory_os_types in
  let ordinary = Librarian_effects.ordinary_projection effects in
  let removed ids (fact, reason) =
    let ids = Types.memory_id fact :: ids in
    match (reason : Librarian_effects.removal) with
    | Merged_into into | Revised_into into | Superseded_by into ->
      if Types.is_ordinary_memory_id into then into :: ids else ids
    | Dropped _ | Retracted _ | Support_lost _ | Molted _ -> ids
  in
  List.fold_left removed (List.map Types.memory_id ordinary.added) ordinary.removed
  |> List.sort_uniq String.compare
;;

let rewrite ~before ~after ~effects =
  let prior, basis = before and revision, digest = after in
  if Librarian_delivery_laws.number_after Int.max_int prior = Some revision && digest <> basis
  then Some { before; after; affected = affected_ids effects }
  else None
;;

let notify_ordinary ~keepers_dir ~keeper_id ~before ~after proof =
  let event = { keepers_dir; keeper_id; store = Ordinary; revision = fst after } in
  match before, proof with
  | Some prior, Some step when prior = step.before && after = step.after ->
    dispatch event (Some step)
  | None, _ | Some _, (None | Some _) -> notify_committed event
;;

module Publication = Keeper_memory_budget_laws.Publication

let capture f =
  match f () with
  | value -> Publication.Returned value
  | exception exn -> Publication.Threw [ exn, Printexc.get_raw_backtrace () ]
;;

let with_cleanup work cleanup =
  let result = capture work in
  let cleaned = capture cleanup in
  (* Combining a bare cancellation with another error via Eio.Exn.combine
     discards cancellation. Preserve both causes and both traces here. *)
  match Publication.finish List.append result cleaned with
  | Returned value -> value
  | Threw [ (exn, trace) ] -> Printexc.raise_with_backtrace exn trace
  | Threw failures -> raise (Eio.Exn.Multiple failures)
;;
