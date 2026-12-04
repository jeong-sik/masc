(* See the interface. *)

let of_keeper_name name =
  match Authz_types.Engine_name.of_string name with
  | Ok engine_name -> Some (Sse_about.Keeper engine_name)
  | Error error ->
    Log.Keeper.error
      "Keeper event for %S not sent: the name is not an engine name (%s)"
      name
      (Authz_id.error_to_string error);
    None
;;
