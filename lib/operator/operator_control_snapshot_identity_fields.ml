(** Keeper identity fields of a row of the operator control snapshot. *)

open Operator_pending_confirm

;;

let keeper_runtime_identity_fields (meta : Keeper_meta_contract.keeper_meta) =
  let runtime_id =
    Json_encode.string_opt
      (Result.to_option (Keeper_meta_contract.runtime_route ~keeper_name:meta.name))
  in
  [ "runtime_id", runtime_id
  ; "runtime_canonical", runtime_id
  ; "selected_runtime_canonical", runtime_id
  ]
;;

(* The task the keeper holds. The execution surface ([focus]) reads this key
   off the snapshot row; a row without it showed every keeper as holding
   nothing (#31726). Every runtime keeper row carries the key, so [null] there
   is "holds no task". Declaration rows and persistent-agent rows have no meta
   to read and omit it. *)
let keeper_current_task_field (meta : Keeper_meta_contract.keeper_meta) =
  ( "current_task_id"
  , Json_encode.string_opt
      (Option.map Keeper_id.Task_id.to_string meta.current_task_id) )
;;
