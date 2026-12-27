(** What became of a recording that [masc voice-transcribe] gave the server,
    and how the command ends. A program that asks again after the wrong ending
    sends the recording twice. *)

type error =
  | Not_sent of string
      (** The server that was found is no longer the workspace's. The recording
          was not sent to it, or it refused the session without reading it. *)
  | Refused of { status : int; sentence : string }
      (** The server refused the caller or the size of the recording before it
          asked a transcription service. *)
  | Unanswered of string  (** No answer came. The recording may have been sent. *)
  | Failed of Masc.Voice_transcription_failure.t
  | Http_status of int
  | Unreadable  (** A success answer without a transcript. *)

val of_answer :
  refusal:(status:int -> string -> string) -> status:int -> string -> (Yojson.Safe.t, error) result
(** The server's answer, {!Masc.Voice_bridge.transcription_json}. [refusal]
    writes the sentence for a caller that the server turned away. *)

type ending =
  { code : string  (** For [--status-fd]. *)
  ; reason : string
  ; recording : Voice_transcription_exit.t
  }

val ending : error -> ending
