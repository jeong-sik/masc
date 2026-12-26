(** The second file of a move: the values the settings only name. It is sealed
    under a passphrase the operator chose, and nothing of it is readable
    without the passphrase, not even the names. *)

type group =
  | Keeper_values
  | Provider_keys
  | Connector_tokens
      (** Asked for apart from the rest. A connector has no switch of its own:
          two servers with one token both answer. *)

val groups : group list
val group_to_string : group -> string
val group_of_string : string -> group option

type scope =
  | Every_keeper
  | One_keeper of string
      (** As the file has it: another server may have a Keeper of a name that
          this release refuses. *)

type secret =
  | Env of
      { scope : scope
      ; name : string
      ; value : string
      }
  | File of
      { scope : scope
      ; path : string  (** Where the Keeper sees it. *)
      ; value : string
      }
  | References of
      { scope : scope
      ; text : string  (** [refs.toml]. It names 1Password items and holds no value. *)
      }
  | Provider_key of
      { provider : string
      ; key : string
      }
  | Discord_token of string
  | Telegram_token of string
  | Slack_app of
      { keeper : string
      ; app_id : string
      ; app_token : string
      ; bot_token : string
      }

val group : secret -> group

val name : secret -> string
(** What a person reads and chooses by. It never holds a value. *)

val slack_app_name : string -> string
(** The {!name} of a Keeper's Slack app. It starts with words no Keeper can be
    called, so a value of a Keeper named [slack] does not share it. *)

type passphrase

val shortest_passphrase : int

val passphrase_of_string : string -> (passphrase, string) result
(** As it was typed. [Error] when it has fewer than {!shortest_passphrase}
    bytes: whoever has the file can try passphrases for as long as they like. *)

type open_error =
  | Not_this_file of string
  | Not_opened  (** Another passphrase, or a file that was changed. *)

val open_error_to_string : open_error -> string

val seal : passphrase -> secret list -> Yojson.Safe.t
(** The key is derived with scrypt (RFC 7914) from the passphrase and a fresh
    salt, and the list is sealed with ChaCha20-Poly1305 (RFC 8439). This takes
    seconds of one core, and so does {!unseal}. *)

val unseal : passphrase -> Yojson.Safe.t -> (secret list, open_error) result
