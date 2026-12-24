(** The rows of a Keeper's identity: its accounts and the services they reach. *)

(** What a service's row of the identity tab reaches. *)
type identity_service_accounts =
  | Default_only  (** The service's row acts on [default]. *)
  | Account_rows_follow of { default_held : bool }
      (** Refresh and disconnect on the service's row reach no account; a
          login there still starts [default], the account it names, which
          [default_held] says is held or not. *)
  | Accounts_unlisted of string
      (** The service's row acts on [default]; the account folders did not list. *)

(** A row of a Keeper's identity tab. A service held under an account other
    than [default], or with an account whose catalog does not read, has a row
    for each of its accounts after it; refreshing and disconnecting happen on
    those rows. The switch is the service's on every row. *)
type keeper_identity_entry =
  | Identity_oauth of {
      provider : string;
      label : string;
      attached : bool;  (** Whether the [default] account is attached. *)
      enabled : bool option;
      accounts : identity_service_accounts;
    }
  | Identity_oauth_account of {
      provider : string;
      account : Masc_tui_protocol.Wire_keeper_oauth.oauth_attached_account;
      enabled : bool option;
    }
  | Identity_github

val identity_row_of_entry : keeper_identity_entry -> Keeper_context_store.identity_row

val selected_identity_entry : Model.t -> name:string -> keeper_identity_entry option
(** The selected row of a Keeper's identity tab, found by what it names.
    [None] when the picked row is not on the tab. *)

val keeper_identity_entries : Model.t -> name:string -> keeper_identity_entry list

val keeper_identity_lines :
  width:int -> name:string -> Model.t -> Detail_text.styled_line list
