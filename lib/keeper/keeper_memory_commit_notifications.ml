type store = Ordinary | Source_bound

type event =
  { keepers_dir : string
  ; keeper_id : string
  ; store : store
  ; revision : int
  }

let subscribers : (event -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

let notify_committed event =
  let module Notices = Keeper_memory_budget_laws.Notices in
  let reserved (exn, _) = Llm_provider.Reserved_exn.contains_reserved exn in
  let pending =
    List.fold_left
      (fun pending callback ->
         match callback event with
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
