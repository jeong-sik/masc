(** Keeper dispatch dependency inversion ref.

    See [keeper_dispatch_ref.mli] for the rationale. *)

(* TEL-OK: dependency-inversion ref module — telemetry lives in the
   registered backing dispatch (Keeper_tool_surface / Keeper_tool_surface_ops handlers). *)
type external_effect_authorizer =
  operation:string ->
  input:Yojson.Safe.t ->
  continue:(unit -> Tool_result.result option) ->
  Tool_result.result option

(* See the signature in [keeper_dispatch_ref.mli]. The
   type is abstract there, so a caller-supplied string cannot become one. *)
module Turn_caller = struct
  type t =
    { keeper_name : string
    ; access_caller : Keeper_access.caller
    ; origin_turn_ref : Ids.Turn_ref.t option
    }

  let of_running_turn ?turn_ref (meta : Keeper_meta_contract.keeper_meta) =
    let keeper_name = meta.Keeper_meta_contract.name in
    { keeper_name
    ; access_caller = Keeper_access.caller_of_keeper_turn keeper_name
    ; origin_turn_ref = turn_ref
    }
  ;;

  let keeper_name t = t.keeper_name
  let origin_turn_ref t = t.origin_turn_ref
  let access_caller t = t.access_caller
  let sender t = Keeper_identity.Keeper_id.of_string t.keeper_name
end

let dispatch
  : (config:Workspace.config
     -> caller:Turn_caller.t
     -> publication_recovery_provider:
          Keeper_publication_recovery_availability.provider
     -> ?sw:Eio.Switch.t
     -> ?clock:float Eio.Time.clock_ty Eio.Resource.t
     -> ?proc_mgr:Eio_unix.Process.mgr_ty Eio.Resource.t
     -> ?net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
     -> ?mcp_session_id:string
     -> ?authorize_external_effect:external_effect_authorizer
     -> name:string
     -> args:Yojson.Safe.t
     -> unit
     -> Tool_result.result option)
      ref
  =
  ref (fun ~config:_ ~caller:_ ~publication_recovery_provider:_ ?sw:_ ?clock:_ ?proc_mgr:_ ?net:_ ?mcp_session_id:_ ?authorize_external_effect:_ ~name ~args:_ () ->
    failwith
      (Printf.sprintf
         "keeper_dispatch_ref: dispatch called for tool %S before boot registration — \
          ensure Server_bootstrap registers the keeper dispatch backing"
         name))
;;
