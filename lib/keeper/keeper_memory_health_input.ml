type event =
  { keepers_dir : string
  ; keeper_id : string
  }

let subscribers : (event -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

(* Every caller has already committed its write, and several still have
   bookkeeping to do after this call (a config journal to clear, an Owner
   command to answer). A subscriber belongs to another lifecycle, so whatever
   it raises, a cancellation included, is reported like any failure; the
   caller's next suspension point still sees a cancellation of its own fiber.
   Subscribers must not yield, so they cannot observe one here. *)
let notify current event =
  List.iter
    (fun callback ->
       match callback event with
       | () -> ()
       | exception exn ->
         Log.Keeper.warn ~keeper_name:event.keeper_id
           "memory health input subscriber failed keepers_dir=%s: %s"
           event.keepers_dir (Printexc.to_string exn))
    current
;;

let written ~keepers_dir ~keeper_id =
  match Subscriber_list.current subscribers with
  | [] -> ()
  | current ->
    (match Unix.realpath keepers_dir with
     | keepers_dir -> notify current { keepers_dir; keeper_id }
     | exception Unix.Unix_error (error, _, _) ->
       Log.Keeper.warn ~keeper_name:keeper_id
         "memory health input written under %s, which no longer resolves: %s"
         keepers_dir (Unix.error_message error))
;;
