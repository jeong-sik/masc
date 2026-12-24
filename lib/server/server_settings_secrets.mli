(** Reads the secret values of this server for a move and writes those of
    another server here
    (RFC a-servers-settings-move-in-one-file, 6).

    A value that is here is never replaced: the one it would replace could not
    be brought back. *)

val operators : config:Workspace.config -> string -> (unit, string) result
(** Whether a Keeper of this name is the operators' to change, by the
    authorization records and by its declaration. An [Error] is why not. It does
    not say that the Keeper exists. *)

type left_out =
  { name : string
  ; reason : string
  }

type found =
  { secrets : Settings_secrets.secret list
  ; left_out : left_out list  (** What stays behind although its group was asked for. *)
  }

val read
  :  config:Workspace.config
  -> Settings_secrets.group list
  -> (found, string) result
(** [Error] when a store does not read. A person's Keeper gives nothing. *)

type standing =
  | Add
  | Same
  | Refused of string

type row =
  { secret : Settings_secrets.secret
  ; standing : standing
  }

val plan : config:Workspace.config -> Settings_secrets.secret list -> row list
(** Writes nothing. *)

type applied =
  { name : string
  ; outcome : Server_settings_apply.outcome
  }

val apply
  :  config:Workspace.config
  -> agent:string
  -> Settings_secrets.secret list
  -> string list
  -> applied list
(** Writes the secrets of these {!Settings_secrets.name}s, each through the
    save its own screen uses and judged again right before. No connector is
    told: a token that arrives is used from the next start of the server. The
    audit log gets the names. *)
