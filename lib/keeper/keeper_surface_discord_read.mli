(** Live reads of a bound Discord channel and its server. *)

val handle_discord_surface_read :
  base_path:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  mode:Keeper_surface_read_mode.surface_read_mode ->
  Keeper_tool_execution.t

module For_testing : sig
  val discord_live_read_view :
    mode:string -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
  (** The data a live Discord read of [mode] returns for the response body
      [data]: its shape check, then the fields the mode keeps. *)

  val discord_live_read_writers :
    mode:string -> Yojson.Safe.t -> (Outside_text_writer.identity list, string) result
  (** The writers that read hands over with its data. *)
end
