(** The sentence the screen shows for a notice, in Korean as the Swift
    app's. *)

val interruption : Masc_desktop_chat.Chat_operation.interruption -> string
val read_failure : Masc_desktop_net.Server_reads.failure -> string
val ending : Masc_desktop_chat.Chat_operation.ending -> string
val notice : Chat_screen.notice -> string
val sign_in_failure : Masc_desktop_net.Local_login.failure -> string
val identify_failure : Worker.identify_failure -> string

val credential_problem : Masc_desktop_store.Settings.credential_problem -> string
(** What the form says about a value it cannot use. *)

val credential_refused : Masc_desktop_store.Settings.credential -> string
(** What the form says when the server refused the credential the window
    used. *)
