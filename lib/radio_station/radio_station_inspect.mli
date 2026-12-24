(** What a settings file means, for a person or a test to read.
    [masc-addon-worker radio-settings] prints it. It reads the files and
    changes nothing. *)

type request

val request_of_args : string list -> (request, string) result
(** [FILE...], and [--at SECONDS] for each instant to say what is on the air. *)

val meaning : Radio_station_config.t -> int list -> ((string * Yojson.Safe.t) list, string) result
(** The [revision] and the [settings] of a station and, for each instant, what each
    channel has on. *)

val run : request -> out_channel -> (unit, string) result
(** Writes one line of JSON for each file: its [file] and either [refused] with the
    reason, or the [revision], the [settings] and, for each instant, what
    each channel has on. The error names how many files were refused. *)
