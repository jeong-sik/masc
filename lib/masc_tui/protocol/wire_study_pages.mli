(** A page resumes one installation's published study, in raw byte offsets.
    A response never chooses the next offset or the next question. *)

type t

val start :
  instance:Yojson.Safe.t -> ask_id:string -> Yojson.Safe.t -> (t, string) result
(** Read [study_pages] and the live package's reply limit. *)

val arguments : t -> Yojson.Safe.t

type chunk = { data : string; next : t option }

val decode : t -> Yojson.Safe.t -> (chunk, string) result
(** [next = None] only after the last declared byte. The bytes in [data]
    can end in the middle of a UTF-8 character. *)
