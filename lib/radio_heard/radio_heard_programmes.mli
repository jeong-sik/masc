(** The programmes that the operator lets the station listen to:
    [heard-programmes.toml] in the folder of its settings. *)

type programme = {
  id : string;
  title : string;
  publisher : string;
  page : string;  (** The address that is named as the source on the air. *)
  feed : string;  (** Of the podcast, an [https] address. *)
  hints : Voice_transcription_hints.t;
  minutes : int;  (** How much of the beginning of an episode is heard. *)
}

type t = { keep_hours : int;  (** How long a transcript stays. *) programmes : programme list }

val read : string -> (t, string) result
(** The file in this folder. Without it no programme is chosen. *)

val of_text : string -> (t, string) result

val chosen : t -> string -> bool
(** Whether the programme with this id is in the settings. *)
