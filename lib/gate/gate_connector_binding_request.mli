(** The bodies of [POST /api/v1/gate/connector/bind] and [.../unbind], parsed
    into what the route does with them.

    Every connector takes [{"channel_id","keeper_name"}]. Discord also takes a
    target kind ([channel] or [server], with [target_id]) and the row's stance
    ([trigger], [unmentioned]). A connector given a field it does not read is refused here, not
    ignored. An omitted owner permits an unguarded unbind. A supplied owner
    must be a single nonblank string. *)

type bind_target =
  | Shared_channel of string
      (** The row every connector but Discord keeps: one channel id. *)
  | Discord_row of
      { target : Channel_gate_discord_binding.target
      ; stance : Channel_gate_discord_binding.stance
      }
      (** Discord's row, with the default stance when the body names none. *)

type bind =
  { target : bind_target
  ; keeper_name : string
  }

type unbind_target =
  | Shared_channel_id of string
  | Discord_target of Channel_gate_discord_binding.target

type unbind =
  { subject : unbind_target
  ; expected_keeper_name : string option
        (** Remove the row only while this Keeper owns it. *)
  }

val parse_bind : connector_id:string -> Yojson.Safe.t -> (bind, string) result
(** [Error] is the 400 message. *)

val parse_unbind : connector_id:string -> Yojson.Safe.t -> (unbind, string) result
(** [Error] is the 400 message. An unbind names no stance. *)

type operation = Bind of bind | Unbind of unbind

val with_committed_change :
  connector_id:string -> operation -> Yojson.Safe.t -> Yojson.Safe.t
(** Attach the acknowledged operation to the status read after a successful
    mutation. For an unguarded removal [keeper_name] is null. A later
    binding read may be unavailable or reflect another change. *)
