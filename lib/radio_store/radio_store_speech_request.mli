type tool = Speak | Play

type spoken = private {
  original : string;
  consent : bool;
  delivery : Radio_station.Config.delivery option;
  request_choice_id : string option;
  (** A presenter's confirmation of one result for a written request. *)
  cue : string option;
  note : string option;
  alternative : bool option;
  reflection : Radio_store_copy.reflection option;
  guest : string option;
  prompt : string option;
  closing : bool;
  thread : string option;
  reply : string option;
  citation : Radio_store_script_form.citation option;
  excerpt : string option;
}

type t = private {
  channel : string option;
  revision : string option;
  track : Radio_station.Track.t option;
  listener : string option;
  speech : spoken option;
}

val read : tool -> Yojson.Safe.t -> (t, Radio_store_command.trouble) result
(** [Speak] and a [Play] with an introduction both require explicit
    consent. Only [Play] may omit the spoken line. *)
