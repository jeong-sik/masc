(** Discord wire values shared by the clients, Gate and Keeper. *)

module Snowflake : sig
  type t
  val of_string : string -> t option
  (** A positive unsigned 64-bit ID in canonical decimal form. Preserve it
      as a string on the wire. See {{:https://docs.discord.com/developers/reference#snowflakes}Snowflakes}. *)
  val to_string : t -> string
  val is_valid : string -> bool
end

val max_files_per_message : int
(** Attachments on one Create Message request. *)
