(** The key one REST read sends: the entry of the Keeper's secrets that the
    service's declaration names as [token_env], read when the request is
    about to be sent
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.3).

    An entry of the Keeper's own scope is read on every runtime, because it
    is the Keeper's own. An entry of the shared scope is read only when the
    commands of this Keeper's runtime receive it: a docker Keeper's container
    holds every entry, a remote_ssh Keeper's commands hold the names in its
    endpoint's [env_allowlist]
    ({!Keeper_sandbox_ssh.admitted_secret_name}), and a micro_vm guest is
    handed no secret entry. A GitHub token name and a name the wire refuses
    are dropped for every Keeper, as the shell path drops them for a
    remote_ssh Keeper.

    For a shared entry the decision is the shell path's, for the reason the
    design gives: an endpoint's allowlist already keeps another person's
    Keeper from reaching a shared key in its shell, and the read must not
    reach it where the shell cannot. [projected_env_value] reads an entry
    without asking this, so it is not the reader here.

    This reads files when asked and sends nothing. *)

val read :
  base_path:string -> keeper_name:string -> token_env:string -> (string, string) result
(** The key's value, or the words that refuse it. When the commands of this
    Keeper's runtime do not receive the entry, the words say what to do: set
    the entry in this Keeper's own secrets and, on a remote_ssh Keeper, that
    a shared entry reaches the commands only when the endpoint's allowlist
    lists the name. They are the same whether the shared store holds the
    entry or not and whether it can be read or not, so a refusal tells this
    Keeper nothing about what the shared store holds. A refusal is the
    caller's to record as a policy rejection: nothing was sent. *)
