(** Executables shipped with this radio package. *)

val protocol : string
(** The JSON reply of [masc-addon-worker radio-patchbay --protocol]. *)

val weather_protocol : string
(** The [radio-weather --protocol] reply. It names the wire version and
    the SHA-256 of each weather document embedded in this executable. *)

val traffic_protocol : string
(** The [radio-traffic --protocol] reply. It names the wire version and
    the SHA-256 of the traffic bulletin embedded in this executable. *)

val news_protocol : string
(** The [radio-news --protocol] reply. It names the wire version and
    the SHA-256 of the news sources embedded in this executable. *)

val discovery_protocol : string
(** The [radio-discover --protocol] reply. It names the wire version and
    the SHA-256 of the public search settings embedded in this executable. *)

val worker : package:string -> string
(** Path to the station's own Patchbay companion. *)

type checked

val names : checked -> string list
(** Strictly the files copied and checked as programs in this package. *)

val stage :
  source:string -> staging:string -> options:Radio_install_options.t ->
  (checked, string) result
(** Copy the requested deciders and the companion into the private
    staging directory. Check the copies there. Each decider must report
    the keys of its wire protocol and the expected radio source id.
    Each required companion command must return its exact protocol
    greeting. Embedded document hashes must match the staged files. *)

val check : package:string -> options:Radio_install_options.t -> (checked, string) result
(** Check that all expected executables are safe to run from an existing
    package before its digest is reused. Does not execute them. *)

val with_checked : checked -> (unit -> ('a, string) result) -> ('a, string) result
(** Require the same private executables and staged documents before and
    after running the companion. A change invalidates even a valid reply. *)
