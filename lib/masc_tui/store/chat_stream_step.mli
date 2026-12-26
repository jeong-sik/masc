(** What a chat stream chunk asks of the buffer it reaches. *)

open Masc_tui_protocol

(** What a chunk says about the run. *)
type run =
  | Queued  (** It waits for its turn. *)
  | Starting
  | Under_way
  | Over  (** It ended, or its reply is whole. *)

type update = Chat_stream_buffer.t -> Chat_stream_buffer.t

type t =
  | Nothing
  | Note of { operation_id : string option; update : update }
      (** Adds to a buffer that is receiving. It opens none. *)
  | Bind of { member_id : string; execution_id : string }
      (** Names the execution that a member of a batch runs in. *)
  | Move of {
      operation_id : string option;
      run : run;
      control_token : string option;
      update : Chat_stream_buffer.t -> Chat_stream_buffer.t option;
    }
      (** Carries the run on, and may open a buffer for it. An update that
          returns [None] cannot name the buffer's operation. *)

val of_chunk : request_id:string -> Wire_chat_stream.chat_stream_chunk -> t
(** [request_id] is what the stream was opened for. *)
