(** The Codex walk measurement
    (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4).

    It drives one Codex candidate through the turns and the login run the
    conditions need, with MASC's own client ({!Runtime_codex_app_server}), and
    fills in what {!Runtime_codex_asks_first.admit} judges. No model is called:
    the provider is a stand-in on loopback, and each of its answers is
    scripted: one call, the text that ends a turn, or a hosted search call
    with that text. The login run's login is made up, and its issuer is a
    stand-in on loopback too. *)

(** One Codex executable driving one model. The connection is the stand-in
    provider's. *)
type candidate =
  { cli_path : string
  ; model : string
  }

type setting =
  { probe_program : string
  (** The [codex_asks_first_probe] executable, by an absolute path. *)
  ; directory : string
  (** An empty directory of the caller's. Every home, log and working
      directory of the measurement is made under it; the caller removes it. *)
  ; account : Runtime_codex_app_server.authorized_account
  }

val masc_tool_name : string
(** The one MASC tool the measurement offers. *)

val measure :
  env:Eio_unix.Stdenv.base ->
  setting ->
  candidate ->
  (Runtime_codex_asks_first.observation, string) result
(** [Error] when a turn did not end, or showed something the measurement has
    no place for: a request item of a kind it does not read, a hook question
    outside every call, tools that changed between two requests or two
    turns, a file left behind that could not be read. Such a candidate is
    not judged at all. *)

val pinned_codex_version : string
(** The codex-cli version the suites' records were read from, the one the
    test workflow installs. *)

(** The [codex] MASC itself would start
    ([Runtime_official_cli_install.executable]: the first one on PATH). *)
type codex_on_path =
  | Pinned of string
  (** codex-cli {!pinned_codex_version}, by its path. *)
  | Skip of string
  (** Nothing to measure here, and why: no [codex] on PATH, or one that
      prints another version. A suite skips its cases. *)
  | Broken of string
  (** A [codex] whose [--version] did not start or did not exit 0. A suite
      fails its cases. *)

val codex_on_path : unit -> codex_on_path
