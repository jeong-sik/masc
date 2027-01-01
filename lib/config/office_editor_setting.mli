(** Where the ONLYOFFICE editor of this workspace answers, and the secret it
    shares with masc. masc ships and runs no editor: with nothing set, a
    workbook is only shown. *)

type address =
  | Editor  (** Where a browser, and masc, reach the editor. *)
  | Masc_for_the_editor
      (** Where the editor's server reaches masc. Inside a container it is
          seldom the address a browser uses. *)

val toml_key : address -> string
val store_name : address -> string
val description : address -> string

val address : address -> (Public_base_url.t option, string) result
(** [None] when unset. [Error] names the key and what it needs. *)

val secret_file_toml_key : string
val secret_file_store_name : string

val secret_file : unit -> string option
(** The path of the file that holds the shared secret, [JWT_SECRET] on the
    editor's side. *)

val socket_folder_toml_key : string
val socket_folder_store_name : string

val socket_folder : unit -> string option
(** The folder of the two sockets through which an editor without a network is
    reached and reaches masc. [None] when the editor has a network. *)
