module Ks = Authz_keeper_state

type keeper =
  { keeper_id : string
  ; engine_name : string
  ; runtime_id : string option
  ; readers : Authz_keeper_event.readers
  }

let of_owned owned =
  List.map
    (fun (keeper_id, (keeper : Ks.keeper)) ->
      { keeper_id = Authz_types.Keeper_id.to_string keeper_id
      ; engine_name = Authz_types.Engine_name.to_string keeper.Ks.engine_name
      ; runtime_id = Option.map Authz_types.Runtime_id.to_string keeper.Ks.runtime
      ; readers = keeper.Ks.readers
      })
    owned
;;

let load state user_id = of_owned (Authz_keeper.owned state user_id)
