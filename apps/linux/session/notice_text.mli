(** The sentence the screen shows for a notice, in Korean as the Swift
    app's. *)

val interruption : Masc_desktop_chat.Chat_operation.interruption -> string
val read_failure : Masc_desktop_net.Server_reads.failure -> string
val ending : Masc_desktop_chat.Chat_operation.ending -> string
val notice : Chat_screen.notice -> string
