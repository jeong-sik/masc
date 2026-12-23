(** Read the settings an operator ticked into one {!Settings_bundle}
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 2-3).

    Reads only. The group lock, then the runtime.toml lock, then the prompt
    override scope are held while groups, runtime.toml, prompt overrides and
    Keeper declarations are read, so the server's own saves of them do not
    land between two reads. The other items are read one after another. A
    file edited by hand can change in between.

    A document that cannot be read, or that does not parse, fails the whole
    export: a smaller file is never handed over as the whole. *)

type secret_place =
  | Provider_inline_key of string  (** The provider whose key is written in runtime.toml. *)
  | Provider_header of
      { provider : string
      ; header : string
      }  (** A header value written in runtime.toml. It may be harmless. *)
  | Repository_url of string  (** The repository whose URL holds an account. *)
(** Where the file may hold a secret that masc can point at. Text people wrote
    in a prompt, a Skill or an instruction is not looked into. *)

type error =
  | Invalid_base_path of Config_dir_resolver.canonical_base_path_error
  | Config_root_unavailable of string
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Lock_failed of string
  | Owner_unread of string
      (** The authorization records cannot say whose Keepers these are. *)
  | Refused_document of
      { item : Settings_item.t
      ; name : string
      ; detail : string
      }
  | Invalid_bundle of Settings_bundle.error

type receipt =
  { bundle : Settings_bundle.t
  ; secret_places : secret_place list
  ; lock_warnings : string list
  }

val capture
  :  config:Workspace.config
  -> masc_version:string
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_item.t list
  -> (receipt, error) result
(** Every ticked item gets a section, an empty one when there is nothing to
    read. A Skill of [bundled_skills] that is still as the server installed it
    is not copied. What is a person's is named in [left_out], a row of a store
    by its item alone. *)

type here =
  { documents : (string * string) list  (** Name and text, as the file would hold them. *)
  ; persons_own : string list  (** Documents of the item that are a person's, by name. *)
  }

val read_here
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> Settings_item.t
  -> (here, error) result
(** What this server holds of one item now, for an import to compare with. *)

val skill_here
  :  config:Workspace.config
  -> string
  -> ((string * string) list option, error) result
(** The files of one Skill folder by path below it, as the server installed it
    or not; [None] when there is no such folder. An executable file or one that
    is not text is an error: an import replaces the folder whole. *)

val preset_here
  :  config:Workspace.config
  -> string
  -> ((string * string) list option, error) result
(** The same for one preset. *)

val preset_holds_a_persons_words : (string * string) list -> (bool, error) result
(** Whether the files of a preset have the instructions of a person's Keeper. *)

type approval =
  | Workspace_calls
  | External_services
  | Keeper_tools of string  (** The Keeper's name. *)

val approval_name : approval -> string

val approval_of_name : string -> approval option
(** Which mode a document of {!Settings_item.Approval_modes} is. *)

val subscription_text : Lane_addon_subscription.subscription -> string

type channel_binding =
  | Discord_row of Channel_gate_discord_binding.row
  | Telegram_row of Channel_gate_binding_store.binding
  | Imessage_row of Channel_gate_binding_store.binding

val channel_binding_keeper : channel_binding -> string

val channel_binding_document : channel_binding -> string * string
(** Its name in the file and its text. *)

val channel_binding_of_document : name:string -> string -> (channel_binding, string) result

val schedule_keeper
  :  config:Workspace.config
  -> Schedule_domain.schedule_request
  -> (string option, string) result
(** The Keeper a schedule wakes, or whose Add-on it calls. *)

val survey
  :  config:Workspace.config
  -> bundled_skills:Builtin_skill_package.package list
  -> (Settings_item.t * (int, error) result) list
(** How many rows an import would show for each item now, a Skill or a preset
    being one whatever files it has, or why it cannot be exported.
    Each item is read by itself, so one that fails does not hide the others. *)

val error_to_string : error -> string
(** Names the document and the reason. A parser's reason can name the key it
    refused, and the word it could not read there. *)
