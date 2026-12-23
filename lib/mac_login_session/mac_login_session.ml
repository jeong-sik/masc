type standing =
  | Inside
  | Outside
  | Not_mac

external standing : unit -> standing = "masc_mac_login_session_standing"
