type origin = {
  guild_id : string option;
  channel_id : string;
  original_message_id : string;
}

type target = { keeper : string; chat_id : string; origin : origin }

type refusal = Binding_changed | Discord_unconfigured | Local_request_refused | Discord_rejected
type state = Sending | Delivered of string | Refused of refusal | Outcome_unknown

val max_files : int
(** The most files one reply carries. The server refuses more. *)

type delivery = As_files | As_voice_message
(** How the attached files are posted. *)

type body = private
  | Text of string  (** Not blank. *)
  | Files of {
      text : string;  (** Empty, or not blank. *)
      first : Wire_attachment.t;
      rest : Wire_attachment.t list;
    }
  | Voice_message of Wire_attachment.t
      (** One sound file. Discord takes no text on a voice message. *)
(** What one reply carries. Only {!make_body} builds one. *)

type body_error =
  | Empty_reply
  | Too_many_files
  | Repeated_file of Wire_attachment.t
      (** The same attachment id twice. An id names the bytes. *)
  | Voice_needs_one_file
  | Voice_carries_no_text
  | Voice_needs_audio of Wire_attachment.t
      (** Not MP3, WAV, OGG, MP4 or WebM audio. MIDI holds notes, not sound. *)

val make_body :
  content:string ->
  delivery:delivery ->
  Wire_attachment.t list ->
  (body, body_error) result
(** Blank [content] is no text. Other text is kept as written. *)

val body_content : body -> string
val body_files : body -> Wire_attachment.t list
val body_delivery : body -> delivery

type request =
  | Send of { target : target; operation_id : string; body : body }
  | Status of { target : target; operation_id : string }

val decode_origin : message:Yojson.Safe.t -> surface:Yojson.Safe.t -> origin option
(** Returns a target only for a recorded external Discord user row with an
    exact source message and coherent channel/thread coordinates. *)

val equal_target : target -> target -> bool
val path : request -> string
val identity : request -> target * string
val encode : workspace:Wire_common.expected_workspace -> request -> Yojson.Safe.t
val decode : request -> Yojson.Safe.t -> (state, string) result
(** Rejects a receipt that names any other operation, Keeper, row, or origin. *)
