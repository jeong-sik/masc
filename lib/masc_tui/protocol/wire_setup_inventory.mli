(** Account setup wire codecs: the integrations on offer, their accounts, a credential, and a removal. *)

val setup_inventory_read_path : string

val setup_credential_path : string

type setup_integration = { id : string; configured_runtime_ids : string list }

(** The email a provider's own login file reports; [None] while the login was
    not read. *)
type setup_account_email = { integration_id : string; email : string option }

type setup_inventory = {
  integrations : setup_integration list;
  account_emails : setup_account_email list;
}

val decode_setup_inventory : Yojson.Safe.t -> (setup_inventory, string) result

val encode_setup_credential :
  provider_id:string -> secret:string -> source_revision:string -> Yojson.Safe.t
