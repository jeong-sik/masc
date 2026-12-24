(** A text a tool sends into the conversation the Keeper is answering. *)

open Keeper_meta_contract

val conversation_in_hand :
  continuation_channel:Keeper_continuation_channel.t option ->
  Keeper_surface_post.post_target ->
  Keeper_continuation_channel.t option

val release_text :
  release_post:Keeper_chat_writer.release_post ->
  Keeper_continuation_channel.t option ->
  text:string ->
  parts:Keeper_chat_review.part list ->
  (unit, Keeper_tool_execution.t) result
(** Asks the answer cable of the conversation in hand. Without one the text
    answers nobody here and goes. *)

val channel_takes_text :
  meta:keeper_meta ->
  continuation_channel:Keeper_continuation_channel.t option ->
  Keeper_surface_post.post_target ->
  (unit, Keeper_tool_execution.t) result
