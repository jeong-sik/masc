(** ElevenLabs, the voice service. *)

type t = {
  address : string;  (** Where it listens, for example {!address}. *)
  key_file : string option;  (** Without one, the key is in [ELEVENLABS_API_KEY]. *)
  model : string;  (** For recordings, for which nobody waits. *)
  connect : Radio_voices_dialogue.connect;
  dialogue_address : string;
}

val address : string

type service
(** One attempt uses the same credentials to check any rest and to call
    the provider. The secret stays here. *)

val service : Radio_voices_health.t -> t -> service
val key_id : service -> Radio_voices_health.key option
val configured_key : t -> Radio_voices_health.fingerprint option
(** Read the current configuration without starting a new use of the key. *)

val has_key : t -> bool

type patience = {
  whole : float;  (** Seconds for a whole recording. *)
  first : float;  (** Seconds until its first sound, or without anything new, while a listener waits. *)
}

type refusal = Radio_voices_laws.trouble * string

val recorded :
  service -> _ Eio.Time.clock -> patience -> voice:string -> language:string -> string -> (string, refusal) result
(** The MP3 file with these words. *)

val flash : service -> _ Eio.Time.clock -> patience -> voice:string -> language:string -> string -> (string, refusal) result
val turbo : service -> _ Eio.Time.clock -> patience -> voice:string -> string -> (string, refusal) result
(** The same from its quick models. The file is whole, as {!Radio_sounds.Mp3} counts it. *)
