type event =
  { keepers_dir : string
  ; keeper_id : string
  }

let subscribers : (event -> unit) Subscriber_list.t = Subscriber_list.create ()
let subscribe callback = Subscriber_list.add subscribers callback

(* With no subscriber the directory is not resolved either. *)
let written ~keepers_dir ~keeper_id =
  match Subscriber_list.current subscribers with
  | [] -> ()
  | _ :: _ ->
    (match Unix.realpath keepers_dir with
     | keepers_dir ->
       Subscriber_list.notify subscribers ~keeper_name:keeper_id ~name:"memory health inputs"
         (fun callback -> callback { keepers_dir; keeper_id })
     | exception Unix.Unix_error (error, _, _) ->
       Log.Keeper.warn ~keeper_name:keeper_id
         "memory health input written under %s, which no longer resolves: %s"
         keepers_dir (Unix.error_message error))
;;
