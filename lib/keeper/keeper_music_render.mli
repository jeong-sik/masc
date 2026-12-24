(** [keeper_music_render]: an alphaTex score made into files a Keeper can send.

    The host's [masc-alphatex] renders the notation to PNG, the score to a
    Standard MIDI File, and the score to WAV audio. FluidSynth plays the WAV
    with the SoundFont that runtime.toml's [\[tui\] midi_soundfont] names;
    without that setting alphaTab plays it with the small font it ships. The
    result's [audio] says which, and names the notes the SoundFont has no
    sample for, which are silent. Each file becomes the Keeper's ephemeral
    attachment, and the result names them by [attachment_id]. *)

type output =
  | Score  (** PNG of the whole score: staff and tab, as the score declares. *)
  | Midi  (** Standard MIDI File with a track for each part. *)
  | Audio  (** WAV, 44.1 kHz stereo 16-bit. *)

val all_outputs : output list
(** Every output, in the order a result lists them. *)

val output_name : output -> string
(** ["score" | "midi" | "audio"], as the tool's [outputs] argument spells it. *)

val executable_name : string
(** ["masc-alphatex"], looked up on the server's [PATH]. *)

val source_max_bytes : int
(** The largest [source] accepted, in bytes. *)

type request = private
  { source : string
  ; outputs : output list
        (** Non-empty, without repeats, in {!Score}, {!Midi}, {!Audio} order. *)
  }

val request_of_args : Yojson.Safe.t -> (request, string) result
(** Read [{"source": ..., "outputs": [...]}]. [source] must be non-blank and
    at most {!source_max_bytes}. [outputs] defaults to score and midi; an
    empty list, an unknown name, a repeat or a non-string is an error. *)

val configured_soundfont : base_path:string -> string option
(** The file that [\[tui\] midi_soundfont] names in the workspace's
    runtime.toml. The page's player gets its instruments from it too. *)

val handle :
  base_path:string ->
  keeper_name:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** Render [args] and store each output as [keeper_name]'s ephemeral
    attachment. Every requested output is stored, or the call fails:
    - bad arguments are [Policy_rejection];
    - [masc-alphatex] absent from [PATH] is [Dependency_unavailable], and so
      is a configured SoundFont this host cannot play;
    - alphaTex that does not parse is [Policy_rejection], with alphaTab's
      diagnostics;
    - files the attachment store could not keep are [Policy_rejection]: a WAV
      that [masc-alphatex] stopped at its limit, one file over the store's
      limit, or files over the Keeper's temporary budget together;
    - any other render or storage failure is [Runtime_failure]. *)

module For_testing : sig
  val run :
    executable:string ->
    soundfont:string option ->
    base_path:string ->
    keeper_name:string ->
    request ->
    Keeper_tool_execution.t
  (** {!handle} after its arguments are read, [masc-alphatex] is found and
      runtime.toml is read, with [executable] and [soundfont] in their place. *)
end
