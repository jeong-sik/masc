(** Plan the notice and the keycaps together after the fixed footer items. *)
type t = {
  notice : (Masc_tui_core.Theme.status_token * string) option;
  hints : Masc_tui_keymap.Keymap.footer_hint list;
}

val fit :
  model:Masc_tui_store.Model.t -> compact:bool -> width:int ->
  notice_gap:int -> pair_gap:int -> max_pairs:int ->
  Masc_tui_keymap.Keymap.footer_hint list -> t
