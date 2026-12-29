(* See the interface. *)

module Store = Patchbay_patch_store

type refusal =
  | Invalid
  | Not_allowed
  | Already_exists
  | Changed_since_read
  | Not_stored
  | Storage_failed

let refusal_to_string = function
  | Invalid -> "invalid"
  | Not_allowed -> "not_allowed"
  | Already_exists -> "already_exists"
  | Changed_since_read -> "changed_since_read"
  | Not_stored -> "not_stored"
  | Storage_failed -> "storage_failed"

let record ~config ~actor ~action ~patch_id refusal =
  let details =
    match Patchbay_toml.validate_patch_id patch_id with
    | Ok id -> `Assoc [ ("patch_id", `String id) ]
    (* The text a caller sent for an id is not one, and can be anything. *)
    | Error (_ : string) -> `Assoc []
  in
  let outcome =
    match refusal with
    | None -> Audit_log.Success
    | Some refusal -> Audit_log.Failure (refusal_to_string refusal)
  in
  match
    Audit_log.log_action config ~agent_id:actor ~action:(Audit_log.Patch action)
      ~details ~outcome ()
  with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as exn) ->
      let bt = Printexc.get_raw_backtrace () in
      Printexc.raise_with_backtrace exn bt
  | exception exn ->
      Log.Misc.warn "no audit row of %s actor=%s: %s"
        (Audit_log.action_to_string (Audit_log.Patch action))
        actor (Printexc.to_string exn)

let change ~config ~actor ~action ~patch_id ~refusal write =
  Eio.Cancel.protect (fun () ->
      let outcome = write () in
      record ~config ~actor ~action ~patch_id (refusal outcome);
      outcome)

let save_refusal : Store.save_outcome -> refusal option = function
  | Store.Saved (_ : Patchbay_toml.patch_doc) -> None
  | Store.Save_validation_failure (_ : string)
  | Store.Save_jack_refused (_ : string)
  | Store.Save_walk_law_failure (_ : Patchbay_wiring.refusal list) -> Some Invalid
  | Store.Save_authority_denied (_ : string) -> Some Not_allowed
  | Store.Save_already_exists (_ : string) -> Some Already_exists
  | Store.Save_revision_conflict (_ : string) -> Some Changed_since_read
  | Store.Save_storage_failure (_ : Store.storage_failure) -> Some Storage_failed

let delete_refusal : Store.delete_outcome -> refusal option = function
  | Store.Deleted (_ : string) -> None
  | Store.Delete_not_found (_ : string) -> Some Not_stored
  | Store.Delete_revision_conflict (_ : string) -> Some Changed_since_read
  | Store.Delete_authority_denied (_ : string) -> Some Not_allowed
  | Store.Delete_validation_failure (_ : string) -> Some Invalid
  | Store.Delete_storage_failure (_ : Store.storage_failure) -> Some Storage_failed
