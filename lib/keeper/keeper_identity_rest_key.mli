(** The key one REST read sends: the entry of the Keeper's secrets that the
    service's declaration names as [token_env], read when the call is made
    and only when this Keeper's own commands receive that entry
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.3).

    A key in the Keeper's own scope is received on any runtime: it is the
    Keeper's own. A key in the shared scope is received only when this
    Keeper's runtime hands that name over. A docker Keeper's container holds
    every entry. A remote_ssh Keeper's commands hold the names in its
    endpoint's [env_allowlist]
    ({!Keeper_sandbox_ssh.admitted_secret_name}). A micro_vm guest is handed
    no secret entry. A GitHub token name and a name the wire refuses are
    dropped for every Keeper, as the shell path drops them for a remote_ssh
    Keeper.

    The decision is the shell path's, for the reason the design gives: an
    endpoint's allowlist already keeps another person's Keeper from reaching
    a shared key in its shell, and the read must not reach it where the
    shell cannot. [projected_env_value] reads an entry without asking this,
    so it is not the reader here.

    This reads files when asked and sends nothing. *)

val read :
  base_path:string -> keeper_name:string -> token_env:string -> (string, string) result
(** The key's value, or the words that refuse it. The words name the entry
    and say where it has to be for this Keeper's commands to receive it, so
    the model can tell the operator. A refusal is the caller's to record as
    a policy rejection: nothing was sent. *)
