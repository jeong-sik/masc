(** What Google Cloud Text-to-Speech is sent for one message, and how its
    answer is read. *)

type voice
(** A Google voice by its full name, such as [ko-KR-Chirp3-HD-Charon]. *)

val voice_of_string : string -> voice option
(** [None] unless the name starts with a language and a region and goes on to
    name a voice. The request carries the language beside the name, and the
    name is the only place a configuration states it. *)

val expected_voice : string
(** What such a name is, for the message that refuses another text. *)

val request_body : voice -> message:string -> Yojson.Safe.t
(** The body of [text:synthesize], asking for MP3. *)

val clip_of_answer : string -> (string, string) result
(** The clip's bytes out of the answer's body, a JSON object that holds them
    in base64. [Error] says what the body lacks and repeats none of it. *)
