(** The table of [runtime.toml] that a browser source starts from: the browser
    the browser Add-on serves as live connections. [masc browser-lane-setup
    --mode ego] writes [\[browser.live.ego\]] (RFC-browser-live-ego §7) and
    [--mode masc] writes [\[browser.live.masc\]] (RFC-browser-of-mascs-own).

    ego lite's Space is the operator's to declare as the
    [\[browser.live.ego.space\]] table, with the Profile it lives in
    (RFC-browser-ego-spaces §4.2): no name is written for it, and an
    installation that declares none of its own does not start until it is
    there. masc's own browser has one Profile and no Spaces of the operator's,
    so a new table declares the Space [masc] in it, ready to start.

    The table belongs to the operator. A table that is there keeps its values;
    a value changes only when the operator names it. A program this writes
    must answer [--version] with its own and Chromium's versions: a
    configured one that cannot start fails the browser Add-on worker's start,
    and with it the other connections that worker serves. The table is written
    through {!Runtime_table_edit}, so comments and every other table stay as
    they were, and what is written is read back the way the server reads it
    before it is committed. *)

type request =
  { store : Runtime_table_edit.store
        (** Where runtime.toml is read and the table committed: the file, or
            the workspace's running server (RFC-0482 §3.2). *)
  ; source : Browser_lane.Backend.t
  ; command : string option
        (** An absolute path. Without one, the first program of the source that
            answers [--version]
            ({!Browser_runtime_dependencies.candidates}). *)
  }

type key =
  | Command
  | Space

val key_name : key -> string

type change =
  | Created  (** There was no table. *)
  | Updated of key list  (** The table was there; these keys were named. *)
  | Unchanged  (** The table was there and nothing was named. *)

type error =
  | Configuration_missing of string
  | Configuration_unreadable of { path : string; reason : string }
  | Configuration_refused of string
      (** [runtime.toml] does not load, as it is or with the table. The
          sentence is the loader's or the validation's. *)
  | Program_not_found
  | Program_not_executable of string
  | Program_unusable of { path : string; detail : string }
      (** It did not answer [--version], or answered without its own and
          Chromium's versions, as an ego lite whose onboarding is not
          finished does. *)
  | Table_refused of string
      (** The text with the table would not load, or loads as another table.
          The sentence is the loader's, or says the table is written in a form
          this command cannot edit. *)
  | Configuration_changed
      (** [runtime.toml] changed after the plan was made, or, for a plan
          made again, this table changed. The table was not written. *)
  | Not_written of string
  | Outcome_unknown of string
      (** The table was sent to the workspace's running server and whether it
          landed could not be told. *)

val error_message : source:Browser_lane.Backend.t -> error -> string

type plan

val table : plan -> Browser_configuration.live_ego
(** The values the table holds once the plan is applied. *)

val change : plan -> change

val versions : plan -> (string * string) option
(** The program's own and Chromium's versions, when the plan started the
    program it writes. A table that keeps its command does not start
    it for them. *)

(** The first program of the source that answers [--version]: {!request}'s
    [command] default. *)
val installed : Browser_lane.Backend.t -> Browser_runtime_dependencies.check

(** Reads [runtime.toml] and decides what the table holds, and refuses what
    can be refused without writing: a [runtime.toml] that does not load, no
    program to name, one that does not name its versions, a table that
    would not load or would load as another one. Nothing is written.

    [find] is asked only when the table is not there and no command is
    named: a table that is there needs none, and asking starts a program. *)
val plan
  :  find:(unit -> Browser_runtime_dependencies.check)
  -> request
  -> (plan, error) result

(** Commits the table under the configuration write lock. A table that is
    unchanged is not rewritten. *)
val apply : plan -> (unit, error) result
