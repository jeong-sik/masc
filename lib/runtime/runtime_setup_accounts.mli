(** Explicit selected-account imports. The immutable private reference is scoped
    to the authorized workspace and selected integration/CLI. No account reads
    happen during ordinary catalog inspection. *)
type reference
type error = Invalid_reference | Private_storage_unavailable | Scope_mismatch
val error_message : error -> string
val reference_to_string : reference -> string
val reference_of_string : string -> (reference,error) result
type binding = private
  | Native_home of { account_home:string }
val register_home : workspace:string -> integration_id:string -> cli_path:string ->
  account_home:string -> (reference,error) result
(** Register a durable server-selected account reference without reading or
    copying authentication. References live with the user-global setup registry,
    independently of a setup transaction. Repeated selection of the same exact
    account and scope returns one reference; saving cannot invalidate another
    tab or a lost-response retry. Browser input cannot supply the account path. *)
val resolve : workspace:string -> integration_id:string -> cli_path:string ->
  reference -> (binding,error) result
(** A reference from another canonical workspace is refused. After relocation,
    reimport explicitly for new selections; already-saved global File credentials
    remain at their stable user-global paths. *)
val forget_home : account_home:string -> (unit,error) result
(** Removes every reference that names [account_home], by its spelling or its
    real path, whatever workspace and CLI it was scoped to, so no later
    selection resolves to it. Call it before the home itself is removed. With
    no registry there is nothing to forget. *)
