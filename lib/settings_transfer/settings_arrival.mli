(** What a document of another server becomes before it is written here
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 4.3-5.1).

    Pure: the caller reads what this server holds and passes it in. A document
    this server does not have arrives switched off; one it has keeps the switch
    it has here. *)

type change =
  | Patch_enabled of bool  (** The file said the other. *)
  | Addon_enabled of bool  (** The same, for a Lane Add-on declaration. *)
  | Auto_sync of bool  (** The same, for a repository. *)
  | Next_due of float  (** The time in the file has passed, so this one is next. *)
  | Activation_mode of Keeper_activation_mode.t option
      (** The mode written in place of the file's; [None] removes the key. *)
  | Goals_dropped of string list  (** This server has no Goal of these ids. *)
  | Tables_of_this_server of string list
      (** runtime.toml tables written as they are here, or left out because
          this server has none. *)
  | Key_files_of_this_server of string list
      (** Providers whose key is read from this server's file. *)

type t =
  { text : string  (** What is written. *)
  ; changes : change list  (** How it differs from the file, for the operator to read. *)
  }

val table_stays : string -> bool
(** Whether a top-level runtime.toml table belongs to the server it is on: its
    address and certificates, where it reports, its connectors and the 1Password
    client of the machine. *)

val key_files : string -> (string * string) list
(** The providers of a runtime.toml that read their key from a file, with its
    path. None for a text that does not parse. *)

val runtime :
  here:string option ->
  key_file:(string -> string option) ->
  string ->
  (t, string) result
(** The incoming runtime.toml with the {!table_stays} tables of [here] in
    place of its own. The other tables keep their text and comments, except
    that a provider gets the path [key_file] has for it. [Error]
    when either text does not parse, or writes such a table outside a section
    of its own, where no line edit can take it out. *)

val keeper :
  here:Keeper_activation_mode.t option option ->
  registered:bool ->
  name:string ->
  string ->
  (t, string) result
(** [name] is the file name, which has to agree with the name declared in the
    text. [here] is the mode the declaration of that name has on this server, and
    [None] when there is none. A new declaration of a name that is
    [registered] here is written [manual]: the server starts a registered
    Keeper at its next boot. [Error] for a declaration written for a
    person's Keeper. *)

val patch : here:bool option -> id:string -> string -> (t, string) result
(** [here] is whether the patch of that id is on. The text is the one a patch
    save renders. [Error] for a patch that names an owner. *)

val lane_addon : here:bool option -> string -> (t, string) result
(** [here] is whether the declaration of that file is on. Nothing but its
    [enabled] line is touched. *)

val repository :
  base_path:string -> here:bool option -> id:string -> string -> (t, string) result
(** [here] is whether the repository of that id syncs by itself. The text is
    the one {!Settings_repository.to_text} writes. *)

val schedule_text : Schedule_domain.schedule_request -> string
val schedule_of_text : id:string -> string -> (Schedule_domain.schedule_request, string) result

val schedule :
  now:float ->
  here:Schedule_domain.schedule_request option ->
  Schedule_domain.schedule_request ->
  (t, string) result
(** A schedule has no switch: a recurring one whose time has passed is given
    its next time after [now], or it would run the moment it is saved. [Error]
    for a single time that has passed. One that is [here] is never changed:
    the text is its own when it asks for the same, and it is an [Error] when
    it does not. *)

val group :
  known_goal:(string -> bool) -> id:Patchbay_first_class.slug -> string -> (t, string) result
(** The text is the one a group save renders. *)
