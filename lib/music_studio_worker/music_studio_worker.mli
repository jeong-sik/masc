(** The Music Studio Lane Add-on worker, run as
    [masc-addon-worker music-studio --project-root DIR].

    A musician shares songs with Keepers. A Keeper reads a shared song, changes
    it, or hands in a phrase for bars that the musician selected. The songs
    themselves are in the hands of the installed music programs, which the
    Studio page uses, too. *)

module Companion = Music_studio_companion
module Request = Music_studio_request
module State = Music_studio_state

type options

val options_of_args : string list -> (options, string) result
(** [Error] is what to tell the person who started it. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serves over stdio until the host closes it. *)

val diagnostic : string list -> in_channel -> now:float -> int
(** [masc-addon-worker music-diagnostic DIR]: keeps the one diagnostic that is
    given as JSON, for the editors. The result is the exit status: 0 when it is
    kept, 2 when there is no such diagnostic, 1 when it could not be kept. *)
