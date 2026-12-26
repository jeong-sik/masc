(** How [masc voice-transcribe] ends when it has no transcript, for a program
    that started it and must know whether asking again could send the recording
    twice. *)

type t =
  | Not_sent
      (** The recording certainly did not reach a transcription service. *)
  | May_have_been_sent

val status : t -> int

val of_status : int -> t
(** Of any exit status but 0. One that the command does not give itself, as
    after a crash, tells nothing, so the recording may have been sent. *)
