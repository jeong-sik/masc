(** The [\[browser\]] table of [runtime.toml]. No process is started and no
    file is read while parsing.

    [live_ego] ([\[browser.live.ego\]], RFC-browser-live-ego §7,
    RFC-browser-ego-spaces §4.2): the ego lite browser the browser Add-on
    serves as live connections. [command] is the absolute path of
    [ego-browser]; the [\[browser.live.ego.space\]] table is the
    {!admission} of the Space an installation serves when its own binding
    declares none. One installation serves one Space. Nothing here grants
    takeover authority beyond what a declaration says.

    [live_masc] ([\[browser.live.masc\]], RFC-browser-of-mascs-own): the same
    two settings for the Chromium masc runs itself; [command] is the absolute
    path of [masc-browser]. *)

type profiled = Browser_space_laws.profiled = { name : string; profile_id : string }
[@@deriving show, eq]

(** How the worker comes to hold one Space. What each form allows is decided by
    the proved rules of [proofs/browser_space]. *)
type admission = Browser_space_laws.admission =
  | Agent_space of int
      (** [agent_space_id = 9]: an existing agent Space, resumed by its
          number. A Space the operator owns is refused, never claimed. *)
  | Claim_operator_space of int
      (** [operator_space_id = 0]: a Space the operator made. Declaring it is
          the operator's approval for the Keeper to claim it when asked, which
          changes its owner to the agent and keeps its open tabs. *)
  | Profiled_space of profiled
      (** [name = "..."], [profile = "..."]: the Space of that name in the
          browser Profile of that id ([profiles()]'s [id], not its name). It is
          created there when ego has none; one that lives in another Profile
          is refused. *)
[@@deriving show, eq]

val validate_space_id : int -> (unit, string) result
(** Nonnegative JavaScript-safe IDs only. *)

val validate_admission : admission -> (unit, string) result
(** Valid IDs, and a name and a Profile id that are not blank. *)

val admission_of_json : Yojson.Safe.t -> (admission, string) result
(** One declaration as a JSON object, in the same keys as the TOML table.
    A key outside the three forms, a mix of forms, a repeated key and a
    value of the wrong type fail. *)

val admission_to_json : admission -> Yojson.Safe.t

type live_ego = { command : string; space : admission option }
[@@deriving show, eq]
(** [space] is [None] when the table declares no Space: an installation then
    serves only the Space its own binding declares. *)

type served_ego = { executable : string; admission : admission }
[@@deriving show, eq]
(** What one worker is started with: the configured program of its source and
    the one Space it serves. *)
type t = {
  live_ego : live_ego option;
  live_masc : live_ego option;
}
[@@deriving show, eq]

(** How each source starts, never whether it runs: a source runs while its
    Lane Add-on declaration is switched on. *)

(** No backend configured. *)
val none : t

val parse : Otoml.t -> (t, string) result

(** {!parse} of the runtime.toml at [path], for a reader with no runtime
    configuration loaded, such as [masc doctor]. [Error] says why the file
    cannot be read or its tables do not parse. *)
val of_file : string -> (t, string) result

val of_text : string -> (t, string) result
(** {!of_file} of a runtime.toml text, for one read from the workspace's
    running server. *)

(** A source that starts from a runtime.toml table, with what that table
    parses to. *)
type _ source =
  | Live_ego : live_ego source
  | Live_masc : live_ego source

(** Where runtime.toml writes [source]'s table. *)
val source_path : _ source -> string

(** [source]'s table as parsed, [None] when runtime.toml has none. *)
val source_table : 'a source -> t -> 'a option
