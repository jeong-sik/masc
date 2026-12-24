(** One Keeper's personal Memory facts beside the names the connector has
    seen for their accounts and places. Only an administrator's private read
    may ask for them. *)

type fact =
  { fact : Keeper_memory_os_types.fact
  ; observation : Keeper_memory_os_types.personal_observation
  ; account_name : string option
  ; server_name : string option
  ; channel_name : string option
      (** The names are the ones the connector has seen, or [None]. The ids
          beside them stay the identity. *)
  }

type inventory =
  { revision : int
  ; facts : fact list
  }

val read
  :  config:Workspace.config
  -> keeper:string
  -> actor:string
  -> (inventory option, string) result
(** [Ok None]: the Keeper has no Memory snapshot. An answered read is logged
    with [actor] and the Keeper; the rows themselves stay out of the log. *)

val to_json : keeper:string -> inventory option -> Yojson.Safe.t
