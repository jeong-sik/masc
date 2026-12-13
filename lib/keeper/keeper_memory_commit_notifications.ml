type store = Ordinary | Source_bound

type event =
  { keepers_dir : string
  ; keeper_id : string
  ; store : store
  ; revision : int
  }

type subscription = { callback : event -> unit }

(* Registration also happens outside Eio. The protected sections only copy or
   update a small in-memory list; no callbacks or effects run under this lock. *)
let registry_mutex = Stdlib.Mutex.create ()
let subscriptions : subscription list ref = ref []

let subscribe callback =
  let subscription = { callback } in
  Stdlib.Mutex.protect registry_mutex (fun () ->
    subscriptions := subscription :: !subscriptions);
  fun () ->
    Stdlib.Mutex.protect registry_mutex (fun () ->
      subscriptions :=
        List.filter (fun current -> current != subscription) !subscriptions)
;;

let notify_committed event =
  let current =
    Stdlib.Mutex.protect registry_mutex (fun () -> !subscriptions)
  in
  let module Notices = Keeper_memory_budget_laws.Notices in
  let reserved (exn, _) = Llm_provider.Reserved_exn.contains_reserved exn in
  let pending =
    List.fold_left
      (fun pending subscription ->
         match subscription.callback event with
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
      [] current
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
