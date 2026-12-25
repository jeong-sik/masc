open Masc_tui_core
open Masc_tui_keymap

type settled = Goes_on of Model.t | Cancelled of Model.t

type arm = {
  armed : bool;
  counts : bool;  (** armed here, and its time is not over *)
  gives : bool;  (** this key gives the confirmation *)
  disarm : Model.t -> Model.t;
  cancelled : Say.t option;
      (** What Esc says. [None] leaves it to the toast that goes away. *)
}

let runs action ~scope_chain norm =
  Option.equal Keymap.equal_action
    (Keymap.dispatch ~scope_chain norm)
    (Some action)

let quit ~now (m : Model.t) norm =
  {
    armed = Option.is_some m.quit_armed_at;
    counts = Armed_actions.quit_is_armed ~now m;
    gives = runs Keymap.Quit_app ~scope_chain:[ Keymap.Global ] norm;
    disarm = Armed_actions.disarm_quit;
    cancelled = None;
  }

let keeper_stop ~now (m : Model.t) norm =
  let here = Pane_focus.is_keeper_lifecycle_surface m in
  {
    armed = Option.is_some m.keeper_stop_armed;
    counts = here && Armed_actions.keeper_stop_is_armed ~now m;
    gives =
      here
      && (not (Pane_focus.is_memory_diff_pin_surface m))
      && runs Keymap.Keeper_stop_armed
           ~scope_chain:
             (Keymap.Screen_context :: Pane_focus.focus_scope_chain m)
           norm;
    disarm = Armed_actions.disarm_keeper_stop;
    cancelled = None;
  }

let clear_token (m : Model.t) norm =
  let armed = m.account.clear_token_armed in
  let here =
    (not m.account.token_editor.active)
    && List.exists
         (fun overlay ->
           Option.equal Nav.equal_overlay m.nav.overlay (Some overlay))
         [ Nav.Account; Nav.System_gate Nav.Auth_gate ]
  in
  {
    armed;
    counts = here && armed;
    gives = here && Update_key_text.types "c" (Keymap.replay_ime_event norm);
    disarm =
      (fun m ->
        { m with account = Account_store.disarm_clear_token m.account });
    cancelled =
      Some (Say.make ~ko:"토큰 해제 취소됨" ~en:"Token clear cancelled");
  }

let delete_conversation (m : Model.t) norm =
  let armed = Option.is_some m.personal_keepers.delete_armed_conv_id in
  let here = Update_key_personal_keepers.takes_keys m in
  {
    armed;
    counts = here && armed;
    gives = here && Update_key_text.types "d" (Keymap.replay_ime_event norm);
    disarm =
      (fun m ->
        {
          m with
          personal_keepers =
            Personal_keepers_store.disarm_delete m.personal_keepers;
        });
    cancelled =
      Some
        (Say.make ~ko:"대화 삭제 취소됨" ~en:"Conversation delete cancelled");
  }

let settle ~now m norm =
  let not_given =
    [
      quit ~now m norm;
      keeper_stop ~now m norm;
      clear_token m norm;
      delete_conversation m norm;
    ]
    |> List.filter (fun arm -> not arm.gives)
  in
  let m =
    List.fold_left
      (fun m arm -> if arm.armed then arm.disarm m else m)
      m not_given
  in
  match List.find_opt (fun arm -> arm.counts) not_given with
  | Some { cancelled = None; _ } when Update_key_text.is_plain_escape norm ->
      Cancelled m
  | Some { cancelled = Some notice; _ }
    when Update_key_text.is_plain_escape norm ->
      Cancelled (Model.with_toast ~now ~level:Model.Toast_info notice m)
  | Some _ | None -> Goes_on m
