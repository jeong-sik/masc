(* See the interface. *)

open Authz_types
open Authz_records

open Result.Syntax

let make zone ~user_id ~provider_account_id ~runtime_id ~asked ~self_effects ~draw =
  let* grant_id =
    Authz_write.draw_id ~draw ~of_string:Grant_id.of_string ~taken:(fun grant_id ->
      Authz_state.grant_id_used (Authz_zone.snapshot zone).state grant_id)
  in
  let* () =
    Authz_write.write
      zone
      ~author:(Author.person user_id)
      ~kind:Authz_record.Kind.Runtime
      (Authz_runtime_event.to_body
         (Authz_runtime_event.Made
            { runtime_id; provider_account_id; asked; user_id; grant_id; self_effects }))
  in
  Ok grant_id
;;

let owned (state : Authz_state.t) user_id =
  Authz_runtime_state.owned_by state.Authz_state.runtimes user_id
;;
