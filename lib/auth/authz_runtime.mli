(* This module writes the record that makes a person the
   owner of a Runtime and gives them its Self grant. *)

(** Makes a Runtime on a provider account of its owner, against the writer zone
    (design 4.2-4.3, plan D1). The subscription verify route calls {!make} when
    a model of the person's account answered and called a tool. *)

(** Writes the record that makes [runtime_id], which asks
    [provider_account_id] for [asked], for [user_id], with a Self grant whose id
    is drawn by [draw] until it is unused and that allows [self_effects]. The
    result is that id. *)
val make
  :  Authz_zone.t
  -> user_id:Authz_types.User_id.t
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> runtime_id:Authz_types.Runtime_id.t
  -> asked:Authz_runtime_event.asked
  -> self_effects:Authz_types.Effect.Set.t
  -> draw:(unit -> string)
  -> (Authz_types.Grant_id.t, Authz_write.error) result

(** The Runtimes the person owns, in the order of their ids. *)
val owned
  :  Authz_state.t
  -> Authz_types.User_id.t
  -> (Authz_types.Runtime_id.t * Authz_runtime_state.runtime) list
