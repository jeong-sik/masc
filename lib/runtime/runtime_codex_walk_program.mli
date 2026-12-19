(** The programs a Codex walk runs beside MASC, and how the server finds
    them (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.3,
    §4.4).

    Codex starts each of them by the path it is given, so the server names
    them by a real path of its own installation. *)

type t =
  | Hook
  (** The pre-tool hook a walk runs ([bin/masc_codex_walk_hook.ml]). It asks
      the server's desk ({!Runtime_codex_walk_hook_desk}). *)
  | Probe
  (** What the measurement hands to Codex beside the hook
      ([bin/masc_codex_walk_probe.ml]): the hooks that are broken on purpose
      and the probe MCP server. *)

val name : t -> string
(** The executable name, e.g. ["masc-codex-walk-hook"]. *)

val locate : t -> (string, string) result
(** The real path of the executable [name] beside the running MASC
    executable (its real directory, then the directory of the path it was
    started as). [PATH] is not read: the hook answers for the server, and a
    program of the same name elsewhere is not the one this server was
    installed with. [Error] names the program when it is in neither place,
    or says why the place could not be read. *)
