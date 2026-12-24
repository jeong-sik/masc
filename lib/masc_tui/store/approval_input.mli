val masked_json : key:string -> string -> Yojson.Safe.t
(** The input of a held call, masked for the person who decides on it. A text that
    is no JSON, as a preview the server cut, is one string under [key].

    The masks are the server's own for an approval ({!Secret_key_name.mask_json},
    {!Approval_text_mask}, {!Command_secret_mask}), so a command shows with only
    its secrets masked. The masks of other screens ({!Chat_secrets}, the default of
    {!Masc_tui_ui.Json_tree.flatten}) hide what runs: the whole of
    [password_command], and what follows a [Cookie:] header. *)
