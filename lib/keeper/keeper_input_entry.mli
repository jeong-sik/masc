(** One input a Keeper turn takes, as the model reads it (RFC
    every-keeper-input-lands-in-one-inbox §4.7).

    Every chat input goes through {!render}: one input or a batch, typed on
    the dashboard or posted on a connector. The turn's inputs are one user
    message. Each input starts with a tag line: its place in the turn, who
    sent it, where it came in, when it was received and where the reply
    goes. Every runtime is handed these same blocks. *)

type t =
  { speaker : Keeper_input_speaker.t
  ; surface : Surface_ref.t  (** Where the input came in. *)
  ; received_at : float
      (** When the Owner admitted the input, in Unix seconds: the
          operation's [created_at]. A stored fact, so a turn that starts
          again renders the same bytes. *)
  ; reply_to : Keeper_continuation_channel.t
  ; quoted : string list
      (** Lines the host read for this input, such as the message it
          answers. They sit between the tag and the input's text. *)
  ; blocks : Keeper_multimodal_input.user_input_block list
      (** The input's own blocks, its text first
          ({!Keeper_chat_operation_batch.member_blocks}). *)
  }

val render :
  ?host_preface:string -> t list -> Keeper_multimodal_input.user_input_block list
(** The turn's user blocks, inputs in list order, tagged [1/n] to [n/n].

    - An input opens with its tag and quoted lines: in front of its first
      block when that is text, else in a text block of their own.
    - The speaker [Owner] is written [local_request], the word the admitted
      request source uses: a request with no other speaker, not a proven
      operator.
    - [host_preface] is host guidance for the whole turn. Only a connector
      turn has one, and it is written once, before the first input.
    - Text blocks that touch are joined with a blank line. A turn without
      media is therefore one text block, and every runtime sends it as the
      same bytes. *)

val text : Keeper_multimodal_input.user_input_block list -> string
(** The text blocks of {!render}, joined with a blank line: the turn's input
    as one string, for the copy of the user message the host keeps. *)

val prompt_and_blocks :
  Keeper_multimodal_input.user_input_block list ->
  string * Keeper_multimodal_input.user_input_block list
(** The prompt and explicit blocks a turn is sent with. A turn of one text
    block goes as its prompt with no explicit blocks: every runtime sends a
    prompt as that one text, and the text-only turn keeps its own handling
    (a paste correction appended to the prompt, Gate approval admission).
    A turn with media goes as blocks, with {!text} as its prompt. *)
