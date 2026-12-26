(** A reply that a reviewer reads before the channel does. *)

(** A file a reply carries, as the channel will show it. *)
type file =
  { filename : string
  ; title : string option
  ; content_type : string
  ; size_bytes : int
  ; stand_in : Keeper_chat_review.block option
      (** The description of an upload substitute, when one is selected. *)
  }

(** All a run leaves for the channel, before any of it is sent. *)
type reply =
  { stage : Keeper_chat_run_signal.reply_stage
      (** For the host's refusal notice. Never included in the draft. *)
  ; text : string
      (** The visible answer with private file references removed. Empty
          for a run that ended without one. *)
  ; blocks : Keeper_chat_review.block list
      (** Descriptions and public destinations without transport credentials. *)
  ; files : file list
      (** Only files selected for upload, with masked labels. *)
  ; unavailable_files : int
      (** Distinct read and masking failures. No private metadata or diagnostics. *)
  }

val ask :
  (reply -> (unit, string) result) ->
  private_refs:string list ->
  stage:Keeper_chat_run_signal.reply_stage ->
  text:string ->
  blocks:Keeper_chat_review.block list ->
  items:Keeper_chat_reply_media.item list ->
  unavailable_files:int ->
  (unit, string) result
(** Ask for the release of the reply. One with no text, block or file asks
    nothing. An exception from the reviewer is a refusal, and cancellation
    propagates. *)
