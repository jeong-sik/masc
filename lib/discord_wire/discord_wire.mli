(** Discord wire values shared by the clients, Gate and Keeper. *)

module Snowflake : sig
  type t
  val of_string : string -> t option
  (** A positive unsigned 64-bit ID in canonical decimal form. Preserve it
      as a string on the wire. See {{:https://docs.discord.com/developers/reference#snowflakes}Snowflakes}. *)
  val to_string : t -> string
  val is_valid : string -> bool
end

module Emoji : sig
  val name_limit : int
  (** Maximum characters in a component emoji name. *)

  val valid : id:string option -> name:string -> bool
  (** Outbound reactions and components use either a single Unicode emoji
      sequence or a custom emoji name and ID. Discord owns availability. *)
end

module Text : sig
  val prefix : limit:int -> string -> string
  (** A preview keeps only complete grapheme clusters within the scalar
      budget. It can be empty even when there is room for one scalar. *)

  val chunks : string -> limit:int -> string Seq.t
  (** Lossless message parts within a scalar budget. Only a cluster which
      cannot fit by itself may span parts. A nonpositive limit leaves the
      input whole. Empty input produces no parts. *)
end

val max_files_per_message : int
(** Attachments on one Create Message request. *)
