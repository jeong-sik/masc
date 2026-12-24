module Operation_id = Keeper_chat_operation.Operation_id
module Actor = Keeper_owner_actor
module Store = Keeper_owner_store

let enter (a : Actor.t) ~operation_id ~execution_digest ~child =
  if Actor.chat_child_runs a ~token:child operation_id
  then
    Store.write a ~label:"admit official checkpoint dispatch" (fun store ->
      Keeper_chat_preparation_wait.enter_direct_preparation store ~now:(a.now ())
        ~operation_id ~execution_digest)
  else Actor.refuse "official dispatch admission requires its exact executing child"
;;

(* A wait the store refused to write is kept until the child ends, when its
   settlement writes it again. *)
let wait (a : Actor.t) ~operation_id ~execution_digest ~observed ~failure ~child =
  match Keeper_internal_error.guidance_preparation_failure failure with
  | Some detail when Actor.chat_child_runs a ~token:child operation_id ->
    let response = Store.write a ~label:"retain direct preparation wait" (fun store ->
      Keeper_chat_preparation_wait.wait_direct_preparation store ~now:(a.now ())
        ~operation_id ~execution_digest ~observed ~detail) in
    (match response with
     | Error (Keeper_owner_error.Store_unavailable _ | Keeper_owner_error.Store_fenced _) ->
       a.unpersisted_preparation_wait <- Some
         { preparation_operation = operation_id
         ; preparation_digest = execution_digest
         ; preparation_checkpoint = observed
         ; preparation_failure = failure
         ; preparation_child = child
         }
     | Ok _ -> a.unpersisted_preparation_wait <- None
     | Error (Keeper_owner_error.Reducer_rejected _ | Keeper_owner_error.Operation_rejected _ | Keeper_owner_error.Owner_stopping | Keeper_owner_error.Owner_closed) -> ());
    response
  | Some _ | None ->
    Actor.refuse "preparation wait requires its exact executing child and a pre-dispatch preparation failure"
;;

let retry (a : Actor.t) ~operation_id ~expected_revision ~execution_digest =
  Actor.unless_stopping a (fun () ->
    Store.write a ~label:"retry retained direct preparation" (fun store ->
      Keeper_chat_preparation_wait.retry_direct_preparation store ~now:(a.now ())
        ~operation_id ~expected_revision ~execution_digest))
;;
