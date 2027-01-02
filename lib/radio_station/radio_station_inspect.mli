(** What a settings document means, for the station or its operator to read.
    [masc-addon-worker radio-settings] prints it and changes nothing. *)

type request

val protocol : Yojson.Safe.t
(** The version of the single-document exchange on standard input. *)

val request_of_args : string list -> (request, string) result
(** [FILE...] with [--at SECONDS] for each instant, or [--read] or
    [--protocol] on its own. *)

val meaning : Radio_station_config.t -> int list -> ((string * Yojson.Safe.t) list, string) result
(** The [revision] and the [settings] of a station and, for each instant, what each
    channel has on. *)

val run : input:in_channel -> request -> out_channel -> (unit, string) result
(** [--read] consumes one bounded TOML document from [input] and returns
    one JSON line with [revision] and [settings] or [refused]. A refusal
    is a successful exchange. [--protocol] prints {!protocol}.

    File requests also name each [file] and include [instants] on success.
    An error reports how many files were refused. *)
