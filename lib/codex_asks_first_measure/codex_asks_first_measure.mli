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

(** Seconds, read by the caller from where it keeps operating values. *)
type limits =
  { turn_s : int
  (** How long one measuring turn may take. No model is called, so a turn
      ends in seconds. *)
  ; hook_s : int (** How long Codex waits for the hook. *)
  ; unanswered_hook_s : int
  (** The same wait in the turn whose hook never answers: each of its calls
      takes that long. *)
  }

type setting =
  { probe_program : string
  (** The probe executable ([bin/masc_codex_walk_probe.ml]), by an absolute
      path: the hooks that are broken on purpose and the probe MCP server. *)
  ; hook_program : string
  (** The walk hook executable ([bin/masc_codex_walk_hook.ml]), by an
      absolute path: the hook a walk runs. A turn whose hook refuses or
      admits runs it, and so does the login run. *)
  ; desk : Runtime_codex_walk_hook_desk.t
  (** The desk that hook asks. The measurement opens each of its threads
      there and closes it when the client has ended. A question for a thread
      nobody opened, or a line the desk could not read, that arrives while a
      turn of the turn table runs fails the measurement. The login run, which
      calls no tool, does not look. *)
  ; directory : string
  (** An empty directory of the caller's. Every home, log and working
      directory of the measurement is made under it; the caller removes it. *)
  ; account : Runtime_codex_app_server.authorized_account
  ; limits : limits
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
