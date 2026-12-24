(** What a document of another server becomes before it is written here
    (RFC a-servers-settings-move-in-one-file, 4.3).

    Pure: the caller reads what this server holds and passes it in. A document
    is written as it is in the file, except for what cannot be right on another
    machine. *)

type change =
  | Next_due of float  (** The time in the file has passed, so this one is next. *)
  | Goals_dropped of string list  (** This server has no Goal of these ids. *)
  | Tables_of_this_server of string list
      (** runtime.toml tables written as they are here, or left out because
          this server has none. *)
  | Key_files_of_this_server of string list
      (** Providers whose key is read from this server's file. *)
  | Settings_left_out of string list
      (** Keeper settings of runtime.toml, as [table.key], that this release
          does not have. *)

type t =
  { text : string  (** What is written. *)
  ; changes : change list  (** How it differs from the file, for the operator to read. *)
  }

val key_files : string -> (string * string) list
(** The providers of a runtime.toml that read their key from a file, with its
    path. None for a text that does not parse. *)

val runtime :
  here:string option ->
  key_file:(string -> string option) ->
  string ->
  (t, string) result
(** The incoming runtime.toml with two tables of [here] in place of its own:
    [\[transport\]], which says where this server listens and with which
    certificates, and [\[one_password\]], which says where [op] and its token
    are on this machine. The other tables keep their text and comments, except
    that a provider gets the path [key_file] has for it, and that a Keeper
    setting {!Keeper_runtime_config} does not know, or lists as retired, is
    taken out: the check of the save refuses the whole file for an unknown one,
    and every start warns about a retired one. The comments above such a setting
    stay. [Error] when either text does not parse, or writes one of the two
    tables outside a section of its own, or a setting to take out in a form no
    line edit can remove. *)

val schedule_text : Schedule_domain.schedule_request -> string
val schedule_of_text : id:string -> string -> (Schedule_domain.schedule_request, string) result

val schedule :
  now:float ->
  here:Schedule_domain.schedule_request option ->
  Schedule_domain.schedule_request ->
  (t, string) result
(** A recurring schedule whose time has passed is given its next time after
    [now], or it would run the moment it is saved. [Error] for a single time
    that has passed. One that is [here] is never changed: the text is its own
    when it asks for the same, and it is an [Error] when it does not. *)

val group :
  known_goal:(string -> bool) -> id:Patchbay_first_class.slug -> string -> (t, string) result
(** The text is the one a group save renders. *)
