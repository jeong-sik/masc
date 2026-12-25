(** Multi-Account RBAC local-operator sign-in ([masc login]), and what the
    commands that act as the local operator share.

    [masc login] checks the host-local operator session
    ([<base_path>/.masc/auth/local-operator.session]) against a confirmed
    loopback listener and trades the key only when no stored session works, or
    auto-bootstraps / checks the workspace offline under the BasePath lease. No
    legacy bearer tokens or query-string credentials are ever minted or
    emitted. *)

val login_cmd : int Cmdliner.Cmd.t

(** Runs [f] while this process holds the lease of [base_path]. [Error] without
    running it when another process holds the lease. *)
val with_lease
  :  base_path:string
  -> (unit -> ('a, string) result)
  -> ('a, string) result

(** Whether the server answers that it is ready, asked without a credential. *)
val check_ready
  :  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t
  -> Server_upgrade_preparation.server_listener
  -> (unit, string) result

(** Opens a workspace the way a boot does, for a caller that holds its lease: one
    that was never set up is set up with a host-local operator first. *)
val ensure_bootstrapped_multi_account
  :  base_path:string
  -> config_dir:string option
  -> ( [ `Bootstrapped of Authz_boot_mode_read.multi_account
       | `Existing of Authz_boot_mode_read.multi_account
       ]
       , string )
       result
