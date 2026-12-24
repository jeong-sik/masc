(** The Candle appraisal Lane Add-on worker, run as
    [masc-addon-worker candle-appraiser --state-dir DIR].

    The server submits an appraisal through [candle_appraise]. The worker keeps
    it, lists it to the host until the host brings the model's judgment, and
    keeps that judgment for the server to read. It never calls a model. The
    server decodes the judgment and pays. *)

module State = Candle_appraiser_worker_state

type options

val options_of_args : string list -> (options, string) result
(** [Error] is what to tell the person who started it. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serves over stdio until the host closes it. *)
